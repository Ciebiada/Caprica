//
//  OrgTheme.swift
//  Caprica
//

import UIKit

/// Shared Org typography and stock iOS semantic colors.
@MainActor
enum OrgTheme {
    static func headingFont(
        with traits: UIFontDescriptor.SymbolicTraits = [],
        monospaced: Bool = false
    ) -> UIFont {
        return font(
            for: .body,
            with: traits.union(.traitBold),
            monospaced: monospaced
        )
    }

    static var bodyFont: UIFont { font(for: .body) }

    /// Source blocks use the body text's Dynamic Type size, but keep the fixed-width
    /// face Org uses to distinguish code from prose.
    static var sourceFont: UIFont { font(for: .body, monospaced: true) }

    static var boldFont: UIFont { font(for: .body, with: .traitBold) }
    static var italicFont: UIFont { font(for: .body, with: .traitItalic) }
    static var boldItalicFont: UIFont {
        font(for: .body, with: [.traitBold, .traitItalic])
    }
    private static var fonts: [String: UIFont] = [:]

    private static func font(
        for textStyle: UIFont.TextStyle,
        with traits: UIFontDescriptor.SymbolicTraits = [],
        monospaced: Bool = false
    ) -> UIFont {
        let category = UITraitCollection.current.preferredContentSizeCategory.rawValue
        let key = "\(category)-\(textStyle.rawValue)-\(traits.rawValue)-\(monospaced)"
        if let font = fonts[key] { return font }

        let base = UIFont.preferredFont(forTextStyle: textStyle)
        if monospaced {
            let weight: UIFont.Weight = traits.contains(.traitBold) ? .bold : .regular
            let font = UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: weight)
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

    /// The source body starts two fixed-width spaces in from its delimiters. This is
    /// presentation-only; no spaces are inserted into the Org document.
    static var sourceIndent: CGFloat {
        ("  " as NSString).size(withAttributes: [.font: sourceFont]).width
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

    /// Notes-style body copy is slightly softer than the fully opaque system label,
    /// while still following the system's light and dark appearances.
    static let textColor = UIColor.label.withAlphaComponent(0.8)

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

    static let backgroundColor = UIColor.systemBackground
    private static let headingColors: [UIColor] = [
        gruvboxColor(light: 0x8F3F71, dark: 0xD3869B),
        gruvboxColor(light: 0x427B58, dark: 0x8EC07C),
        gruvboxColor(light: 0x79740E, dark: 0xB8BB26)
    ]

    static func headingColor(for level: Int) -> UIColor {
        headingColors[(max(level, 1) - 1) % headingColors.count]
    }
    static let blockDelimiterColor = UIColor.secondaryLabel
    static let doneHeadingColor = gruvboxColor(light: 0x665C54, dark: 0x7C6F64)
    static let todoColor = gruvboxColor(light: 0xFBF1C7, dark: 0x282828)
    static let doneColor = gruvboxColor(light: 0x000000, dark: 0xFFFFFF)
    static let todoHighlightColor = gruvboxColor(light: 0x79740E, dark: 0xB8BB26)
    static let doneHighlightColor = gruvboxColor(light: 0xE5E5E5, dark: 0x333333)
    static let taskHighlightHorizontalPadding: CGFloat = 5
    static var taskKeywordFont: UIFont {
        .systemFont(ofSize: bodyFont.pointSize, weight: .semibold)
    }

    private static func gruvboxColor(light: UInt32, dark: UInt32) -> UIColor {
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
