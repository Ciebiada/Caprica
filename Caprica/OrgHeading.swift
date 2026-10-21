import Foundation

/// Shared headline syntax. Ranges are UTF-16 offsets within the supplied line.
/// Stars only start a headline once a space or tab follows them.
struct OrgHeading {
    let range: NSRange
    let markerRange: NSRange
    let prefixRange: NSRange
    /// A task chip is only shown once its token has a trailing space or tab.
    let keywordRange: NSRange

    init?(_ line: String) {
        guard let match = Self.expression.firstMatch(
            in: line, range: NSRange(location: 0, length: (line as NSString).length)
        ) else { return nil }
        range = match.range
        markerRange = match.range(at: 1)
        prefixRange = NSUnionRange(markerRange, match.range(at: 2))
        keywordRange = match.range(at: 3)
    }

    private static let expression = try! NSRegularExpression(
        pattern: #"^(\*+)([\t ]+)(?:([^\s]+)(?=[\t ]))?.*"#
    )
}
