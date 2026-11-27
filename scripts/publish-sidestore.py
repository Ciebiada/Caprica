#!/usr/bin/env python3
"""Build an unsigned Caprica IPA and optionally publish a SideStore source on GitHub Releases."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.parse
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent
DEFAULT_PROJECT = "Caprica.xcodeproj"
DEFAULT_SCHEME = "Caprica"
DEFAULT_CONFIGURATION = "Release"
DEFAULT_DERIVED_DATA = Path("/tmp/CapricaIPABuild")
DEFAULT_RELEASE_TAG = "sidestore"
MAX_VERSIONS = 5


def run(
    cmd: list[str],
    *,
    cwd: Path | None = None,
    capture: bool = False,
    env: dict[str, str] | None = None,
) -> str:
    if capture:
        result = subprocess.run(
            cmd,
            cwd=cwd,
            env=env,
            check=True,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        return result.stdout.strip()
    subprocess.run(cmd, cwd=cwd, env=env, check=True)
    return ""


def gh_env_for_repo(repo: str) -> dict[str, str]:
    env = os.environ.copy()
    if env.get("GH_TOKEN") or env.get("GITHUB_TOKEN"):
        return env

    owner = repo.split("/")[0]
    token_result = subprocess.run(
        ["gh", "auth", "token", "--user", owner],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if token_result.returncode == 0 and token_result.stdout.strip():
        env["GH_TOKEN"] = token_result.stdout.strip()
    return env


def default_versions() -> tuple[str, str]:
    now = dt.datetime.now(dt.timezone.utc)
    marketing_version = f"1.{now:%y%m%d}.{now:%H%M%S}"
    build_version = str(int(now.timestamp()))
    return marketing_version, build_version


def detect_github_repo() -> str:
    remote_url = run(["git", "remote", "get-url", "origin"], cwd=ROOT_DIR, capture=True)
    match = re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?$", remote_url)
    if not match:
        raise RuntimeError(f"Could not parse GitHub owner/repo from origin URL: {remote_url}")
    return match.group(1)


def default_release_notes() -> str:
    try:
        subject = run(["git", "log", "-1", "--pretty=%s"], cwd=ROOT_DIR, capture=True)
        short_sha = run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT_DIR, capture=True)
        dirty = bool(run(["git", "status", "--porcelain"], cwd=ROOT_DIR, capture=True))
        suffix = " + local edits" if dirty else ""
        return f"{subject} ({short_sha}{suffix})"
    except subprocess.CalledProcessError:
        return "Caprica build"


def build_ipa(
    *,
    project: str,
    scheme: str,
    configuration: str,
    derived_data: Path,
    version: str,
    build_version: str,
) -> tuple[Path, dict[str, object]]:
    xcodebuild_cmd = [
        "xcodebuild",
        "-project",
        project,
        "-scheme",
        scheme,
        "-configuration",
        configuration,
        "-destination",
        "generic/platform=iOS",
        "-sdk",
        "iphoneos",
        "-derivedDataPath",
        str(derived_data),
        "CODE_SIGNING_ALLOWED=NO",
        "CODE_SIGNING_REQUIRED=NO",
        "CODE_SIGN_IDENTITY=",
        "PROVISIONING_PROFILE_SPECIFIER=",
        f"MARKETING_VERSION={version}",
        f"CURRENT_PROJECT_VERSION={build_version}",
        "build",
    ]
    print(f"Building {scheme} {version} ({build_version}) [{configuration}]...")
    run(xcodebuild_cmd, cwd=ROOT_DIR)

    app_path = derived_data / "Build" / "Products" / f"{configuration}-iphoneos" / f"{scheme}.app"
    info_plist_path = app_path / "Info.plist"
    if not info_plist_path.is_file():
        raise RuntimeError(f"Built app not found at {app_path}")

    with info_plist_path.open("rb") as f:
        info_plist = plistlib.load(f)

    ipa_filename = f"{scheme}-{version}.ipa"
    ipa_path = derived_data / ipa_filename
    latest_ipa_path = derived_data / f"{scheme}.ipa"

    with tempfile.TemporaryDirectory(prefix="caprica-ipa-") as tmp:
        payload_dir = Path(tmp) / "Payload"
        payload_dir.mkdir()
        shutil.copytree(app_path, payload_dir / app_path.name, symlinks=True)

        if ipa_path.exists():
            ipa_path.unlink()
        run(["zip", "-qry", str(ipa_path), "Payload"], cwd=Path(tmp))

    shutil.copy2(ipa_path, latest_ipa_path)
    return ipa_path, info_plist


def ensure_release_exists(repo: str, tag: str, *, env: dict[str, str]) -> bool:
    check = subprocess.run(
        ["gh", "release", "view", tag, "--repo", repo],
        env=env,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if check.returncode == 0:
        return True

    print(f"Creating GitHub release '{tag}' in {repo}...")
    run(
        [
            "gh",
            "release",
            "create",
            tag,
            "--repo",
            repo,
            "--title",
            "SideStore Builds",
            "--notes",
            "Rolling SideStore distribution builds for Caprica.",
        ],
        cwd=ROOT_DIR,
        env=env,
    )
    return False


def fetch_existing_versions(repo: str, tag: str, *, env: dict[str, str]) -> list[dict[str, object]]:
    with tempfile.TemporaryDirectory(prefix="caprica-source-") as tmp:
        result = subprocess.run(
            [
                "gh",
                "release",
                "download",
                tag,
                "--repo",
                repo,
                "--pattern",
                "source.json",
                "--dir",
                tmp,
            ],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if result.returncode != 0:
            return []

        source_file = Path(tmp) / "source.json"
        if not source_file.is_file():
            return []
        try:
            data = json.loads(source_file.read_text(encoding="utf-8"))
            apps = data.get("apps", [])
            if apps and isinstance(apps[0].get("versions"), list):
                return apps[0]["versions"]
        except (ValueError, KeyError, IndexError):
            return []
    return []


def build_source_json(
    *,
    repo: str,
    tag: str,
    ipa_path: Path,
    info_plist: dict[str, object],
    notes: str,
    existing_versions: list[dict[str, object]],
) -> dict[str, object]:
    owner = repo.split("/")[0]
    bundle_id = str(info_plist["CFBundleIdentifier"])
    version = str(info_plist["CFBundleShortVersionString"])
    build_version = str(info_plist["CFBundleVersion"])
    min_os_version = str(info_plist.get("MinimumOSVersion", "17.0"))
    size_bytes = ipa_path.stat().st_size
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    download_url = f"https://github.com/{repo}/releases/download/{tag}/{ipa_path.name}"
    icon_url = f"https://github.com/{owner}.png"

    new_version_entry: dict[str, object] = {
        "version": version,
        "buildVersion": build_version,
        "date": now_iso,
        "localizedDescription": notes,
        "downloadURL": download_url,
        "size": size_bytes,
        "minOSVersion": min_os_version,
    }

    deduped_previous = [
        v
        for v in existing_versions
        if not (v.get("version") == version and v.get("buildVersion") == build_version)
    ]
    versions = [new_version_entry, *deduped_previous][:MAX_VERSIONS]

    return {
        "name": "Caprica",
        "identifier": f"{bundle_id}.source",
        "subtitle": "Minimal Org-mode notes and tasks for iOS",
        "description": "Plain-text Org-mode outlining, tasks, and agenda for iOS.",
        "iconURL": icon_url,
        "website": f"https://github.com/{repo}",
        "tintColor": "#007AFF",
        "apps": [
            {
                "name": "Caprica",
                "bundleIdentifier": bundle_id,
                "developerName": "Michał Ciebiada",
                "subtitle": "Minimal Org-mode notes and tasks",
                "localizedDescription": "Plain-text Org-mode note taking, outlining, and tasks for iOS.",
                "iconURL": icon_url,
                "tintColor": "#007AFF",
                "version": version,
                "buildVersion": build_version,
                "versionDate": now_iso,
                "versionDescription": notes,
                "downloadURL": download_url,
                "size": size_bytes,
                "versions": versions,
                "appPermissions": {
                    "entitlements": [],
                    "privacy": [],
                },
            }
        ],
        "news": [],
    }


def prune_old_ipas(
    repo: str,
    tag: str,
    kept_versions: list[dict[str, object]],
    *,
    env: dict[str, str],
) -> None:
    kept_filenames = {
        str(v.get("downloadURL", "")).rsplit("/", 1)[-1]
        for v in kept_versions
        if v.get("downloadURL")
    }
    try:
        raw = run(
            ["gh", "release", "view", tag, "--repo", repo, "--json", "assets"],
            cwd=ROOT_DIR,
            capture=True,
            env=env,
        )
        assets = json.loads(raw).get("assets", [])
    except (subprocess.CalledProcessError, ValueError):
        return

    for asset in assets:
        name = str(asset.get("name", ""))
        if name.endswith(".ipa") and name not in kept_filenames:
            print(f"Pruning old asset {name}...")
            subprocess.run(
                ["gh", "release", "delete-asset", tag, name, "--repo", repo, "--yes"],
                cwd=ROOT_DIR,
                env=env,
                check=False,
            )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ipa-only", action="store_true", help="Only build the IPA; skip GitHub publish.")
    parser.add_argument("--project", default=DEFAULT_PROJECT)
    parser.add_argument("--scheme", default=DEFAULT_SCHEME)
    parser.add_argument("--configuration", default=DEFAULT_CONFIGURATION)
    parser.add_argument("--derived-data", type=Path, default=DEFAULT_DERIVED_DATA)
    parser.add_argument("--version", default="")
    parser.add_argument("--build-version", default="")
    parser.add_argument("--repo", default="")
    parser.add_argument("--tag", default=DEFAULT_RELEASE_TAG)
    parser.add_argument("--notes", default="")
    args = parser.parse_args()

    default_ver, default_build = default_versions()
    version = args.version or default_ver
    build_version = args.build_version or default_build

    ipa_path, info_plist = build_ipa(
        project=args.project,
        scheme=args.scheme,
        configuration=args.configuration,
        derived_data=args.derived_data,
        version=version,
        build_version=build_version,
    )
    size_mb = ipa_path.stat().st_size / (1024 * 1024)
    print(f"Built IPA: {ipa_path} ({size_mb:.2f} MB)")
    print(f"Latest copy: {args.derived_data / (args.scheme + '.ipa')}")

    if args.ipa_only:
        return 0

    if shutil.which("gh") is None:
        print("Error: GitHub CLI (`gh`) is required to publish.", file=sys.stderr)
        return 1

    repo = args.repo or detect_github_repo()
    notes = args.notes or default_release_notes()
    gh_env = gh_env_for_repo(repo)

    existed = ensure_release_exists(repo, args.tag, env=gh_env)
    existing_versions = fetch_existing_versions(repo, args.tag, env=gh_env) if existed else []

    source = build_source_json(
        repo=repo,
        tag=args.tag,
        ipa_path=ipa_path,
        info_plist=info_plist,
        notes=notes,
        existing_versions=existing_versions,
    )

    source_path = args.derived_data / "source.json"
    source_path.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    print(f"Uploading {ipa_path.name} and source.json to {repo} release '{args.tag}'...")
    run(
        [
            "gh",
            "release",
            "upload",
            args.tag,
            str(ipa_path),
            str(source_path),
            "--repo",
            repo,
            "--clobber",
        ],
        cwd=ROOT_DIR,
        env=gh_env,
    )

    kept_versions = source["apps"][0]["versions"]
    prune_old_ipas(repo, args.tag, kept_versions, env=gh_env)

    source_url = f"https://github.com/{repo}/releases/download/{args.tag}/source.json"
    sidestore_url = f"sidestore://source?url={urllib.parse.quote(source_url, safe='')}"
    print("\nPublished to SideStore source!")
    print(f"  Version:       {version} (build {build_version})")
    print(f"  Source URL:    {source_url}")
    print(f"  SideStore URL: {sidestore_url}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
