//
//  OrgHighlighter.swift
//  Caprica
//

import UIKit

/// Turns parsed Org paragraphs into the attributes TextKit should render with.
@MainActor
enum OrgHighlighter {
    private enum Emphasis: String {
        case bold = "*"
        case italic = "/"
        case underline = "_"
        case verbatim = "="
        case code = "~"
        case strikeThrough = "+"
    }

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
        isFoldedContent: Bool = false,
        features: OrgFeatures = .default,
        selectedRange: NSRange? = nil
    ) -> NSTextParagraph? {
        let styles = styles(
            forParagraph: range,
            in: textStorage.mutableString,
            blockStateCache: blockStateCache,
            isFoldedContent: isFoldedContent,
            features: features,
            selectedRange: selectedRange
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

    static func styles(
        inLine line: String,
        features: OrgFeatures = .default,
        selectedRange: NSRange? = nil
    ) -> [Style] {
        ordinaryStyles(
            inLine: line,
            paragraphLocation: 0,
            features: features,
            selectedRange: selectedRange
        )
    }

    static func styles(
        forParagraph range: NSRange,
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache,
        isFoldedContent: Bool = false,
        features: OrgFeatures = .default,
        selectedRange: NSRange? = nil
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
            return ordinaryStyles(
                inLine: line,
                paragraphLocation: range.location,
                features: features,
                selectedRange: selectedRange
            )
        case let .delimiter(prefixRange):
            return delimiterStyles(inLine: line, prefixRange: prefixRange)
        case .sourceBody:
            return sourceStyles(inLine: line)
        case .quoteBody:
            return emphasisStyles(
                inLine: line,
                paragraphLocation: range.location,
                features: features,
                selectedRange: selectedRange,
                headingMarkerRange: nil
            )
        }
    }

    private static func ordinaryStyles(
        inLine line: String,
        paragraphLocation: Int,
        features: OrgFeatures,
        selectedRange: NSRange?
    ) -> [Style] {
        if let styles = metadataStyles(inLine: line) {
            return styles
        }

        let headingMarkerRange = headingMatch(inLine: line)?.range(at: 1)
        var styles = headingStyles(inLine: line)
        if let markerRange = OrgEditing.checkboxMarkerRange(inLine: line) {
            styles.append(Style(
                range: markerRange,
                attributes: [.font: OrgTheme.sourceFont]
            ))
        }
        styles.append(contentsOf: emphasisStyles(
            inLine: line,
            paragraphLocation: paragraphLocation,
            features: features,
            selectedRange: selectedRange,
            headingMarkerRange: headingMarkerRange
        ))
        return styles
    }

    /// Org metadata is useful but secondary to the note itself. Keep its keyword
    /// and value readable in the secondary label colour while collapsing the `#+`
    /// sigil, just as block delimiters collapse their structural prefix.
    private static func metadataStyles(inLine line: String) -> [Style]? {
        let nsLine = line as NSString
        guard let match = metadataExpression.firstMatch(
            in: line,
            range: NSRange(location: 0, length: nsLine.length)
        ) else { return nil }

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
                range: match.range(at: 2),
                attributes: [
                    .font: OrgTheme.hiddenMarkerFont,
                    .foregroundColor: UIColor.clear
                ]
            )
        ]
    }

    private static func headingStyles(inLine line: String) -> [Style] {
        let nsLine = line as NSString
        guard let match = headingMatch(inLine: line) else {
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

    private static func headingMatch(inLine line: String) -> NSTextCheckingResult? {
        headingExpression.firstMatch(
            in: line,
            range: NSRange(location: 0, length: (line as NSString).length)
        )
    }

    private static func emphasisStyles(
        inLine line: String,
        paragraphLocation: Int,
        features: OrgFeatures,
        selectedRange: NSRange?,
        headingMarkerRange: NSRange?
    ) -> [Style] {
        let nsLine = line as NSString
        let searchStart = headingMarkerRange.map { NSMaxRange($0) } ?? 0
        guard searchStart < nsLine.length,
              tableHorizontalRuleExpression.firstMatch(
                in: line,
                range: NSRange(location: 0, length: nsLine.length)
              ) == nil else {
            return []
        }

        var styles: [Style] = []
        appendEmphasisStyles(
            inLine: line,
            nsLine: nsLine,
            searchRange: NSRange(location: searchStart, length: nsLine.length - searchStart),
            paragraphLocation: paragraphLocation,
            features: features,
            selectedRange: selectedRange,
            isHeading: headingMarkerRange != nil,
            lineIsTableRow: lineIsTableRowExpression.firstMatch(
                in: line,
                range: NSRange(location: 0, length: nsLine.length)
            ) != nil,
            inheritedBold: false,
            inheritedItalic: false,
            styles: &styles
        )
        return styles
    }

    private static func appendEmphasisStyles(
        inLine line: String,
        nsLine: NSString,
        searchRange: NSRange,
        paragraphLocation: Int,
        features: OrgFeatures,
        selectedRange: NSRange?,
        isHeading: Bool,
        lineIsTableRow: Bool,
        inheritedBold: Bool,
        inheritedItalic: Bool,
        styles: inout [Style]
    ) {
        emphasisExpression.enumerateMatches(
            in: line,
            range: searchRange
        ) { match, _, _ in
            guard let match,
                  let emphasis = Emphasis(rawValue: nsLine.substring(with: match.range(at: 2)))
            else { return }

            let contentRange = match.range(at: 3)
            if lineIsTableRow, nsLine.substring(with: contentRange).contains("|") {
                return
            }

            let openingMarkerRange = match.range(at: 2)
            let closingMarkerRange = match.range(at: 4)
            let markupRange = NSRange(
                location: openingMarkerRange.location,
                length: NSMaxRange(closingMarkerRange) - openingMarkerRange.location
            )
            let isBold = inheritedBold || emphasis == .bold
            let isItalic = inheritedItalic || emphasis == .italic
            let attributes: [NSAttributedString.Key: Any]
            switch emphasis {
            case .bold, .italic:
                attributes = [.font: emphasisFont(
                    isBold: isBold,
                    isItalic: isItalic,
                    isHeading: isHeading
                )]
            case .underline:
                attributes = [.underlineStyle: NSUnderlineStyle.single.rawValue]
            case .verbatim, .code:
                attributes = [.font: OrgTheme.sourceFont]
            case .strikeThrough:
                attributes = [.strikethroughStyle: NSUnderlineStyle.single.rawValue]
            }
            styles.append(Style(range: markupRange, attributes: attributes))

            if features.hideEmphasisMarkers,
               !selection(
                    selectedRange,
                    touches: markupRange,
                    paragraphLocation: paragraphLocation
               ) {
                let hiddenAttributes: [NSAttributedString.Key: Any] = [
                    .font: OrgTheme.hiddenMarkerFont,
                    .foregroundColor: UIColor.clear
                ]
                styles.append(Style(range: openingMarkerRange, attributes: hiddenAttributes))
                styles.append(Style(range: closingMarkerRange, attributes: hiddenAttributes))
            }

            guard emphasis != .verbatim, emphasis != .code else { return }
            appendEmphasisStyles(
                inLine: line,
                nsLine: nsLine,
                searchRange: contentRange,
                paragraphLocation: paragraphLocation,
                features: features,
                selectedRange: selectedRange,
                isHeading: isHeading,
                lineIsTableRow: lineIsTableRow,
                inheritedBold: isBold,
                inheritedItalic: isItalic,
                styles: &styles
            )
        }
    }

    private static func emphasisFont(
        isBold: Bool,
        isItalic: Bool,
        isHeading: Bool
    ) -> UIFont {
        if isHeading {
            return isItalic ? OrgTheme.headingItalicFont : OrgTheme.headingFont
        }
        if isBold, isItalic {
            return OrgTheme.boldItalicFont
        }
        return isBold ? OrgTheme.boldFont : OrgTheme.italicFont
    }

    private static func selection(
        _ selection: NSRange?,
        touches localRange: NSRange,
        paragraphLocation: Int
    ) -> Bool {
        guard let selection else { return false }
        let range = NSRange(
            location: paragraphLocation + localRange.location,
            length: localRange.length
        )
        // Closed intervals are intentional for a caret: immediately before the
        // opening marker and immediately after the closing marker both reveal it.
        return selection.location <= NSMaxRange(range)
            && NSMaxRange(selection) >= range.location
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

    /// A colon distinguishes real Org keywords from ordinary text that happens to
    /// begin with `#+`. Keyword names use Org's portable ASCII spelling.
    private static let metadataExpression = try! NSRegularExpression(
        pattern: #"^([\t ]*)(#\+)[A-Z0-9_]+:"#,
        options: [.caseInsensitive]
    )

    /// Org's default emphasis boundaries: a marker starts at a line boundary or
    /// after whitespace/select punctuation, neither inner edge may be whitespace,
    /// and the closing marker must be followed by a permitted boundary.
    private static let emphasisExpression = try! NSRegularExpression(
        pattern: #"(?m)(^|[-\s(\x{27}\x{22}{])([*/_+=~])([^\s]|[^\s].*?[^\s])(\2)(?=$|[-\s.,:!?;\x{27}\x{22})}\[])"#
    )

    private static let tableHorizontalRuleExpression = try! NSRegularExpression(
        pattern: #"^[\t ]*(?:\|[-+]+\|?|\+[-+]+\+)[\t ]*(?:\r?\n)?$"#
    )

    private static let lineIsTableRowExpression = try! NSRegularExpression(
        pattern: #"^[\t ]*\|"#
    )
}
