import XCTest
import UIKit
@testable import Caprica

/// Exercises the styling path against a real TextKit 2 stack, without a text view.
///
/// The parsing tests pin the Org rules. The layout tests exist to answer the
/// questions the design rests on: that paragraphs are built lazily, that laying out
/// a viewport builds a fraction of a large document, that a font delivered this way
/// actually reaches layout, and that an edit rebuilds only the line it touched.
@MainActor
final class OrgHighlightingTests: XCTestCase {
    // MARK: - Line parsing

    func testHeadingStylesCoverTheWholeHeadlineExceptItsLineBreak() {
        let styles = OrgHighlighter.styles(inLine: "** Some heading\n")
        XCTAssertEqual(styles.first?.range, NSRange(location: 0, length: 15))
    }

    func testHeadingColourFollowsDepthAndCyclesAfterEight() {
        func colour(_ line: String) -> UIColor? {
            OrgHighlighter.styles(inLine: line).first?.attributes[.foregroundColor] as? UIColor
        }
        XCTAssertEqual(colour("* One"), OrgTheme.color(forHeadingLevel: 1))
        XCTAssertEqual(colour("*** Three"), OrgTheme.color(forHeadingLevel: 3))
        XCTAssertNotEqual(colour("* One"), colour("** Two"))
        XCTAssertEqual(colour("********* Nine"), colour("* One"))
    }

    /// Pressing Return on a heading creates a line whose content is just the marker;
    /// it must still highlight as a heading before anything is typed after it.
    func testHeadingWithNoTextStillHighlights() {
        XCTAssertFalse(OrgHighlighter.styles(inLine: "* ").isEmpty)
        XCTAssertFalse(OrgHighlighter.styles(inLine: "** ").isEmpty)
        XCTAssertFalse(OrgHighlighter.styles(inLine: "*\n").isEmpty)
    }

    func testNonHeadingsAreUnstyled() {
        for line in ["Plain text\n", "  - A list item\n", "*bold-ish but no space\n", "\n"] {
            XCTAssertTrue(OrgHighlighter.styles(inLine: line).isEmpty, "styled: \(line.debugDescription)")
        }
    }

    func testTaskKeywordsAreColouredButLookalikesAreNot() {
        func keywordColour(_ line: String) -> UIColor? {
            let styles = OrgHighlighter.styles(inLine: line)
            guard styles.count > 1 else { return nil }
            return styles[1].attributes[.foregroundColor] as? UIColor
        }
        XCTAssertEqual(keywordColour("* TODO Write it\n"), OrgTheme.todoColor)
        XCTAssertEqual(keywordColour("** DONE Wrote it\n"), OrgTheme.doneColor)
        XCTAssertNil(keywordColour("* TODOs are a trap\n"))
        XCTAssertNil(keywordColour("* Nothing here\n"))
    }

    // MARK: - Layout behaviour

    func testStylingIsBuiltForAFractionOfALargeDocument() {
        let stack = Stack(text: (1...1000).map { "* Heading \($0)" }.joined(separator: "\n"))

        stack.layoutManager.ensureLayout(for: CGRect(x: 0, y: 0, width: 320, height: 600))

        XCTAssertGreaterThan(stack.styledParagraphs, 0, "styling never ran")
        XCTAssertLessThan(
            stack.styledParagraphs, 200,
            "a 600pt viewport styled \(stack.styledParagraphs) of 1000 paragraphs"
        )
    }

    /// Rendering attributes on `NSTextLayoutManager` reach drawing but not layout
    /// metrics, so heading fonts have to arrive as a substituted paragraph. Measure
    /// it: a heading that silently lays out in the body font still looks plausible.
    func testHeadingFontReachesLayout() throws {
        func headlineWidth(styled: Bool) throws -> CGFloat {
            let stack = Stack(text: "* Heading line\n", styled: styled)
            stack.layoutManager.ensureLayout(for: stack.contentStorage.documentRange)
            let fragment = try XCTUnwrap(stack.fragment(atUTF16Offset: 0))
            return try XCTUnwrap(fragment.textLineFragments.first).typographicBounds.width
        }

        XCTAssertGreaterThan(
            try headlineWidth(styled: true), try headlineWidth(styled: false),
            "the bold heading font did not reach layout"
        )
    }

    func testEditingALineRestylesOnlyThatLine() {
        let stack = Stack(text: (1...200).map { "line \($0)" }.joined(separator: "\n"))
        stack.layoutManager.ensureLayout(for: CGRect(x: 0, y: 0, width: 320, height: 600))
        stack.resetCount()

        stack.contentStorage.performEditingTransaction {
            stack.contentStorage.textStorage?.replaceCharacters(
                in: NSRange(location: 0, length: 0), with: "* "
            )
        }
        stack.layoutManager.ensureLayout(for: CGRect(x: 0, y: 0, width: 320, height: 600))

        XCTAssertEqual(stack.builtParagraphs, 1, "one keystroke rebuilt \(stack.builtParagraphs) paragraphs")
        XCTAssertEqual(stack.styledParagraphs, 1, "the edited line did not become a heading")
    }

    /// Dynamic Type and appearance changes alter heading fonts and colours, which are
    /// baked into paragraphs that TextKit has already built and cached.
    func testInvalidationRebuildsCachedParagraphs() {
        let stack = Stack(text: "* Heading\nbody\n")
        stack.layoutManager.ensureLayout(for: stack.contentStorage.documentRange)
        stack.resetCount()

        let textStorage = stack.contentStorage.textStorage!
        stack.contentStorage.performEditingTransaction {
            textStorage.edited(
                .editedAttributes,
                range: NSRange(location: 0, length: textStorage.length),
                changeInLength: 0
            )
        }
        stack.layoutManager.ensureLayout(for: stack.contentStorage.documentRange)

        XCTAssertGreaterThan(stack.builtParagraphs, 0, "invalidation did not rebuild any paragraph")
    }

    // MARK: - Harness

    /// A text view's TextKit 2 stack, assembled directly so layout can be driven, with
    /// the same delegate the controller installs.
    private final class Stack: NSObject, NSTextContentStorageDelegate {
        let contentStorage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        private(set) var builtParagraphs = 0
        private(set) var styledParagraphs = 0

        private let styled: Bool

        init(text: String, styled: Bool = true) {
            self.styled = styled
            super.init()
            contentStorage.delegate = self
            contentStorage.addTextLayoutManager(layoutManager)
            layoutManager.textContainer = NSTextContainer(
                size: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
            )
            contentStorage.textStorage?.setAttributedString(NSAttributedString(
                string: text,
                attributes: [
                    .font: UIFont.preferredFont(forTextStyle: .body),
                    .foregroundColor: UIColor.label
                ]
            ))
        }

        func resetCount() {
            builtParagraphs = 0
            styledParagraphs = 0
        }

        nonisolated func textContentStorage(
            _ textContentStorage: NSTextContentStorage,
            textParagraphWith range: NSRange
        ) -> NSTextParagraph? {
            MainActor.assumeIsolated {
                builtParagraphs += 1
                guard styled,
                      let textStorage = textContentStorage.textStorage,
                      let paragraph = OrgHighlighter.styledParagraph(for: range, in: textStorage) else {
                    return nil
                }
                styledParagraphs += 1
                return paragraph
            }
        }

        func fragment(atUTF16Offset offset: Int) -> NSTextLayoutFragment? {
            guard let location = contentStorage.location(
                contentStorage.documentRange.location, offsetBy: offset
            ) else { return nil }
            return layoutManager.textLayoutFragment(for: location)
        }
    }
}
