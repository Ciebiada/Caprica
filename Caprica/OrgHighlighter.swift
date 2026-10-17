//
//  OrgHighlighter.swift
//  Caprica
//

import UIKit

extension NSAttributedString.Key {
    static let orgTargetSymbol = NSAttributedString.Key("orgTargetSymbol")
    static let orgListMarkerSymbol = NSAttributedString.Key("orgListMarkerSymbol")
    /// The background color of a rounded, Notes-style highlight.
    static let orgHighlight = NSAttributedString.Key("orgHighlight")
    /// The `UIRectCorner` raw value of the corners a highlight rounds. Joined
    /// highlights leave their shared edges square and unpadded. Defaults to all.
    static let orgHighlightCorners = NSAttributedString.Key("orgHighlightCorners")
    static let orgSearchHighlight = NSAttributedString.Key("orgSearchHighlight")
    static let orgSourceBlockBackground = NSAttributedString.Key("orgSourceBlockBackground")
    /// An `OrgHeadingBullet` drawn in place of a headline's stars.
    static let orgHeadingBullet = NSAttributedString.Key("orgHeadingBullet")
}

/// Org Modern's replacement for a headline's stars: ◉ ○ ◈ ◇, then ✳ for every
/// deeper level. They are drawn as paths rather than text: the system fonts lack
/// these characters, and fallback fonts give them their own size and baseline.
struct OrgHeadingBullet: Hashable {
    let level: Int
    let color: UIColor

    /// A little taller than the heading's capitals. It overhangs the star cell it
    /// replaces, but stays inside half the kerning, so it cannot reach the title or
    /// the caret after it.
    func draw(in context: CGContext, center: CGPoint, capHeight: CGFloat, cellWidth: CGFloat) {
        let lineWidth = max(1, capHeight * 0.11)
        let diameter = min(capHeight * 1.2, cellWidth * 1.4)
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(color.cgColor)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)

        func diamond(radius: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: [
                CGPoint(x: center.x, y: center.y - radius),
                CGPoint(x: center.x + radius, y: center.y),
                CGPoint(x: center.x, y: center.y + radius),
                CGPoint(x: center.x - radius, y: center.y)
            ])
            path.closeSubpath()
            return path
        }

        switch level {
        case 1, 2:
            // Strokes straddle their path; inset it so the ring keeps its diameter.
            let ring = (diameter - lineWidth) / 2
            context.strokeEllipse(in: CGRect(
                x: center.x - ring, y: center.y - ring, width: ring * 2, height: ring * 2
            ))
            if level == 1 {
                let dot = diameter * 0.21
                context.fillEllipse(in: CGRect(
                    x: center.x - dot, y: center.y - dot, width: dot * 2, height: dot * 2
                ))
            }
        case 3, 4:
            // A diamond looks smaller than a circle of the same width. Its mitred
            // corners reach about one stroke width past the path.
            let radius = min(diameter * 0.62, cellWidth * 0.7)
            context.addPath(diamond(radius: radius - lineWidth * 0.7))
            context.strokePath()
            if level == 3 {
                context.addPath(diamond(radius: radius * 0.42))
                context.fillPath()
            }
        default:
            let radius = diameter / 2
            context.setLineCap(.round)
            for spoke in 0..<4 {
                let angle = CGFloat(spoke) * .pi / 4
                let offset = CGPoint(x: radius * cos(angle), y: radius * sin(angle))
                context.move(to: CGPoint(x: center.x - offset.x, y: center.y - offset.y))
                context.addLine(to: CGPoint(x: center.x + offset.x, y: center.y + offset.y))
            }
            context.strokePath()
        }
    }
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
        let pixelOverlap = 1 / Self.displayScale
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
        func fill(_ rect: CGRect, with color: UIColor, corners: UIRectCorner = [], cornerRadius: CGFloat = 0) {
            context.saveGState()
            context.setFillColor(color.cgColor)
            let rect = rect.offsetBy(dx: point.x, dy: point.y)
            if corners.isEmpty || cornerRadius == 0 {
                context.fill(rect)
            } else {
                context.addPath(UIBezierPath(
                    roundedRect: rect,
                    byRoundingCorners: corners,
                    cornerRadii: CGSize(width: cornerRadius, height: cornerRadius)
                ).cgPath)
                context.fillPath()
            }
            context.restoreGState()
        }
        if let color = sourceBlockBackground, let rect = sourceBlockRect {
            fill(rect, with: color)
        }
        for line in textLineFragments {
            for key in [NSAttributedString.Key.orgHighlight, .orgSearchHighlight] {
                line.attributedString.enumerateAttribute(key, in: line.characterRange) { value, range, _ in
                    guard let color = value as? UIColor else { return }
                    let corners = (line.attributedString.attribute(
                        .orgHighlightCorners, at: range.location, effectiveRange: nil
                    ) as? UInt).map(UIRectCorner.init) ?? .allCorners
                    fill(
                        Self.highlightRect(for: range, in: line, corners: corners),
                        with: color,
                        corners: corners,
                        cornerRadius: OrgTheme.highlightCornerRadius
                    )
                }
            }
        }
        super.draw(at: point, in: context)
        for line in textLineFragments {
            line.attributedString.enumerateAttribute(.orgHeadingBullet, in: line.characterRange) { value, range, _ in
                guard let bullet = value as? OrgHeadingBullet,
                      let font = line.attributedString.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
                else { return }
                // The bullet takes the last star's glyph cell; its kerning only adds
                // the gap before the title. Centre it from the baseline rather than
                // the line box, whose middle depends on the descender and the line
                // spacing. Halfway between the middles of the cap and x heights sits
                // optically level with mixed-case titles; the cap height alone reads
                // slightly high.
                let bounds = line.typographicBounds
                let start = line.locationForCharacter(at: range.location).x
                let width = OrgTheme.markerCellWidth
                let baseline = bounds.minY + line.glyphOrigin.y
                bullet.draw(
                    in: context,
                    center: CGPoint(
                        x: point.x + bounds.minX + start + width / 2,
                        y: point.y + baseline - (font.capHeight + font.xHeight) / 4
                    ),
                    capHeight: font.capHeight,
                    cellWidth: width
                )
            }
        }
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
                // Centred where a heading's bullet is. A checkbox is wider than
                // the cell and overhangs it on both sides.
                let width = OrgTheme.markerCellWidth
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
                    // Back up by half to reach the preceding glyph's visual edge.
                    start = line.locationForCharacter(at: NSMaxRange(range)).x - kern / 2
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

    private static var displayScale: CGFloat { max(UITraitCollection.current.displayScale, 1) }

    static func highlightRect(
        for range: NSRange, in line: NSTextLineFragment, corners: UIRectCorner
    ) -> CGRect {
        func kern(at location: Int) -> CGFloat {
            guard NSLocationInRange(location, line.characterRange) else { return 0 }
            return (line.attributedString.attribute(
                .kern, at: location, effectiveRange: nil
            ) as? NSNumber)?.doubleValue ?? 0
        }

        // TextKit puts the insertion position halfway through the preceding
        // character's extra kerning. Recover the glyph edges before adding padding.
        let bounds = line.typographicBounds
        let padding = OrgTheme.highlightHorizontalPadding
        // A square edge meets its neighbour exactly. Snap it to a device pixel so
        // the two translucent fills neither overlap nor leave an antialiased seam.
        let scale = displayScale
        func snapped(_ x: CGFloat) -> CGFloat { (x * scale).rounded() / scale }
        let glyphStart = bounds.minX + line.locationForCharacter(at: range.location).x
            + kern(at: range.location - 1) / 2
        let glyphEnd = bounds.minX + line.locationForCharacter(at: NSMaxRange(range)).x
            - kern(at: NSMaxRange(range) - 1) / 2
        // Joined highlights split the separating space between them.
        func separatorMidpoint(at location: Int) -> CGFloat? {
            guard NSLocationInRange(location, line.characterRange),
                  let scalar = Unicode.Scalar(
                    (line.attributedString.string as NSString).character(at: location)
                  ), CharacterSet.whitespaces.contains(scalar) else { return nil }
            return bounds.minX + (line.locationForCharacter(at: location).x
                + line.locationForCharacter(at: location + 1).x) / 2
        }
        let start = corners.contains(.topLeft)
            ? glyphStart - padding
            : snapped(separatorMidpoint(at: range.location - 1) ?? glyphStart)
        let end = corners.contains(.topRight)
            ? glyphEnd + padding
            : snapped(separatorMidpoint(at: NSMaxRange(range) - 1) ?? glyphEnd)
        return CGRect(x: start, y: bounds.minY, width: end - start, height: bounds.height)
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
        if styles.contains(where: { $0.attributes[.orgHighlight] != nil }) {
            widenSpaces(besideHighlightsIn: styled)
        }
        return NSTextParagraph(attributedString: styled)
    }

    /// Widens the spaces beside a highlight's rounded ends, so its edge stays
    /// `highlightMargin` from the neighbouring words. The space's own glyph is
    /// stretched rather than kerned: TextKit puts the caret halfway through a
    /// character's kerning, which would leave it short of where typing lands.
    private static func widenSpaces(besideHighlightsIn styled: NSMutableAttributedString) {
        let string = styled.string as NSString
        let advance = OrgTheme.highlightMargin + OrgTheme.highlightHorizontalPadding
        func widenSpace(at location: Int) {
            guard location >= 0, location < string.length,
                  let scalar = Unicode.Scalar(string.character(at: location)),
                  CharacterSet.whitespaces.contains(scalar) else { return }
            let range = NSRange(location: location, length: 1)
            let font = styled.attribute(.font, at: location, effectiveRange: nil) as? UIFont ?? OrgTheme.bodyFont
            let width = OrgTheme.width(of: string.substring(with: range), in: font)
            guard width > 0, width < advance else { return }
            styled.addAttribute(.font, value: OrgTheme.font(font, stretchedBy: advance / width), range: range)
        }
        var spaces: [Int] = []
        styled.enumerateAttribute(.orgHighlight, in: NSRange(location: 0, length: styled.length)) { value, run, _ in
            guard value != nil else { return }
            let corners = (styled.attribute(
                .orgHighlightCorners, at: run.location, effectiveRange: nil
            ) as? UInt).map(UIRectCorner.init) ?? .allCorners
            // A TODO keyword pads into the heading's own gap after its bullet,
            // which already has room and keeps the title column aligned.
            let followsHeadingBullet = run.location >= 2 && styled.attribute(
                .orgHeadingBullet, at: run.location - 2, effectiveRange: nil
            ) != nil
            if corners.contains(.topLeft), !followsHeadingBullet { spaces.append(run.location - 1) }
            if corners.contains(.topRight) { spaces.append(NSMaxRange(run)) }
        }
        spaces.forEach(widenSpace)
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
            styles.append(contentsOf: timestampStyles(
                OrgTimestamp.timestamps(in: line), paragraphLocation: range.location,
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
        // Timestamps can appear on any kind of line.
        let timestamps = OrgTimestamp.timestamps(in: line)
        return lineStyles(
            inLine: line,
            paragraphLocation: paragraphLocation,
            todoKeywords: todoKeywords,
            features: features,
            selectedRange: selectedRange
        ) + planningStyles(inLine: line, timestamps: timestamps) + timestampStyles(
            timestamps, paragraphLocation: paragraphLocation,
            features: features, selectedRange: selectedRange
        )
    }

    private static func lineStyles(
        inLine line: String,
        paragraphLocation: Int,
        todoKeywords: OrgTodoKeywords,
        features: OrgFeatures,
        selectedRange: NSRange?
    ) -> [Style] {
        let nsLine = line as NSString
        let lineRange = NSRange(location: 0, length: nsLine.length)
        if let match = metadataExpression.firstMatch(in: line, range: lineRange) {
            var styles = delimiterStyles(
                inLine: line,
                prefixRange: match.range(at: 2),
                paragraphLocation: paragraphLocation,
                features: features,
                selectedRange: selectedRange
            )
            // As in Org, a document keyword's value is prose in its own color.
            let value = match.range(at: 4)
            if value.location != NSNotFound,
               documentKeywords.contains(nsLine.substring(with: match.range(at: 3)).lowercased()) {
                styles.append(Style(range: value, attributes: [
                    .font: OrgTheme.bodyFont, .foregroundColor: OrgTheme.documentInfoColor
                ]))
            }
            return styles
        }
        if let match = drawerExpression.firstMatch(in: line, range: lineRange) {
            return drawerStyles(match: match)
        }

        let headingMatch = OrgHeading(line)
        let headingMarkerRange = headingMatch?.markerRange
        var styles = headingStyles(
            match: headingMatch, inLine: line, todoKeywords: todoKeywords, features: features
        )
        let bulletRange = OrgEditing.listBulletRange(inLine: line)
        if let markerRange = OrgEditing.checkboxMarkerRange(inLine: line) {
            var attributes: [NSAttributedString.Key: Any] = [.font: OrgTheme.monospacedBodyFont]
            if features.nativeCheckboxes {
                let state = nsLine.substring(with: markerRange)
                attributes[.orgListMarkerSymbol] = features.checkboxStyle.symbol(for: state)
                attributes[.foregroundColor] = UIColor.clear
                // Spread across the marker's three characters, so none of them
                // collapses and the caret can still pass through it.
                attributes[.kern] = OrgTheme.listMarkerKern(for: state) / CGFloat(markerRange.length)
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
            styles.append(Style(range: bulletRange, attributes: [
                .font: OrgTheme.monospacedBodyFont,
                .foregroundColor: UIColor.clear,
                .kern: OrgTheme.listMarkerKern(for: bullet),
                .orgListMarkerSymbol: bullet == "+" ? "plus" : "minus"
            ]))
        }
        if let bulletRange, bulletRange.location > 0 {
            styles.append(Style(
                range: NSRange(location: 0, length: bulletRange.location),
                attributes: [.font: OrgTheme.monospacedBodyFont, .kern: OrgTheme.listIndentKern]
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
            var linkAttributes: [NSAttributedString.Key: Any] = [
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
            if let color = OrgTheme.linkColor { linkAttributes[.foregroundColor] = color }
            styles.append(Style(range: link.range, attributes: linkAttributes))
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
            styles.append(Style(range: target.range, attributes: OrgTheme.highlightAttributes(
                font: OrgTheme.bodyFont, color: OrgTheme.doneColor
            )))
            styles.append(contentsOf: markers)
            let font = OrgTheme.highlightFont(for: OrgTheme.bodyFont)
            let width = OrgTheme.targetMarker.size().width
            if markers.isEmpty {
                // Reserve an inline cell for the icon between `<<` and the name.
                styles.append(Style(
                    range: NSRange(location: target.nameRange.location - 1, length: 1),
                    attributes: [.font: font, .orgTargetSymbol: "inline", .kern: width]
                ))
            } else {
                // Hidden delimiters collapse into the icon's ordinary glyph cell.
                styles.append(Style(
                    range: NSRange(location: target.nameRange.location - 1, length: 1),
                    attributes: [.kern: 0]
                ))
                // A normal glyph cell avoids unstable caret geometry from putting
                // a large kern on the nearly zero-sized hidden-marker font.
                let glyphWidth = OrgTheme.width(of: "<", in: font)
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

    /// Colors the keywords of a planning line: one made only of keywords, each
    /// followed by a timestamp of its kind. The timestamps are styled like any other.
    private static func planningStyles(inLine line: String, timestamps: [OrgTimestamp]) -> [Style] {
        let nsLine = line as NSString
        var styles: [Style] = []
        var previousEnd = 0
        for timestamp in timestamps {
            // Stop at any intervening prose.
            let expression = previousEnd == 0 ? firstPlanningKeywordExpression : planningKeywordExpression
            guard let match = expression.firstMatch(
                in: line,
                range: NSRange(location: previousEnd, length: timestamp.range.location - previousEnd)
            ) else { break }
            let keyword = match.range(at: 1)
            guard timestamp.isActive == (nsLine.substring(with: keyword) != "CLOSED:") else { break }
            styles.append(Style(range: keyword, attributes: [
                .foregroundColor: OrgTheme.specialKeywordColor
            ]))
            previousEnd = NSMaxRange(timestamp.range)
        }
        return styles
    }

    /// The whole gap before a planning line's timestamp. Each keyword after the
    /// first is separated from the previous timestamp by whitespace.
    private static let firstPlanningKeywordExpression = try! NSRegularExpression(
        pattern: #"^[ \t]*(SCHEDULED:|DEADLINE:|CLOSED:)[ \t]*$"#
    )
    private static let planningKeywordExpression = try! NSRegularExpression(
        pattern: #"^[ \t]+(SCHEDULED:|DEADLINE:|CLOSED:)[ \t]*$"#
    )

    private static func timestampStyles(
        _ timestamps: [OrgTimestamp], paragraphLocation: Int,
        features: OrgFeatures, selectedRange: NSRange?
    ) -> [Style] {
        var styles: [Style] = []
        for timestamp in timestamps {
            // The brackets stay inside the highlights whether shown or hidden. As
            // in Org Modern, the date takes the separator and the time a stronger
            // background, and the two join into one highlight.
            let range = timestamp.range
            let color = timestamp.isActive ? OrgTheme.activeTimestampColor : OrgTheme.inactiveTimestampColor
            let dateAttributes = OrgTheme.highlightAttributes(font: OrgTheme.bodyFont, color: color)
            if let time = timestamp.timeRange {
                styles.append(Style(
                    range: NSRange(location: range.location, length: time.location - range.location),
                    attributes: dateAttributes.merging([
                        .orgHighlightCorners: UIRectCorner([.topLeft, .bottomLeft]).rawValue
                    ]) { $1 }
                ))
                styles.append(Style(range: NSRange(
                    location: time.location, length: NSMaxRange(range) - time.location
                ), attributes: OrgTheme.highlightAttributes(
                    font: OrgTheme.taskKeywordFont, color: color, opacity: OrgTheme.strongHighlightOpacity
                ).merging([
                    .orgHighlightCorners: UIRectCorner([.topRight, .bottomRight]).rawValue
                ]) { $1 }))
            } else {
                styles.append(Style(range: range, attributes: dateAttributes))
            }
            if features.hideEmphasisMarkers && !selection(
                selectedRange, touches: range, paragraphLocation: paragraphLocation
            ) {
                for location in [range.location, NSMaxRange(range) - 1] {
                    styles.append(Style(range: NSRange(location: location, length: 1), attributes: [
                        .font: OrgTheme.hiddenMarkerFont, .foregroundColor: UIColor.clear
                    ]))
                }
            }
        }
        return styles
    }

    private static func headingStyles(
        match: OrgHeading?,
        inLine line: String,
        todoKeywords: OrgTodoKeywords,
        features: OrgFeatures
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
        let color = isDone ? OrgTheme.doneHeadingColor : OrgTheme.headingColor(for: level)
        var styles = [
            Style(
                range: match.range,
                attributes: [.font: OrgTheme.headingFont(), .foregroundColor: color]
            )
        ]
        // A lone `*` is still being typed: it becomes a bullet with its first space.
        if features.headingBullets, match.prefixRange.length > match.markerRange.length {
            // Leading stars collapse, leaving every bullet at the margin. The last
            // star takes a fixed-width cell that fits the bullet drawn in it; the
            // face shares the heading's vertical metrics. Kerning widens the gap
            // before the title. On the star rather than the space, it keeps the
            // caret before the title on its first letter, and the caret after the
            // star, halfway into the kerning, still clears the bullet.
            let font = OrgTheme.headingFont(monospaced: true)
            let lastStar = NSMaxRange(match.markerRange) - 1
            styles.append(Style(
                range: NSRange(location: match.markerRange.location, length: lastStar - match.markerRange.location),
                attributes: [.font: OrgTheme.hiddenMarkerFont, .foregroundColor: UIColor.clear]
            ))
            styles.append(Style(range: NSRange(location: lastStar, length: 1), attributes: [
                .font: font,
                .kern: OrgTheme.headingMarkerKern,
                .foregroundColor: UIColor.clear,
                .orgHeadingBullet: OrgHeadingBullet(level: level, color: color)
            ]))
        }

        guard keywordRange.location != NSNotFound else { return styles }

        let keywordColor = isDone ? OrgTheme.doneColor : OrgTheme.todoColor
        styles.append(Style(
            range: keywordRange,
            attributes: OrgTheme.highlightAttributes(font: OrgTheme.taskKeywordFont, color: keywordColor)
        ))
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
                attributes = OrgTheme.highlightAttributes(
                    font: isHeading ? OrgTheme.headingFont(monospaced: true) : OrgTheme.monospacedBodyFont,
                    color: OrgTheme.verbatimColor
                )
            case .code:
                attributes = [
                    .font: isHeading ? OrgTheme.headingSourceFont : OrgTheme.sourceFont,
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
            .font: OrgTheme.sourceFont,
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

    /// Drawer delimiters, and valueless properties, which Org draws alike, are
    /// technical; a property's name is too, but its value is prose.
    private static func drawerStyles(match: NSTextCheckingResult) -> [Style] {
        let value = match.range(at: 2)
        let hasValue = value.location != NSNotFound
        var styles = [Style(range: match.range(at: 1), attributes: [
            .font: OrgTheme.sourceFont,
            .foregroundColor: hasValue ? OrgTheme.specialKeywordColor : OrgTheme.drawerColor
        ])]
        if hasValue {
            styles.append(Style(range: value, attributes: [.foregroundColor: OrgTheme.propertyValueColor]))
        }
        return styles
    }

    private static func sourceStyles(inLine line: String) -> [Style] {
        return [Style(
            range: NSRange(location: 0, length: (line as NSString).length),
            attributes: [
                .font: OrgTheme.sourceFont,
                .foregroundColor: OrgTheme.sourceBlockTextColor,
                .orgSourceBlockBackground: OrgTheme.sourceBlockBackgroundColor,
                .paragraphStyle: OrgTheme.bodyParagraphStyle
            ]
        )]
    }

    /// A colon distinguishes real Org keywords from ordinary text that happens to
    /// begin with `#+`. Keyword names use Org's portable ASCII spelling.
    private static let metadataExpression = try! NSRegularExpression(
        pattern: #"^([\t ]*)(#\+)([A-Z0-9_]+):[\t ]*(\S(?:.*\S)?)?"#,
        options: [.caseInsensitive]
    )

    /// The keywords whose values Org draws as document information.
    private static let documentKeywords: Set<String> = ["title", "subtitle", "author", "email", "date"]

    /// Drawer delimiters such as `:PROPERTIES:` and `:END:`, and the property
    /// lines between them. As in Org's own fontification, a line is recognised
    /// on its own, without finding the drawer around it.
    private static let drawerExpression = try! NSRegularExpression(
        pattern: #"^[\t ]*(:[^\s:]+:)(?:[\t ]+(\S(?:.*\S)?))?[\t ]*$"#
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
