import Foundation
import JavaScriptCore

nonisolated struct OrgConfiguration: Equatable, Sendable {
    enum Theme: String, Sendable { case oledpuccin, gruvbox }
    enum Appearance: String, Sendable { case system, light, dark }
    var theme: Theme = .oledpuccin
    var appearance: Appearance = .system

    struct ConfigurationError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Only complete, top-level JavaScript source blocks are executable. Keeping
    /// blank lines preserves init.org line numbers in JavaScript diagnostics.
    static func script(in text: String) throws -> String {
        let begin = try NSRegularExpression(pattern: #"(?i)^\s*#\+begin_(\S+)(?:\s+(\S+))?.*$"#)
        var block: String?
        var executable = false
        var script: [String] = []
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let kind = block {
                if trimmed.caseInsensitiveCompare("#+end_\(kind)") == .orderedSame {
                    block = nil
                    executable = false
                    script.append("")
                } else {
                    script.append(executable ? line : "")
                }
            } else if let match = begin.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
                let string = line as NSString
                block = string.substring(with: match.range(at: 1)).lowercased()
                let language = match.range(at: 2).location == NSNotFound ? "" : string.substring(with: match.range(at: 2)).lowercased()
                executable = block == "src" && ["js", "javascript"].contains(language)
                script.append("")
            } else {
                script.append("")
            }
        }
        if executable {
            throw ConfigurationError(message: "init.org has a JavaScript block without #+END_SRC.")
        }
        return script.joined(separator: "\n")
    }

    static func evaluate(_ text: String) throws -> Self {
        let script = try script(in: text)
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Self() }
        guard let context = JSContext() else {
            throw ConfigurationError(message: "Couldn’t create the JavaScript context.")
        }
        // The getter is kept outside the script's globals. No native objects,
        // filesystem, or networking APIs are exposed to the configuration.
        let readSettings = context.evaluateScript(#"""
        (() => {
            let theme = "oledpuccin";
            let appearance = "system";
            globalThis.config = Object.freeze({
                loadTheme: function (name) {
                    if (name !== "oledpuccin" && name !== "gruvbox")
                        throw new Error("Unsupported theme: " + name);
                    theme = name;
                },
                setAppearance: function (value) {
                    if (value !== "light" && value !== "dark" && value !== "system")
                        throw new Error("Appearance must be light, dark, or system");
                    appearance = value;
                }
            });
            return () => [theme, appearance];
        })()
        """#)
        context.evaluateScript(script, withSourceURL: URL(string: "caprica:///init.org"))
        if let exception = context.exception {
            let line = exception.forProperty("line")?.toString() ?? "?"
            throw ConfigurationError(message: "init.org, line \(line): \(exception.toString() ?? "JavaScript error")")
        }
        guard let values = readSettings?.call(withArguments: [])?.toArray() as? [String],
              values.count == 2,
              let theme = Theme(rawValue: values[0]),
              let appearance = Appearance(rawValue: values[1]) else {
            throw ConfigurationError(message: "Couldn’t read the configuration.")
        }
        return Self(theme: theme, appearance: appearance)
    }
}
