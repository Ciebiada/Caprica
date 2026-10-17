import Foundation

/// An active `<…>` or inactive `[…]` timestamp. Ranges are UTF-16 offsets within
/// the supplied line.
struct OrgTimestamp {
    /// The whole timestamp, brackets included.
    let range: NSRange
    /// The time or time span with its own repeaters.
    let timeRange: NSRange?
    let isActive: Bool

    /// Timestamps can appear anywhere Org text does, as in Org Modern, except
    /// inside a link, whose brackets would otherwise read as an inactive one.
    static func timestamps(in line: String) -> [OrgTimestamp] {
        let text = line as NSString
        let matches = expression.matches(in: line, range: NSRange(location: 0, length: text.length))
        // Most lines have no timestamp; only parse links when one might be inside.
        guard !matches.isEmpty else { return [] }
        let links = OrgLinks.links(in: line)
        return matches.compactMap { match in
            let opening = text.character(at: match.range.location)
            let closing = text.character(at: NSMaxRange(match.range) - 1)
            let isActive = opening == UInt16(UInt8(ascii: "<"))
            guard closing == UInt16(UInt8(ascii: isActive ? ">" : "]")),
                  !links.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 })
            else { return nil }
            let time = match.range(at: 1)
            return OrgTimestamp(
                range: match.range,
                timeRange: time.location == NSNotFound ? nil : time,
                isActive: isActive
            )
        }
    }

    private static let expression = try! NSRegularExpression(
        pattern: #"(?<!\])[<\[]\d{4}-\d{2}-\d{2}(?:[ \t]+[^\d\s\]>]+)?(?:[ \t]+[.+-]+[0-9ymwdh/]+)*(?:[ \t]+(\d{1,2}:\d{2}(?:-\d{1,2}:\d{2})?(?:[ \t]+[.+-]+[0-9ymwdh/]+)*))?[>\]]"#
    )
}
