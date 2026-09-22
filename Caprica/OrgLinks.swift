import Foundation

/// Same-document Org links. All ranges use the editor's UTF-16 coordinates.
enum OrgLinks {
    struct Link {
        let range: NSRange
        let labelRange: NSRange
        let destination: String
    }

    struct Target {
        let range: NSRange
        let nameRange: NSRange
        let name: String
    }

    static func links(in line: String) -> [Link] {
        let text = line as NSString
        return matches(linkExpression, in: line).map {
            Link(range: $0.range,
                 labelRange: $0.range(at: 2).location == NSNotFound ? $0.range(at: 1) : $0.range(at: 2),
                 destination: text.substring(with: $0.range(at: 1)))
        }
    }

    static func targets(in line: String) -> [Target] {
        let text = line as NSString
        let links = links(in: line)
        return matches(targetExpression, in: line).filter { match in
            !links.contains { NSIntersectionRange($0.range, match.range).length > 0 }
        }.map {
            Target(range: $0.range, nameRange: $0.range(at: 1),
                   name: text.substring(with: $0.range(at: 1)))
        }
    }

    static func supportsLinks(in range: NSRange, text: NSString, cache: OrgBlockParser.Cache) -> Bool {
        supportsLinks(
            inLine: text.substring(with: range),
            paragraph: OrgBlockParser.paragraph(for: range, in: text, cache: cache)
        )
    }

    static func supportsLinks(inLine line: String, paragraph: OrgBlockParser.Paragraph) -> Bool {
        switch paragraph {
        case .ordinary:
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("#+") && !trimmed.hasPrefix("# ") && !trimmed.hasPrefix(": ")
        case .quoteBody: return true
        case .sourceBody, .delimiter: return false
        }
    }

    static func destination(for name: String, in text: NSString, cache: OrgBlockParser.Cache) -> Int? {
        let keywords = cache.todoKeywords(in: text)
        var headingLocation: Int?
        var location = 0
        while location < text.length {
            let range = text.lineRange(for: NSRange(location: location, length: 0))
            defer { location = NSMaxRange(range) }
            guard supportsLinks(in: range, text: text, cache: cache) else { continue }
            let line = text.substring(with: range)
            if let target = targets(in: line).first(where: { equal($0.name, name) }) {
                return location + target.range.location
            }
            guard headingLocation == nil,
                  case .ordinary = OrgBlockParser.paragraph(for: range, in: text, cache: cache),
                  let heading = OrgHeading(line) else { continue }
            var title = (line as NSString).substring(from: NSMaxRange(heading.prefixRange))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = title.split(whereSeparator: { $0.isWhitespace }).first,
               keywords.contains(String(first)) {
                title = String(title.dropFirst(first.count)).trimmingCharacters(in: .whitespaces)
            }
            title = title.replacingOccurrences(of: #"^\[#[A-Za-z0-9]\][ \t]+"#, with: "", options: .regularExpression)
            title = title.replacingOccurrences(of: #"[ \t]+:[^\s:]+(?::[^\s:]+)*:[ \t]*$"#, with: "", options: .regularExpression)
            if equal(title, name) { headingLocation = location }
        }
        return headingLocation
    }

    private static func equal(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: .caseInsensitive) == .orderedSame
    }

    private static func matches(_ expression: NSRegularExpression, in line: String) -> [NSTextCheckingResult] {
        let range = NSRange(location: 0, length: (line as NSString).length)
        let literals = literalExpression.matches(in: line, range: range)
        return expression.matches(in: line, range: range).filter { match in
            !literals.contains { NSIntersectionRange($0.range, match.range).length > 0 }
        }
    }

    private static let linkExpression = try! NSRegularExpression(
        pattern: #"\[\[([^\[\]\r\n]+)\](?:\[([^\[\]\r\n]*)\])?\]"#
    )
    private static let targetExpression = try! NSRegularExpression(
        pattern: #"(?<!<)<<([^<>\r\n]*[^<>\s])>>(?!>)"#
    )
    private static let literalExpression = try! NSRegularExpression(
        pattern: #"(?:^|[-\s('\"{])([=~])([^\s]|[^\s].*?[^\s])\1(?=$|[-\s.,:!?;'\")}\[])"#
    )
}
