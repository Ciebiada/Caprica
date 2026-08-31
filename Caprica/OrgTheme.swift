//
//  OrgTheme.swift
//  Caprica
//

import UIKit

/// The colours Org constructs are drawn in, taken from Doom Emacs' gruvbox themes:
/// `doom-gruvbox` for dark, `doom-gruvbox-light` for light.
///
/// The two themes do not agree on a scheme, and both are reproduced as they stand.
/// Dark follows `doom-gruvbox`'s `outline-1`...`outline-8`, which cycles three hues
/// and then pales them; light follows `doom-gruvbox-light`'s own `org-level-1`...
/// `org-level-8`, which runs through the whole palette. So a level does not keep its
/// hue across appearances — level 2 is aqua in the dark and yellow in the light.
@MainActor
enum OrgTheme {
    /// Headings are body-sized, as they are in Org. Depth is carried by colour alone;
    /// only the weight separates a headline from the text under it.
    ///
    /// Cached, because this is read once per styled line and rebuilding the descriptor
    /// is the dearest thing on that path. The content size category it was built for
    /// is the key, so Dynamic Type changes produce a new font rather than a stale one.
    static var headingFont: UIFont {
        let category = UITraitCollection.current.preferredContentSizeCategory
        if let cachedHeadingFont, cachedHeadingFont.category == category {
            return cachedHeadingFont.font
        }

        let body = UIFont.preferredFont(forTextStyle: .body)
        let font = UIFont(
            descriptor: body.fontDescriptor.withSymbolicTraits(.traitBold) ?? body.fontDescriptor,
            size: body.pointSize
        )
        cachedHeadingFont = (category, font)
        return font
    }

    private static var cachedHeadingFont: (category: UIContentSizeCategory, font: UIFont)?

    /// Source blocks use the body text's Dynamic Type size, but keep the fixed-width
    /// face Org uses to distinguish code from prose.
    static var sourceFont: UIFont {
        let category = UITraitCollection.current.preferredContentSizeCategory
        if let cachedSourceFont, cachedSourceFont.category == category {
            return cachedSourceFont.font
        }

        let body = UIFont.preferredFont(forTextStyle: .body)
        let font = UIFont.monospacedSystemFont(ofSize: body.pointSize, weight: .regular)
        cachedSourceFont = (category, font)
        return font
    }

    private static var cachedSourceFont: (category: UIContentSizeCategory, font: UIFont)?

    static var boldFont: UIFont {
        cachedEmphasisFont(trait: .traitBold, cache: &cachedBoldFont)
    }

    private static var cachedBoldFont: (category: UIContentSizeCategory, font: UIFont)?

    static var italicFont: UIFont {
        cachedEmphasisFont(trait: .traitItalic, cache: &cachedItalicFont)
    }

    private static var cachedItalicFont: (category: UIContentSizeCategory, font: UIFont)?

    static var boldItalicFont: UIFont {
        cachedEmphasisFont(
            trait: [.traitBold, .traitItalic],
            cache: &cachedBoldItalicFont
        )
    }

    private static var cachedBoldItalicFont: (
        category: UIContentSizeCategory,
        font: UIFont
    )?

    static var headingItalicFont: UIFont {
        let category = UITraitCollection.current.preferredContentSizeCategory
        if let cachedHeadingItalicFont, cachedHeadingItalicFont.category == category {
            return cachedHeadingItalicFont.font
        }

        let descriptor = headingFont.fontDescriptor.withSymbolicTraits(
            headingFont.fontDescriptor.symbolicTraits.union(.traitItalic)
        ) ?? headingFont.fontDescriptor
        let font = UIFont(descriptor: descriptor, size: headingFont.pointSize)
        cachedHeadingItalicFont = (category, font)
        return font
    }

    private static var cachedHeadingItalicFont: (
        category: UIContentSizeCategory,
        font: UIFont
    )?

    private static func cachedEmphasisFont(
        trait: UIFontDescriptor.SymbolicTraits,
        cache: inout (category: UIContentSizeCategory, font: UIFont)?
    ) -> UIFont {
        let category = UITraitCollection.current.preferredContentSizeCategory
        if let cache, cache.category == category {
            return cache.font
        }

        let body = UIFont.preferredFont(forTextStyle: .body)
        let descriptor = body.fontDescriptor.withSymbolicTraits(
            body.fontDescriptor.symbolicTraits.union(trait)
        ) ?? body.fontDescriptor
        let font = UIFont(descriptor: descriptor, size: body.pointSize)
        cache = (category, font)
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

    static let blockDelimiterColor = UIColor.secondaryLabel

    /// Heading colours by depth. Org cycles its eight heading faces for deeper
    /// levels, and so does `color(forHeadingLevel:)`.
    private static let headingColors: [UIColor] = [
        // dark: doom-gruvbox outline-1...8       light: doom-gruvbox-light org-level-1...8
        accent(dark: 0xd3869b, light: 0x076678), // violet              | blue
        accent(dark: 0x8ec07c, light: 0xb57614), // cyan                | yellow
        accent(dark: 0xb8bb26, light: 0x8f3f71), // green               | violet
        accent(dark: 0xdc9eaf, light: 0x9d0006), // violet   +20% white | red
        accent(dark: 0x8eb68f, light: 0x79740e), // dark-cyan +25%      | green
        accent(dark: 0xe5b6c3, light: 0x427b58), // violet   +40%       | cyan
        accent(dark: 0xb4ceb4, light: 0x458588), // dark-cyan +50%      | faded-blue
        accent(dark: 0xedcfd7, light: 0xaf3a03)  // violet   +60%       | orange
    ]

    /// `org-todo`: green in `doom-gruvbox`, red in `doom-gruvbox-light`.
    static let todoColor = accent(dark: 0xb8bb26, light: 0x9d0006)

    /// `org-done`. `doom-gruvbox` leaves it to inherit `org-headline-done`, which is
    /// the muted `base5`; `doom-gruvbox-light` overrides it to cyan.
    static let doneColor = accent(dark: 0x7c6f64, light: 0x427b58)

    static func color(forHeadingLevel level: Int) -> UIColor {
        headingColors[(max(1, level) - 1) % headingColors.count]
    }

    private static func accent(dark: UInt32, light: UInt32) -> UIColor {
        let darkColor = UIColor(rgb: dark)
        let lightColor = UIColor(rgb: light)
        return UIColor { $0.userInterfaceStyle == .dark ? darkColor : lightColor }
    }
}

private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: 1
        )
    }
}
