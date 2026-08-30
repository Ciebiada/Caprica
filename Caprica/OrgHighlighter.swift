//
//  OrgHighlighter.swift
//  Caprica
//

import UIKit

/// Turns parsed Org paragraphs into the attributes TextKit should render with.
@MainActor
enum OrgHighlighter {
    struct Style {
        let range: NSRange
        let attributes: [NSAttributedString.Key: Any]
    }

    /// Styling is substituted at layout time so it stays out of undo, copying and the
    /// plain-text document while still affecting TextKit's font metrics.
    static func styledParagraph(
        for range: NSRange,
        in textStorage: NSTextStorage,
        blockStateCache: OrgBlockParser.Cache,
        isFoldedContent: Bool = false
    ) -> NSTextParagraph? {
        let styles = styles(
            forParagraph: range,
            in: textStorage.mutableString,
            blockStateCache: blockStateCache,
            isFoldedContent: isFoldedContent
        )
        guard !styles.isEmpty else { return nil }

        let styled = NSMutableAttributedString(
            attributedString: textStorage.attributedSubstring(from: range)
        )
        for style in styles {
            styled.addAttributes(style.attributes, range: style.range)
        }
        return NSTextParagraph(attributedString: styled)
    }

    static func styles(inLine line: String) -> [Style] {
        ordinaryStyles(inLine: line)
    }

    static func styles(
        forParagraph range: NSRange,
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache,
        isFoldedContent: Bool = false
    ) -> [Style] {
        if isFoldedContent {
            return [Style(
                range: NSRange(location: 0, length: range.length),
                attributes: [
                    .font: OrgTheme.hiddenMarkerFont,
                    .foregroundColor: UIColor.clear,
                    .paragraphStyle: OrgTheme.foldedContentParagraphStyle
                ]
            )]
        }

        let line = string.substring(with: range)
        switch OrgBlockParser.paragraph(for: range, in: string, cache: blockStateCache) {
        case .ordinary:
            return ordinaryStyles(inLine: line)
        case let .delimiter(prefixRange):
            return delimiterStyles(inLine: line, prefixRange: prefixRange)
        case .sourceBody:
            return sourceStyles(inLine: line)
        case .quoteBody:
            return []
        }
    }

    private static func ordinaryStyles(inLine line: String) -> [Style] {
        var styles = headingStyles(inLine: line)
        if let markerRange = OrgEditing.checkboxMarkerRange(inLine: line) {
            styles.append(Style(
                range: markerRange,
                attributes: [.font: OrgTheme.sourceFont]
            ))
        }
        return styles
    }

    private static func headingStyles(inLine line: String) -> [Style] {
        let nsLine = line as NSString
        guard let match = headingExpression.firstMatch(
            in: line,
            range: NSRange(location: 0, length: nsLine.length)
        ) else {
            return []
        }

        // Org colours the whole headline, stars included, by depth.
        var styles = [
            Style(
                range: match.range,
                attributes: [
                    .font: OrgTheme.headingFont,
                    .foregroundColor: OrgTheme.color(forHeadingLevel: match.range(at: 1).length)
                ]
            )
        ]

        let keywordRange = match.range(at: 2)
        if keywordRange.location != NSNotFound {
            let isDone = nsLine.substring(with: keywordRange) == "DONE"
            styles.append(Style(
                range: keywordRange,
                attributes: [.foregroundColor: isDone ? OrgTheme.doneColor : OrgTheme.todoColor]
            ))
        }
        return styles
    }

    private static func delimiterStyles(inLine line: String, prefixRange: NSRange) -> [Style] {
        let nsLine = line as NSString
        var contentLength = nsLine.length
        while contentLength > 0, [10, 13].contains(nsLine.character(at: contentLength - 1)) {
            contentLength -= 1
        }

        return [
            Style(
                range: NSRange(location: 0, length: contentLength),
                attributes: [.foregroundColor: OrgTheme.blockDelimiterColor]
            ),
            Style(
                range: prefixRange,
                attributes: [
                    .font: OrgTheme.hiddenMarkerFont,
                    .foregroundColor: UIColor.clear
                ]
            )
        ]
    }

    private static func sourceStyles(inLine line: String) -> [Style] {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.firstLineHeadIndent = OrgTheme.sourceIndent
        paragraphStyle.headIndent = OrgTheme.sourceIndent
        return [Style(
            range: NSRange(location: 0, length: (line as NSString).length),
            attributes: [
                .font: OrgTheme.sourceFont,
                .paragraphStyle: paragraphStyle
            ]
        )]
    }

    /// A headline: leading stars, then whitespace or the end of the line, optionally
    /// followed by a task keyword. `.` stops before the paragraph's line break.
    private static let headingExpression = try! NSRegularExpression(
        pattern: #"(?m)^(\*+)(?=[\t ]|$)(?:[\t ]+(TODO|DONE)(?=[\t ]|$))?.*"#
    )
}
