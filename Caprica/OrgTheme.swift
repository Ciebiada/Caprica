//
//  OrgTheme.swift
//  Caprica
//

import UIKit

/// Shared Org typography and colors.
@MainActor
enum OrgTheme {
    private static var current: Palette {
        switch AppConfiguration.shared.current.theme {
        case .oledpuccin: .oledpuccin
        case .gruvbox: .gruvbox
        case .caprica: .caprica
        }
    }

    static func headingFont(
        with traits: UIFontDescriptor.SymbolicTraits = [],
        monospaced: Bool = false
    ) -> UIFont {
        return font(
            with: traits.union(.traitBold),
            monospaced: monospaced
        )
    }

    static var bodyFont: UIFont { font() }

    /// Monospaced text, such as code, source blocks, `#+` keywords, block
    /// delimiters and drawers, is set smaller than prose: SF Mono reads larger
    /// than SF Pro at the same size. Scaling keeps the ratio under Dynamic Type.
    static var sourceFont: UIFont { font(monospaced: true, scale: sourceTextScale) }

    /// Inline code in a headline, set like `sourceFont` in the headline's weight.
    static var headingSourceFont: UIFont {
        font(with: .traitBold, monospaced: true, scale: sourceTextScale)
    }

    /// A body-size fixed-width face. List markers keep their cells in it, and
    /// highlights, which reduce their own text, start from it.
    static var monospacedBodyFont: UIFont { font(monospaced: true) }

    /// Matches the size verbatim text reaches through its highlight.
    private static let sourceTextScale = highlightTextScale

    static var boldFont: UIFont { font(with: .traitBold) }
    static var italicFont: UIFont { font(with: .traitItalic) }
    static var boldItalicFont: UIFont {
        font(with: [.traitBold, .traitItalic])
    }
    private static var fonts: [String: UIFont] = [:]

    private static func font(
        with traits: UIFontDescriptor.SymbolicTraits = [],
        monospaced: Bool = false,
        scale: CGFloat = 1
    ) -> UIFont {
        let category = UITraitCollection.current.preferredContentSizeCategory.rawValue
        let configuredSize = AppConfiguration.shared.current.fontSize
        let key = "\(category)-\(traits.rawValue)-\(monospaced)-\(String(describing: configuredSize))-\(scale)"
        if let font = fonts[key] { return font }

        let base: UIFont
        if let configuredSize {
            let unscaled = UIFont.systemFont(ofSize: configuredSize)
            base = UIFontMetrics(forTextStyle: .body).scaledFont(for: unscaled)
        } else {
            base = UIFont.preferredFont(forTextStyle: .body)
        }
        if monospaced {
            let weight: UIFont.Weight = traits.contains(.traitBold) ? .bold : .regular
            let font = UIFont.monospacedSystemFont(ofSize: base.pointSize * scale, weight: weight)
            fonts[key] = font
            return font
        }
        let descriptor = base.fontDescriptor.withSymbolicTraits(
            base.fontDescriptor.symbolicTraits.union(traits)
        ) ?? base.fontDescriptor
        let font = UIFont(descriptor: descriptor, size: base.pointSize)
        fonts[key] = font
        return font
    }

    /// UIKit has no invisible-glyph attribute that also removes a glyph's advance.
    /// A nearly zero-sized font hides a marker, as Org's hidden emphasis markers do, while the
    /// original characters remain in the text storage for editing, copying and save.
    static let hiddenMarkerFont = UIFont.systemFont(ofSize: 0.01)

    /// Folded paragraphs remain in TextKit so editing, copying, and saving continue
    /// to address the original Org text. Near-zero metrics make them disappear from
    /// layout without introducing a second, lossy document representation.
    static let foldedContentParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 0.01
        style.maximumLineHeight = 0.01
        style.lineSpacing = 0
        style.paragraphSpacing = 0
        style.paragraphSpacingBefore = 0
        return style
    }()

    /// List bullets and native checkboxes share one column: each is centred in a
    /// cell one bold monospaced character wide, and every item's text starts
    /// `markerTextOffset` after the cell's leading edge.
    static var markerCellWidth: CGFloat { width(of: "*", in: headingFont(monospaced: true)) }

    /// How far a checkbox's or heading's tap target reaches past its characters.
    static let markerHitOutset: CGFloat = 6

    /// How far a checkbox's tap target reaches left of the marker column: over the
    /// half of the box that overhangs the margin, plus the outset.
    static var markerHitLeading: CGFloat { markerCellWidth / 2 + markerHitOutset }

    /// The extra room between the marker cell's following space and the item's text.
    private static var markerGap: CGFloat { headingFont().pointSize * 0.4 }

    static var markerTextOffset: CGFloat {
        markerCellWidth + markerGap + width(of: " ", in: headingFont())
    }

    /// Kerning that makes a list marker and its following space span the marker
    /// column, so the item's text starts `markerTextOffset` after the column's edge.
    static func listMarkerKern(for marker: String) -> CGFloat {
        markerTextOffset - width(of: " ", in: bodyFont) - width(of: marker, in: monospacedBodyFont)
    }

    /// Kerning for each indentation space. Two of them, the width of `- `, span the
    /// marker column, so a nested item's marker starts where its parent's text does.
    static var listIndentKern: CGFloat { markerTextOffset / 2 - width(of: " ", in: monospacedBodyFont) }

    /// One outline level in `indentMode`: a headline's star and the space after it,
    /// so a section starts under its title.
    static var outlineIndent: CGFloat { width(of: "* ", in: headingFont()) }

    private struct IndentKey: Hashable {
        let firstLine: CGFloat
        let wrapped: CGFloat
    }
    private static var indentedParagraphStyles: [IndentKey: NSParagraphStyle] = [:]

    /// `bodyParagraphStyle` with its first and wrapped lines indented.
    static func indentedParagraphStyle(firstLine: CGFloat, wrapped: CGFloat) -> NSParagraphStyle {
        let key = IndentKey(firstLine: firstLine, wrapped: wrapped)
        if let style = indentedParagraphStyles[key] { return style }
        let style = bodyParagraphStyle.mutableCopy() as! NSMutableParagraphStyle
        style.firstLineHeadIndent = firstLine
        style.headIndent = wrapped
        indentedParagraphStyles[key] = style
        return style
    }

    private struct TextWidthKey: Hashable {
        let text: String
        let font: UIFont
    }
    private static var textWidths: [TextWidthKey: CGFloat] = [:]

    /// The advance of `text` set in `font`. Styling and drawing ask for the same
    /// few markers and spaces repeatedly, so measurements are cached.
    static func width(of text: String, in font: UIFont) -> CGFloat {
        let key = TextWidthKey(text: text, font: font)
        if let width = textWidths[key] { return width }
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        textWidths[key] = width
        return width
    }

    static var textColor: UIColor { current.textColor }

    /// Give prose a little more air without adding space between Org paragraphs.
    static let bodyParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        return style
    }()

    static var bodyAttributes: [NSAttributedString.Key: Any] {
        [
            .font: bodyFont,
            .foregroundColor: textColor,
            .paragraphStyle: bodyParagraphStyle
        ]
    }

    static var backgroundColor: UIColor { current.backgroundColor }

    static func headingColor(for level: Int) -> UIColor {
        let colors = current.headingColors
        return colors[(max(level, 1) - 1) % colors.count]
    }
    static var blockDelimiterColor: UIColor { current.blockDelimiterColor }
    static var sourceBlockBackgroundColor: UIColor { current.sourceBlockBackgroundColor }
    static var sourceBlockTextColor: UIColor { current.sourceBlockTextColor }
    static var doneHeadingColor: UIColor { current.doneHeadingColor }
    static var todoColor: UIColor { current.todoColor }
    static var doneColor: UIColor { current.doneColor }
    static var inlineCodeColor: UIColor { current.inlineCodeColor }
    static var verbatimColor: UIColor { current.verbatimColor }
    /// Links keep the surrounding text color when a palette leaves this unset.
    static var linkColor: UIColor? { current.linkColor }
    /// Planning keywords such as `DEADLINE:`, and property names.
    static var specialKeywordColor: UIColor { current.specialKeywordColor }
    static var propertyValueColor: UIColor { current.propertyValueColor }
    /// Drawer delimiters such as `:PROPERTIES:` and `:END:`.
    static var drawerColor: UIColor { current.drawerColor }
    /// The values of `#+title:` and the other document keywords.
    static var documentInfoColor: UIColor { current.documentInfoColor }
    static var activeTimestampColor: UIColor { .label }
    static var inactiveTimestampColor: UIColor { .secondaryLabel }
    static var searchHighlightColor: UIColor {
        highlightBackground(for: .systemYellow, opacity: strongHighlightOpacity)
    }
    /// Highlights extend this far past their text, as in Notes, reaching into the
    /// neighbouring spaces.
    nonisolated static let highlightHorizontalPadding: CGFloat = 3.5
    /// The space between a highlight's edge and the neighbouring words. The
    /// spaces beside a highlight are widened to keep it.
    nonisolated static let highlightMargin: CGFloat = 4
    nonisolated static let highlightCornerRadius: CGFloat = 5
    nonisolated static let strongHighlightOpacity: CGFloat = 0.4

    /// Text inside a highlight is set smaller than the text around it. Scaling the
    /// configured size keeps the ratio under Dynamic Type.
    nonisolated static let highlightTextScale: CGFloat = 0.85

    private static var highlightFonts: [UIFont: UIFont] = [:]

    /// Text set in `font`, reduced and tinted with `color` over a wash of it. The
    /// text is raised so its capitals stay centred in the highlight, which still
    /// spans the full-size line.
    static func highlightAttributes(font: UIFont, color: UIColor) -> [NSAttributedString.Key: Any] {
        let small: UIFont
        if let cached = highlightFonts[font] {
            small = cached
        } else {
            small = font.withSize(font.pointSize * highlightTextScale)
            highlightFonts[font] = small
        }
        return [
            .font: small,
            .baselineOffset: (font.capHeight - small.capHeight) / 2,
            .foregroundColor: color,
            .orgHighlight: highlightBackground(for: color)
        ]
    }

    private static var stretchedFonts: [String: UIFont] = [:]

    /// `font` widened by `factor`, with its height and line metrics unchanged.
    static func font(_ font: UIFont, stretchedBy factor: CGFloat) -> UIFont {
        let key = "\(font.fontName)-\(font.pointSize)-\(factor)"
        if let stretched = stretchedFonts[key] { return stretched }
        let descriptor = font.fontDescriptor.addingAttributes([
            .matrix: NSValue(cgAffineTransform: CGAffineTransform(scaleX: factor, y: 1))
        ])
        let stretched = UIFont(descriptor: descriptor, size: font.pointSize)
        stretchedFonts[key] = stretched
        return stretched
    }

    /// Highlights are drawn as a faint wash of their text color, like Notes.
    static func highlightBackground(for tint: UIColor, opacity: CGFloat = 0.2) -> UIColor {
        UIColor { traits in
            let resolved = tint.resolvedColor(with: traits)
            return resolved.withAlphaComponent(resolved.cgColor.alpha * opacity)
        }
    }

    private struct Palette {
        let backgroundColor: UIColor
        let textColor: UIColor
        let headingColors: [UIColor]
        let blockDelimiterColor: UIColor
        let sourceBlockBackgroundColor: UIColor
        let sourceBlockTextColor: UIColor
        let doneHeadingColor: UIColor
        let todoColor: UIColor
        let doneColor: UIColor
        let inlineCodeColor: UIColor
        let verbatimColor: UIColor
        let linkColor: UIColor?
        let specialKeywordColor: UIColor
        let propertyValueColor: UIColor
        let drawerColor: UIColor
        let documentInfoColor: UIColor

        static let gruvbox = Palette(
            backgroundColor: .systemBackground,
            textColor: UIColor.label.withAlphaComponent(0.8),
            headingColors: [
                dynamicColor(light: 0x8F3F71, dark: 0xD3869B),
                dynamicColor(light: 0x427B58, dark: 0x8EC07C),
                dynamicColor(light: 0x79740E, dark: 0xB8BB26)
            ],
            blockDelimiterColor: .secondaryLabel,
            sourceBlockBackgroundColor: dynamicColor(light: 0xEBDBB2, dark: 0x3C3836),
            sourceBlockTextColor: UIColor.label.withAlphaComponent(0.8),
            doneHeadingColor: dynamicColor(light: 0x665C54, dark: 0x7C6F64),
            todoColor: dynamicColor(light: 0x79740E, dark: 0xB8BB26),
            doneColor: dynamicColor(light: 0x7C6F64, dark: 0xA89984),
            inlineCodeColor: dynamicColor(light: 0x427B58, dark: 0x8EC07C),
            verbatimColor: dynamicColor(light: 0x427B58, dark: 0x8EC07C),
            linkColor: nil,
            specialKeywordColor: dynamicColor(light: 0x504945, dark: 0xDFD2B8),
            propertyValueColor: dynamicColor(light: 0x504945, dark: 0xDFD2B8),
            drawerColor: dynamicColor(light: 0x427B58, dark: 0xBBD9B0),
            documentInfoColor: dynamicColor(light: 0x9D0006, dark: 0xFB4934)
        )

        /// Caprica's colors arranged like Doom Emacs' doom-one: blue, magenta and
        /// violet headings, green TODO and verbatim, orange code and blue links.
        static let caprica = Palette(
            backgroundColor: .systemBackground,
            textColor: UIColor.label.withAlphaComponent(0.8),
            headingColors: [
                dynamicColor(light: 0x019FCC, dark: 0x36D8FF), // blue
                dynamicColor(light: 0xE95389, dark: 0xFF8BC2), // magenta
                dynamicColor(light: 0xA970EB, dark: 0xC999FF)  // violet
            ],
            blockDelimiterColor: .secondaryLabel,
            sourceBlockBackgroundColor: .secondarySystemBackground,
            sourceBlockTextColor: UIColor.label.withAlphaComponent(0.8),
            doneHeadingColor: .secondaryLabel,
            todoColor: dynamicColor(light: 0x8A951C, dark: 0xC6D156),
            doneColor: .secondaryLabel,
            inlineCodeColor: dynamicColor(light: 0xDA741B, dark: 0xFFAD5C), // orange
            verbatimColor: dynamicColor(light: 0x8A951C, dark: 0xC6D156),
            linkColor: dynamicColor(light: 0x019FCC, dark: 0x36D8FF),
            specialKeywordColor: .secondaryLabel,
            propertyValueColor: .secondaryLabel,
            drawerColor: .tertiaryLabel,
            documentInfoColor: dynamicColor(light: 0xE95389, dark: 0xFF8BC2) // magenta
        )

        /// Catppuccin Latte in light appearance and Mocha in dark appearance,
        /// with the system background to match the file list. Org face choices
        /// mirror catppuccin-theme for Emacs.
        static let oledpuccin = Palette(
            backgroundColor: .systemBackground,
            textColor: dynamicColor(light: 0x4C4F69, dark: 0xCDD6F4),
            headingColors: [
                dynamicColor(light: 0xD20F39, dark: 0xF38BA8), // red
                dynamicColor(light: 0xFE640B, dark: 0xFAB387), // peach
                dynamicColor(light: 0xDF8E1D, dark: 0xF9E2AF), // yellow
                dynamicColor(light: 0x40A02B, dark: 0xA6E3A1), // green
                dynamicColor(light: 0x209FB5, dark: 0x74C7EC), // sapphire
                dynamicColor(light: 0x7287FD, dark: 0xB4BEFE), // lavender
                dynamicColor(light: 0x8839EF, dark: 0xCBA6F7), // mauve
                dynamicColor(light: 0xE64553, dark: 0xEBA0AC)  // maroon
            ],
            blockDelimiterColor: dynamicColor(light: 0x9CA0B0, dark: 0x6C7086),
            sourceBlockBackgroundColor: dynamicColor(light: 0xE6E9EF, dark: 0x181825),
            sourceBlockTextColor: dynamicColor(light: 0x40A02B, dark: 0xA6E3A1),
            doneHeadingColor: dynamicColor(light: 0x9CA0B0, dark: 0x6C7086),
            todoColor: dynamicColor(light: 0xFE640B, dark: 0xFAB387),
            doneColor: dynamicColor(light: 0x7C7F93, dark: 0x9399B2),
            inlineCodeColor: dynamicColor(light: 0x40A02B, dark: 0xA6E3A1),
            verbatimColor: dynamicColor(light: 0x40A02B, dark: 0xA6E3A1),
            linkColor: nil,
            specialKeywordColor: dynamicColor(light: 0x8839EF, dark: 0xCBA6F7), // mauve
            propertyValueColor: dynamicColor(light: 0x4C4F69, dark: 0xCDD6F4),
            drawerColor: dynamicColor(light: 0x04A5E5, dark: 0x89DCEB), // sky
            documentInfoColor: dynamicColor(light: 0x1E66F5, dark: 0x89B4FA) // blue
        )
    }

    private static func dynamicColor(light: UInt32, dark: UInt32) -> UIColor {
        UIColor { traits in
            color(from: traits.userInterfaceStyle == .dark ? dark : light)
        }
    }

    private static func color(from rgb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }

}
