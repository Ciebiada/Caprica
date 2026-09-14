import Foundation

/// File-local task states from the simple #+TODO: syntax.
struct OrgTodoKeywords: Equatable {
    let ordered: [String]
    let active: Set<String>
    let completed: Set<String>

    static let `default` = OrgTodoKeywords(ordered: ["TODO", "DONE"], active: ["TODO"], completed: ["DONE"])

    func contains(_ keyword: String) -> Bool {
        active.contains(keyword) || completed.contains(keyword)
    }

    static func parse(in string: NSString, blockStateCache: OrgBlockParser.Cache) -> Self {
        var active: Set<String> = []
        var completed: Set<String> = []
        var ordered: [String] = []
        var found = false
        for match in directiveExpression.matches(
            in: string as String, range: NSRange(location: 0, length: string.length)
        ) {
            guard case .ordinary = OrgBlockParser.paragraph(
                for: match.range, in: string, cache: blockStateCache
            ) else { continue }
            let tokens = string.substring(with: match.range(at: 1))
                .split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard !tokens.isEmpty,
                  !tokens.contains(where: { $0.contains("(") || $0.contains(")") }),
                  tokens.filter({ $0 == "|" }).count <= 1 else { continue }
            let separator = tokens.firstIndex(of: "|")
            let split = separator ?? (tokens.count - 1)
            let pending = tokens[..<split]
            let done = tokens[(separator.map { $0 + 1 } ?? split)...]
            guard !pending.isEmpty || !done.isEmpty else { continue }
            for token in tokens where token != "|" && !ordered.contains(token) {
                ordered.append(token)
            }
            found = true
            active.formUnion(pending)
            completed.formUnion(done)
        }
        return found ? Self(ordered: ordered, active: active, completed: completed) : .default
    }

    static func directives(in string: NSString) -> [String] {
        directiveExpression.matches(
            in: string as String, range: NSRange(location: 0, length: string.length)
        ).map { string.substring(with: $0.range) }
    }

    private static let directiveExpression = try! NSRegularExpression(
        pattern: #"^#\+TODO:([^\r\n]*)"#,
        options: [.anchorsMatchLines, .caseInsensitive]
    )
}
