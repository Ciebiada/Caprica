//
//  OrgTheme.swift
//  Caprica
//

import UIKit

/// Shared Org typography and stock iOS semantic colors.
@MainActor
enum OrgTheme {
    /// Body-sized heading font for controls representing an outline.
    static var headingFont: UIFont { font() }

    /// Source blocks use the body text's Dynamic Type size, but keep the fixed-width
    /// face Org uses to distinguish code from prose.
    static var sourceFont: UIFont { font(monospaced: true) }

    static var boldFont: UIFont { font(with: .traitBold) }
    static var italicFont: UIFont { font(with: .traitItalic) }
    static var boldItalicFont: UIFont { font(with: [.traitBold, .traitItalic]) }
    private static var fonts: [String: UIFont] = [:]

    private static func font(
        with traits: UIFontDescriptor.SymbolicTraits = [],
        monospaced: Bool = false
    ) -> UIFont {
        let category = UITraitCollection.current.preferredContentSizeCategory.rawValue
        let key = "\(category)-\(traits.rawValue)-\(monospaced)"
        if let font = fonts[key] { return font }

        let body = UIFont.preferredFont(forTextStyle: .body)
        if monospaced {
            let font = UIFont.monospacedSystemFont(ofSize: body.pointSize, weight: .regular)
            fonts[key] = font
            return font
        }
        let descriptor = body.fontDescriptor.withSymbolicTraits(
            body.fontDescriptor.symbolicTraits.union(traits)
        ) ?? body.fontDescriptor
        let font = UIFont(descriptor: descriptor, size: body.pointSize)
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

    static let backgroundColor = UIColor.systemBackground
    static let textColor = UIColor.secondaryLabel
    static let headingColor = UIColor.label
    static let blockDelimiterColor = UIColor.secondaryLabel
    static let todoColor = UIColor.label
    static let doneColor = UIColor.secondaryLabel
}
