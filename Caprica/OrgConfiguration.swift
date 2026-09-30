import Foundation
import JavaScriptCore

nonisolated struct OrgConfiguration: Equatable, Sendable, Codable {
    enum Theme: String, Sendable, Codable, CaseIterable { case oledpuccin, gruvbox, caprica }
    enum Appearance: String, Sendable, Codable, CaseIterable { case system, light, dark }
    var theme: Theme = .caprica
    var appearance: Appearance = .system
    var fontSize: Double? = nil
    var features: OrgFeatures = .default

    struct ConfigurationError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Only complete, top-level JavaScript source blocks are executable. Keeping
    /// blank lines preserves init.org line numbers in JavaScript diagnostics.
    static func script(in text: String) throws -> String {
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
            } else if let match = beginExpression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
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

    private static let beginExpression = try! NSRegularExpression(
        pattern: #"(?i)^\s*#\+begin_(\S+)(?:\s+(\S+))?.*$"#
    )

    /// What the script starts from and may choose between. Swift owns the defaults and
    /// the allowed values; the script only receives them.
    private struct Environment: Encodable {
        let defaults: OrgConfiguration
        let themes = Theme.allCases.map(\.rawValue)
        let appearances = Appearance.allCases.map(\.rawValue)
        let checkboxStyles = OrgFeatures.CheckboxStyle.allCases.map(\.rawValue)
    }

    static func evaluate(_ text: String) throws -> Self {
        let script = try script(in: text)
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Self() }
        guard let context = JSContext() else {
            throw ConfigurationError(message: "Couldn’t create the JavaScript context.")
        }
        let environment = try JSONEncoder().encode(Environment(defaults: Self()))
        // The getter is kept outside the script's globals. No native objects,
        // filesystem, or networking APIs are exposed to the configuration.
        let readSettings = context.evaluateScript("""
        (({ defaults, themes, appearances, checkboxStyles }) => {
            const settings = defaults;
            globalThis.config = Object.freeze({
                loadTheme: function (name) {
                    if (!themes.includes(name)) throw new Error("Unsupported theme: " + name);
                    settings.theme = name;
                },
                setAppearance: function (value) {
                    if (!appearances.includes(value))
                        throw new Error("Appearance must be " + appearances.join(", "));
                    settings.appearance = value;
                },
                setFontSize: function (points) {
                    if (typeof points !== "number" || !Number.isFinite(points) || points <= 0)
                        throw new Error("Font size must be a positive number");
                    settings.fontSize = points;
                },
                setCheckboxStyle: function (value) {
                    if (!checkboxStyles.includes(value))
                        throw new Error("Unsupported checkbox style: " + value);
                    settings.features.checkboxStyle = value;
                },
                setFeature: function (name, enabled) {
                    if (typeof name !== "string"
                        || !Object.prototype.hasOwnProperty.call(settings.features, name)
                        || typeof settings.features[name] !== "boolean"
                        || typeof enabled !== "boolean")
                        throw new Error("Unknown feature or invalid value: " + name);
                    settings.features[name] = enabled;
                }
            });
            return () => JSON.stringify(settings);
        })(\(String(decoding: environment, as: UTF8.self)))
        """)
        context.evaluateScript(script, withSourceURL: URL(string: "caprica:///init.org"))
        if let exception = context.exception {
            let line = exception.forProperty("line")?.toString() ?? "?"
            throw ConfigurationError(message: "init.org, line \(line): \(exception.toString() ?? "JavaScript error")")
        }
        guard let json = readSettings?.call(withArguments: [])?.toString(),
              let configuration = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else {
            throw ConfigurationError(message: "Couldn’t read the configuration.")
        }
        return configuration
    }
}
