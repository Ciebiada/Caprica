//
//  OrgHighlighter.swift
//  Caprica
//

import UIKit

extension NSAttributedString.Key {
    static let orgTargetSymbol = NSAttributedString.Key("orgTargetSymbol")
    static let orgHighlightIncludesLeadingKern = NSAttributedString.Key("orgHighlightIncludesLeadingKern")
    static let orgListMarkerSymbol = NSAttributedString.Key("orgListMarkerSymbol")
    static let orgTaskHighlight = NSAttributedString.Key("orgTaskHighlight")
    /// A plain text highlight that covers exactly the marked characters, with none
    /// of the padding task highlights have.
    static let orgSearchHighlight = NSAttributedString.Key("orgSearchHighlight")
    static let orgSourceBlockBackground = NSAttributedString.Key("orgSourceBlockBackground")
}

/// Hidden paragraphs still participate in layout and retain their document ranges.
/// Suppress drawing as well as shrinking glyphs: system spelling/correction
/// decorations can override a paragraph's transparent foreground at render time.
final class FoldedTextLayoutFragment: NSTextLayoutFragment {
    override func draw(at point: CGPoint, in context: CGContext) {}
}

/// Draws task backgrounds and fold markers with their paragraph, without adding
/// presentation characters to the document or synchronizing a separate overlay.
final class TaskTextLayoutFragment: NSTextLayoutFragment {
    var foldMarker: NSAttributedString?
    var sourceBlockBackground: UIColor?
    var sourceBlockWidth: CGFloat = 0

    private var sourceBlockRect: CGRect? {
        guard sourceBlockBackground != nil, sourceBlockWidth > 0 else { return nil }
        // A paragraph ending in a newline can temporarily own TextKit's extra line
        // fragment while the caret sits at the start of the following empty line.
        // Derive both edges only from fragments containing document characters, so
        // caret state cannot change the block's height. Half of the normal line
        // spacing belongs to each edge; adjacent source paragraphs then meet with no
        // seam while the outer top and bottom padding remain equal.
        guard let first = textLineFragments.first(where: { $0.characterRange.length > 0 }),
              let last = textLineFragments.last(where: { $0.characterRange.length > 0 }) else { return nil }
        let halfSpacing = OrgTheme.bodyParagraphStyle.lineSpacing / 2
        // Adjacent layout fragments can land on fractional device pixels. A
        // one-pixel overlap prevents their separately drawn fills from exposing an
        // antialiased seam; applying it to both edges keeps the outer padding even.
        let pixelOverlap = 1 / max(UITraitCollection.current.displayScale, 1)
        let top = first.typographicBounds.minY - halfSpacing - pixelOverlap
        let bottom = last.typographicBounds.maxY + halfSpacing + pixelOverlap
        return CGRect(
            x: -layoutFragmentFrame.minX,
            y: top,
            width: sourceBlockWidth,
            height: bottom - top
        )
    }

    var foldMarkerRect: CGRect? {
        guard let foldMarker,
              let line = textLineFragments.last(where: {
                  !$0.attributedString.attributedSubstring(from: $0.characterRange)
                      .string.trimmingCharacters(in: .newlines).isEmpty
              }) else { return nil }
        let size = foldMarker.size()
        return CGRect(
            x: line.typographicBounds.maxX,
            y: line.typographicBounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    override var renderingSurfaceBounds: CGRect {
        var bounds = super.renderingSurfaceBounds
        if let rect = sourceBlockRect { bounds = bounds.union(rect) }
        if let rect = foldMarkerRect { bounds = bounds.union(rect) }
        return bounds
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        func fill(_ rect: CGRect, with color: UIColor) {
            context.saveGState()
            context.setFillColor(color.cgColor)
            context.fill(rect.offsetBy(dx: point.x, dy: point.y))
            context.restoreGState()
        }
        if let color = sourceBlockBackground, let rect = sourceBlockRect {
            fill(rect, with: color)
        }
        for line in textLineFragments {
            line.attributedString.enumerateAttribute(
                .orgSearchHighlight, in: line.characterRange
            ) { value, range, _ in
                guard let color = value as? UIColor else { return }
                fill(Self.highlightRect(for: range, in: line, padding: 0), with: color)
            }
            let attributedString = line.attributedString
            attributedString.enumerateAttribute(
                .orgTaskHighlight,
                in: line.characterRange
            ) { value, range, _ in
                guard let color = value as? UIColor else { return }
                let includesLeadingKern = attributedString.attribute(
                    .orgHighlightIncludesLeadingKern, at: range.location, effectiveRange: nil
                ) as? Bool == true
                fill(Self.highlightRect(
                    for: range, in: line, includesLeadingKern: includesLeadingKern
                ), with: color)
            }
        }
        super.draw(at: point, in: context)
        UIGraphicsPushContext(context)
        for line in textLineFragments {
            line.attributedString.enumerateAttribute(.orgListMarkerSymbol, in: line.characterRange) { value, range, _ in
                guard let symbol = value as? String,
                      let font = line.attributedString.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont,
                      let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(
                        pointSize: font.pointSize * (symbol == "plus" || symbol == "minus" ? 0.7 : 1),
                        weight: .regular
                      ))?.withTintColor(OrgTheme.textColor, renderingMode: .alwaysOriginal) else { return }
                let start = line.locationForCharacter(at: range.location).x
                // Both kinds of marker occupy the same cell, including the
                // extra advance reserved by a regular bullet's kerning.
                let width = OrgTheme.listMarkerWidth
                let bounds = line.typographicBounds
                // Optically align the symbol with the label rather than the line box.
                let markerVerticalOffset: CGFloat = -0.5
                image.draw(in: CGRect(
                    x: point.x + bounds.minX + start + (width - image.size.width) / 2,
                    y: point.y + bounds.midY - image.size.height / 2 + markerVerticalOffset,
                    width: image.size.width, height: image.size.height
                ))
            }
        }
        for line in textLineFragments {
            line.attributedString.enumerateAttribute(.orgTargetSymbol, in: line.characterRange) { value, range, _ in
                guard value != nil else { return }
                let marker = OrgTheme.targetMarker
                let start: CGFloat
                if value as? String == "inline" {
                    let kern = (line.attributedString.attribute(
                        .kern, at: range.location, effectiveRange: nil
                    ) as? NSNumber)?.doubleValue ?? 0
                    // TextKit splits extra kerning across the insertion point.
                    // Back up by half to reach the preceding glyph's visual edge,
                    // then leave the chip's normal padding before the icon.
                    start = line.locationForCharacter(at: NSMaxRange(range)).x
                        - kern / 2 + OrgTheme.taskHighlightHorizontalPadding
                } else {
                    let precedingKern = range.location > line.characterRange.location
                        ? (line.attributedString.attribute(
                            .kern, at: range.location - 1, effectiveRange: nil
                        ) as? NSNumber)?.doubleValue ?? 0
                        : 0
                    start = line.locationForCharacter(at: range.location).x + precedingKern / 2
                }
                marker.draw(at: CGPoint(
                    x: point.x + line.typographicBounds.minX + start,
                    y: point.y + line.typographicBounds.midY - marker.size().height / 2
                ))
            }
        }
        UIGraphicsPopContext()
        if let foldMarker, let rect = foldMarkerRect {
            context.saveGState()
            UIGraphicsPushContext(context)
            foldMarker.draw(at: CGPoint(x: point.x + rect.minX, y: point.y + rect.minY))
            UIGraphicsPopContext()
            context.restoreGState()
        }
    }

    static func highlightRect(
        for range: NSRange, in line: NSTextLineFragment,
        includesLeadingKern: Bool = false,
        padding: CGFloat = OrgTheme.taskHighlightHorizontalPadding
    ) -> CGRect {
        func kern(at location: Int) -> CGFloat {
            guard NSLocationInRange(location, line.characterRange) else { return 0 }
            return (line.attributedString.attribute(
                .kern, at: location, effectiveRange: nil
            ) as? NSNumber)?.doubleValue ?? 0
        }

        // TextKit puts the insertion position halfway through the preceding
        // character's extra kerning. Recover the glyph edges before adding padding.
        let leadingKern = kern(at: range.location - 1)
        let start = line.locationForCharacter(at: range.location).x
            + (includesLeadingKern
                ? -leadingKern / 2 + padding
                : leadingKern / 2)
        let end = line.locationForCharacter(at: NSMaxRange(range)).x - kern(at: NSMaxRange(range) - 1) / 2
        let bounds = line.typographicBounds
        return CGRect(
            x: bounds.minX + start,
            y: bounds.minY,
            width: end - start,
            height: bounds.height
        ).insetBy(dx: -padding, dy: 0)
    }
}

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
        selectedRange: NSRange? = nil,
        searchHighlight: NSRange? = nil
    ) -> NSTextParagraph? {
        var styles = styles(
            forParagraph: range,
            in: textStorage.mutableString,
            blockStateCache: blockStateCache,
            isFoldedContent: isFoldedContent,
            features: features,
            selectedRange: selectedRange
        )
        if let searchHighlight {
            let overlap = NSIntersectionRange(range, searchHighlight)
            if overlap.length > 0 {
                styles.append(Style(
                    range: NSRange(location: overlap.location - range.location, length: overlap.length),
                    attributes: [.orgSearchHighlight: OrgTheme.searchHighlightColor]
                ))
            }
        }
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
                todoKeywords: blockStateCache.todoKeywords(in: string),
                features: features,
                selectedRange: selectedRange
            )
        case let .delimiter(prefixRange):
            return delimiterStyles(
                inLine: line,
                prefixRange: prefixRange,
                paragraphLocation: range.location,
                features: features,
                selectedRange: selectedRange,
                backgroundColor: OrgTheme.sourceBlockBackgroundColor
            )
        case .sourceBody:
            return sourceStyles(inLine: line)
        case .quoteBody:
            var styles = [Style(
                range: NSRange(location: 0, length: (line as NSString).length),
                attributes: [
                    .orgSourceBlockBackground: OrgTheme.sourceBlockBackgroundColor
                ]
            )]
            styles.append(contentsOf: emphasisStyles(
                inLine: line,
                paragraphLocation: range.location,
                features: features,
                selectedRange: selectedRange,
                headingMarkerRange: nil
            ))
            styles.append(contentsOf: linkStyles(
                inLine: line, paragraphLocation: range.location, paragraph: .quoteBody,
                features: features, selectedRange: selectedRange
            ))
            return styles
        }
    }

    private static func ordinaryStyles(
        inLine line: String,
        paragraphLocation: Int,
        todoKeywords: OrgTodoKeywords,
        features: OrgFeatures,
        selectedRange: NSRange?
    ) -> [Style] {
        let nsLine = line as NSString
        if let match = metadataExpression.firstMatch(
            in: line,
            range: NSRange(location: 0, length: nsLine.length)
        ) {
            return delimiterStyles(
                inLine: line,
                prefixRange: match.range(at: 2),
                paragraphLocation: paragraphLocation,
                features: features,
                selectedRange: selectedRange
            )
        }

        let headingMatch = OrgHeading(line)
        let headingMarkerRange = headingMatch?.markerRange
        var styles = headingStyles(match: headingMatch, inLine: line, todoKeywords: todoKeywords)
        let bulletRange = OrgEditing.listBulletRange(inLine: line)
        if let markerRange = OrgEditing.checkboxMarkerRange(inLine: line) {
            var attributes: [NSAttributedString.Key: Any] = [.font: OrgTheme.sourceFont]
            if features.nativeCheckboxes {
                let state = nsLine.substring(with: markerRange)
                attributes[.orgListMarkerSymbol] = features.checkboxStyle.symbol(for: state)
                attributes[.foregroundColor] = UIColor.clear
            }
            styles.append(Style(range: markerRange, attributes: attributes))
            if features.nativeCheckboxes, let bulletRange {
                // Collapse the bullet and its spacing, preserving the source text.
                styles.append(Style(
                    range: NSRange(location: bulletRange.location, length: markerRange.location - bulletRange.location),
                    attributes: [.font: OrgTheme.hiddenMarkerFont, .foregroundColor: UIColor.clear]
                ))
            }
        } else if let bulletRange {
            let bullet = nsLine.substring(with: bulletRange)
            let font = OrgTheme.sourceFont
            let bulletWidth = (bullet as NSString).size(withAttributes: [.font: font]).width
            styles.append(Style(range: bulletRange, attributes: [
                .font: font,
                .foregroundColor: UIColor.clear,
                .kern: OrgTheme.listMarkerWidth - bulletWidth,
                .orgListMarkerSymbol: bullet == "+" ? "plus" : "minus"
            ]))
        }
        if let bulletRange, bulletRange.location > 0 {
            // Wider monospaced spaces give each nesting level more room while
            // retaining the document's original indentation and Dynamic Type scale.
            styles.append(Style(
                range: NSRange(location: 0, length: bulletRange.location),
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
        styles.append(contentsOf: linkStyles(
            inLine: line, paragraphLocation: paragraphLocation,
            features: features, selectedRange: selectedRange
        ))
        styles.append(contentsOf: planningStyles(
            inLine: line, paragraphLocation: paragraphLocation,
            features: features, selectedRange: selectedRange
        ))
        return styles
    }

    private static func linkStyles(
        inLine line: String, paragraphLocation: Int,
        paragraph: OrgBlockParser.Paragraph = .ordinary,
        features: OrgFeatures, selectedRange: NSRange?
    ) -> [Style] {
        guard OrgLinks.supportsLinks(inLine: line, paragraph: paragraph) else { return [] }
        var styles: [Style] = []
        for link in OrgLinks.links(in: line) {
            styles.append(Style(range: link.range, attributes: [
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]))
            let markers = hiddenMarkerStyles(
                opening: NSRange(location: link.range.location, length: link.labelRange.location - link.range.location),
                closing: NSRange(location: NSMaxRange(link.labelRange), length: NSMaxRange(link.range) - NSMaxRange(link.labelRange)),
                markupRange: link.range, paragraphLocation: paragraphLocation,
                features: features, selectedRange: selectedRange
            )
            for marker in markers {
                var attributes = marker.attributes
                attributes[.underlineStyle] = 0
                styles.append(Style(range: marker.range, attributes: attributes))
            }
        }
        for target in OrgLinks.targets(in: line) {
            let markers = hiddenMarkerStyles(
                opening: NSRange(location: target.range.location, length: 2),
                closing: NSRange(location: NSMaxRange(target.nameRange), length: 2),
                markupRange: target.range, paragraphLocation: paragraphLocation,
                features: features, selectedRange: selectedRange
            )
            styles.append(contentsOf: markers)
            styles.append(Style(range: target.nameRange, attributes: [
                .foregroundColor: OrgTheme.doneColor
            ]))
            styles.append(Style(
                range: NSRange(location: NSMaxRange(target.nameRange) - 1, length: 1),
                attributes: [.kern: OrgTheme.taskHighlightHorizontalPadding]
            ))
            // Reserve the chip's left padding after the preceding character,
            // just like TODO chips, so the background cannot consume its space.
            if target.range.location > 0 {
                styles.append(Style(range: NSRange(location: target.range.location - 1, length: 1),
                                    attributes: [.kern: OrgTheme.taskHighlightHorizontalPadding]))
            }
            let font = OrgTheme.bodyFont
            let width = OrgTheme.targetMarker.size().width
            if markers.isEmpty {
                // Keep the Org delimiters outside the chip and reserve an inline
                // cell for the chip's padding and icon before the target name.
                styles.append(Style(range: target.nameRange, attributes: [
                    .orgTaskHighlight: OrgTheme.doneHighlightColor,
                    .orgHighlightIncludesLeadingKern: true
                ]))
                styles.append(Style(
                    range: NSRange(location: target.nameRange.location - 1, length: 1),
                    attributes: [
                        .font: font,
                        .orgTargetSymbol: "inline",
                        .kern: width + OrgTheme.taskHighlightHorizontalPadding
                    ]
                ))
            } else {
                // Hidden delimiters collapse into the icon's ordinary glyph cell.
                styles.append(Style(range: NSRange(
                    location: target.range.location,
                    length: NSMaxRange(target.nameRange) - target.range.location
                ), attributes: [.orgTaskHighlight: OrgTheme.doneHighlightColor]))
                styles.append(Style(
                    range: NSRange(location: target.nameRange.location - 1, length: 1),
                    attributes: [.kern: 0]
                ))
                // A normal glyph cell avoids unstable caret geometry from putting
                // a large kern on the nearly zero-sized hidden-marker font.
                let glyphWidth = ("<" as NSString).size(withAttributes: [.font: font]).width
                styles.append(Style(
                    range: NSRange(location: target.range.location, length: 1),
                    attributes: [
                        .font: font,
                        .orgTargetSymbol: "replacement",
                        .kern: width - glyphWidth
                    ]
                ))
            }
        }
        return styles
    }

    private static func planningStyles(
        inLine line: String, paragraphLocation: Int,
        features: OrgFeatures, selectedRange: NSRange?
    ) -> [Style] {
        let nsLine = line as NSString
        let matches = planningTimestampExpression.matches(
            in: line, range: NSRange(location: 0, length: nsLine.length)
        )
        var styles: [Style] = []
        var previousEnd = 0
        for match in matches {
            // Matches include leading whitespace; stop at any intervening prose.
            guard match.range.location == previousEnd else { break }

            let isActive = nsLine.substring(with: match.range(at: 1)) != "CLOSED:"
            let brackets = nsLine.substring(with: match.range(at: 3))
                + nsLine.substring(with: match.range(at: 6))
            guard brackets == (isActive ? "<>" : "[]") else { break }

            styles.append(Style(range: match.range(at: 1), attributes: [
                .foregroundColor: OrgTheme.planningKeywordColor
            ]))

            let timestamp = match.range(at: 2)
            let time = match.range(at: 5)
            var date = match.range(at: 4)
            if time.location != NSNotFound {
                // Org Modern includes the separator in the date face so the two
                // backgrounds meet while the plain-text timestamp keeps its space.
                date.length = time.location - date.location
            }
            let dateColors = isActive
                ? (OrgTheme.activeDateColor, OrgTheme.activeDateHighlightColor)
                : (OrgTheme.inactiveDateColor, OrgTheme.inactiveDateHighlightColor)
            let timeColors = isActive
                ? (OrgTheme.activeTimeColor, OrgTheme.activeTimeHighlightColor)
                : (OrgTheme.inactiveTimeColor, OrgTheme.inactiveTimeHighlightColor)
            for (range, foreground, background, font) in [
                (date, dateColors.0, dateColors.1, OrgTheme.bodyFont),
                (time, timeColors.0, timeColors.1, OrgTheme.taskKeywordFont)
            ] where range.location != NSNotFound {
                styles.append(Style(range: range, attributes: [
                    .font: font, .foregroundColor: foreground, .orgTaskHighlight: background
                ]))
                for location in [range.location - 1, NSMaxRange(range) - 1] {
                    styles.append(Style(range: NSRange(location: location, length: 1), attributes: [
                        .kern: OrgTheme.taskHighlightHorizontalPadding
                    ]))
                }
            }
            if time.location != NSNotFound {
                styles.append(Style(range: NSRange(location: time.location - 1, length: 1), attributes: [
                    .kern: 2 * OrgTheme.taskHighlightHorizontalPadding
                ]))
            }
            if features.hideEmphasisMarkers && !selection(
                selectedRange, touches: timestamp, paragraphLocation: paragraphLocation
            ) {
                for location in [timestamp.location, NSMaxRange(timestamp) - 1] {
                    styles.append(Style(range: NSRange(location: location, length: 1), attributes: [
                        .font: OrgTheme.hiddenMarkerFont, .foregroundColor: UIColor.clear
                    ]))
                }
            }
            previousEnd = NSMaxRange(match.range)
        }
        return styles
    }

    private static let planningTimestampExpression = try! NSRegularExpression(
        pattern: #"(?:^|[ \t]+)(SCHEDULED:|DEADLINE:|CLOSED:)[ \t]*(([<\[])(\d{4}-\d{2}-\d{2}(?:[ \t]+[^\d\s\]>]+)?(?:[ \t]+[.+-]+[0-9ymwdh/]+)*)(?:[ \t]+(\d{1,2}:\d{2}(?:-\d{1,2}:\d{2})?(?:[ \t]+[.+-]+[0-9ymwdh/]+)*))?([>\]]))"#
    )

    private static func headingStyles(
        match: OrgHeading?,
        inLine line: String,
        todoKeywords: OrgTodoKeywords
    ) -> [Style] {
        let nsLine = line as NSString
        guard let match else { return [] }
        let level = match.markerRange.length
        var keywordRange = match.keywordRange
        if keywordRange.location != NSNotFound,
           !todoKeywords.contains(nsLine.substring(with: keywordRange)) {
            keywordRange = NSRange(location: NSNotFound, length: 0)
        }
        let isDone = keywordRange.location != NSNotFound
            && todoKeywords.completed.contains(nsLine.substring(with: keywordRange))

        // Org colours the whole headline, stars included, by depth.
        var styles = [
            Style(
                range: match.range,
                attributes: [
                    .font: OrgTheme.headingFont(),
                    .foregroundColor: isDone
                        ? OrgTheme.doneHeadingColor
                        : OrgTheme.headingColor(for: level)
                ]
            )
        ]

        guard keywordRange.location != NSNotFound else { return styles }

        styles.append(Style(
            range: keywordRange,
            attributes: [
                .font: OrgTheme.taskKeywordFont,
                .foregroundColor: isDone ? OrgTheme.doneColor : OrgTheme.todoColor,
                .orgTaskHighlight: isDone
                    ? OrgTheme.doneHighlightColor
                    : OrgTheme.todoHighlightColor
            ]
        ))

        // The heading pattern guarantees separators on both sides. Reserve the
        // chip's padding before and after its glyphs. Keep right padding off the
        // trailing space so the end-of-line caret includes it before typing a title.
        for location in [keywordRange.location - 1, NSMaxRange(keywordRange) - 1] {
            styles.append(Style(
                range: NSRange(location: location, length: 1),
                attributes: [.kern: OrgTheme.taskHighlightHorizontalPadding]
            ))
        }
        return styles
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
            lineIsTableRow: lineIsTableRowExpression.firstMatch(
                in: line,
                range: NSRange(location: 0, length: nsLine.length)
            ) != nil,
            inheritedBold: false,
            inheritedItalic: false,
            isHeading: headingMarkerRange != nil,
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
        lineIsTableRow: Bool,
        inheritedBold: Bool,
        inheritedItalic: Bool,
        isHeading: Bool,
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
            case .verbatim:
                attributes = [
                    .font: isHeading
                        ? OrgTheme.headingFont(monospaced: true)
                        : OrgTheme.sourceFont,
                    .foregroundColor: OrgTheme.inlineCodeColor,
                    .backgroundColor: OrgTheme.verbatimBackgroundColor
                ]
            case .code:
                attributes = [
                    .font: isHeading
                        ? OrgTheme.headingFont(monospaced: true)
                        : OrgTheme.sourceFont,
                    .foregroundColor: OrgTheme.inlineCodeColor
                ]
            case .strikeThrough:
                attributes = [.strikethroughStyle: NSUnderlineStyle.single.rawValue]
            }
            styles.append(Style(range: markupRange, attributes: attributes))

            styles.append(contentsOf: hiddenMarkerStyles(
                opening: openingMarkerRange, closing: closingMarkerRange,
                markupRange: markupRange, paragraphLocation: paragraphLocation,
                features: features, selectedRange: selectedRange
            ))

            guard emphasis != .verbatim, emphasis != .code else { return }
            appendEmphasisStyles(
                inLine: line,
                nsLine: nsLine,
                searchRange: contentRange,
                paragraphLocation: paragraphLocation,
                features: features,
                selectedRange: selectedRange,
                lineIsTableRow: lineIsTableRow,
                inheritedBold: isBold,
                inheritedItalic: isItalic,
                isHeading: isHeading,
                styles: &styles
            )
        }
    }

    private static func emphasisFont(
        isBold: Bool,
        isItalic: Bool,
        isHeading: Bool
    ) -> UIFont {
        var traits: UIFontDescriptor.SymbolicTraits = []
        if isBold { traits.insert(.traitBold) }
        if isItalic { traits.insert(.traitItalic) }
        if isHeading {
            return OrgTheme.headingFont(with: traits)
        }
        if isBold, isItalic {
            return OrgTheme.boldItalicFont
        }
        return isBold ? OrgTheme.boldFont : OrgTheme.italicFont
    }

    private static func hiddenMarkerStyles(
        opening: NSRange, closing: NSRange, markupRange: NSRange,
        paragraphLocation: Int, features: OrgFeatures, selectedRange: NSRange?
    ) -> [Style] {
        guard features.hideEmphasisMarkers,
              !selection(selectedRange, touches: markupRange, paragraphLocation: paragraphLocation)
        else { return [] }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: OrgTheme.hiddenMarkerFont, .foregroundColor: UIColor.clear
        ]
        return [Style(range: opening, attributes: attributes), Style(range: closing, attributes: attributes)]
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

    private static func delimiterStyles(
        inLine line: String,
        prefixRange: NSRange,
        paragraphLocation: Int,
        features: OrgFeatures,
        selectedRange: NSRange?,
        backgroundColor: UIColor? = nil
    ) -> [Style] {
        let nsLine = line as NSString
        var contentLength = nsLine.length
        while contentLength > 0, [10, 13].contains(nsLine.character(at: contentLength - 1)) {
            contentLength -= 1
        }

        var delimiterAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: OrgTheme.blockDelimiterColor
        ]
        if let backgroundColor {
            delimiterAttributes[.orgSourceBlockBackground] = backgroundColor
        }
        var styles = [
            Style(
                range: NSRange(
                    location: 0,
                    length: backgroundColor == nil ? contentLength : nsLine.length
                ),
                attributes: delimiterAttributes
            )
        ]
        if features.hideEmphasisMarkers && !selection(
            selectedRange,
            touches: NSRange(location: 0, length: contentLength),
            paragraphLocation: paragraphLocation
        ) {
            styles.append(Style(
                range: prefixRange,
                attributes: [
                    .font: OrgTheme.hiddenMarkerFont,
                    .foregroundColor: UIColor.clear
                ]
            ))
        }
        return styles
    }

    private static func sourceStyles(inLine line: String) -> [Style] {
        return [Style(
            range: NSRange(location: 0, length: (line as NSString).length),
            attributes: [
                .font: OrgTheme.sourceBlockFont,
                .foregroundColor: OrgTheme.sourceBlockTextColor,
                .orgSourceBlockBackground: OrgTheme.sourceBlockBackgroundColor,
                .paragraphStyle: OrgTheme.bodyParagraphStyle
            ]
        )]
    }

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
