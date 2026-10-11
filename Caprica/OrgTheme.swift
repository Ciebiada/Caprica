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

    /// Shared fixed-width face for inline code and list markers.
    static var sourceFont: UIFont { font(monospaced: true) }

    /// Source blocks stay one point smaller than body text, including Dynamic Type.
    static var sourceBlockFont: UIFont { font(monospaced: true, sizeAdjustment: -1) }

    static var boldFont: UIFont { font(with: .traitBold) }
    static var italicFont: UIFont { font(with: .traitItalic) }
    static var boldItalicFont: UIFont {
        font(with: [.traitBold, .traitItalic])
    }
    private static var fonts: [String: UIFont] = [:]

    private static func font(
        with traits: UIFontDescriptor.SymbolicTraits = [],
        monospaced: Bool = false,
        sizeAdjustment: CGFloat = 0
    ) -> UIFont {
        let category = UITraitCollection.current.preferredContentSizeCategory.rawValue
        let configuredSize = AppConfiguration.shared.current.fontSize
        let key = "\(category)-\(traits.rawValue)-\(monospaced)-\(String(describing: configuredSize))-\(sizeAdjustment)"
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
            let font = UIFont.monospacedSystemFont(ofSize: max(1, base.pointSize + sizeAdjustment), weight: weight)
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
    /// A nearly zero-sized font gives Org Modern's hidden marker treatment while the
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

    /// The shared drawing and layout width of bullets and native checkboxes.
    static var listMarkerWidth: CGFloat {
        ("[ ]" as NSString).size(withAttributes: [.font: sourceFont]).width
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
    static var todoHighlightColor: UIColor { current.todoHighlightColor }
    static var doneHighlightColor: UIColor { current.doneHighlightColor }
    static var inlineCodeColor: UIColor { current.inlineCodeColor }
    static var verbatimBackgroundColor: UIColor { current.verbatimBackgroundColor }
    static var planningKeywordColor: UIColor { current.planningKeywordColor }
    // Org Modern's date/time faces.
    static var activeDateColor: UIColor { dynamicColor(light: 0x000000, dark: 0xFFFFFF) }
    static var activeDateHighlightColor: UIColor { dynamicColor(light: 0xE5E5E5, dark: 0x333333) }
    static var activeTimeColor: UIColor { dynamicColor(light: 0xFFFFFF, dark: 0x000000) }
    static var activeTimeHighlightColor: UIColor { dynamicColor(light: 0x595959, dark: 0xBFBFBF) }
    static var inactiveDateColor: UIColor { dynamicColor(light: 0x4D4D4D, dark: 0xB3B3B3) }
    static var inactiveDateHighlightColor: UIColor { dynamicColor(light: 0xE5E5E5, dark: 0x333333) }
    static var inactiveTimeColor: UIColor { dynamicColor(light: 0xF2F2F2, dark: 0x0D0D0D) }
    static var inactiveTimeHighlightColor: UIColor { dynamicColor(light: 0x7F7F7F, dark: 0x7F7F7F) }
    static var searchHighlightColor: UIColor { UIColor.systemYellow.withAlphaComponent(0.4) }
    /// Force text presentation rather than emoji, including the label separator.
    static var targetMarker: NSAttributedString {
        NSAttributedString(string: "↪\u{FE0E} ", attributes: [
            .font: bodyFont, .foregroundColor: doneColor
        ])
    }

    nonisolated static let taskHighlightHorizontalPadding: CGFloat = 5
    static var taskKeywordFont: UIFont {
        .systemFont(ofSize: bodyFont.pointSize, weight: .semibold)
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
        let todoHighlightColor: UIColor
        let doneHighlightColor: UIColor
        let inlineCodeColor: UIColor
        let verbatimBackgroundColor: UIColor
        let planningKeywordColor: UIColor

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
            todoColor: dynamicColor(light: 0xFBF1C7, dark: 0x282828),
            doneColor: dynamicColor(light: 0x000000, dark: 0xFFFFFF),
            todoHighlightColor: dynamicColor(light: 0x79740E, dark: 0xB8BB26),
            doneHighlightColor: dynamicColor(light: 0xE5E5E5, dark: 0x333333),
            inlineCodeColor: dynamicColor(light: 0x427B58, dark: 0x8EC07C),
            verbatimBackgroundColor: .clear,
            planningKeywordColor: dynamicColor(light: 0x8839EF, dark: 0xCBA6F7)
        )

        /// Gruvbox with Caprica's heading colors.
        static let caprica = Palette(
            backgroundColor: .systemBackground,
            textColor: UIColor.label.withAlphaComponent(0.8),
            headingColors: [
                dynamicColor(light: 0xE95389, dark: 0xFF8BC2),
                dynamicColor(light: 0x8A951C, dark: 0xC6D156),
                dynamicColor(light: 0x019FCC, dark: 0x36D8FF)
            ],
            blockDelimiterColor: .secondaryLabel,
            sourceBlockBackgroundColor: .secondarySystemBackground,
            sourceBlockTextColor: UIColor.label.withAlphaComponent(0.8),
            doneHeadingColor: .secondaryLabel,
            todoColor: .systemBackground,
            doneColor: .label,
            todoHighlightColor: dynamicColor(light: 0x8A951C, dark: 0xC6D156),
            doneHighlightColor: .systemGray5,
            inlineCodeColor: dynamicColor(light: 0x019FCC, dark: 0x36D8FF),
            verbatimBackgroundColor: .clear,
            planningKeywordColor: .secondaryLabel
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
            todoColor: dynamicColor(light: 0xEFF1F5, dark: 0x000000),
            doneColor: dynamicColor(light: 0x4C4F69, dark: 0xCDD6F4),
            todoHighlightColor: dynamicColor(light: 0xFE640B, dark: 0xFAB387),
            doneHighlightColor: dynamicColor(light: 0xCCD0DA, dark: 0x313244),
            inlineCodeColor: dynamicColor(light: 0x40A02B, dark: 0xA6E3A1),
            verbatimBackgroundColor: dynamicColor(light: 0xE6E9EF, dark: 0x010101),
            planningKeywordColor: dynamicColor(light: 0x8839EF, dark: 0xCBA6F7)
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
