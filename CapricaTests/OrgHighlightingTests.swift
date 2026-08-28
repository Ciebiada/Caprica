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

    func testOnlyCheckboxMarkerUsesMonospacedFont() throws {
        let cases = [
            ("- [ ] Open task\n", "[ ]"),
            ("  + [X] Done task\n", "[X]"),
            ("- [ ]\n", "[ ]")
        ]
        for (line, expectedMarker) in cases {
            let marker = try XCTUnwrap(
                OrgHighlighter.styles(inLine: line).first { $0.attributes[.font] != nil }
            )
            XCTAssertEqual((line as NSString).substring(with: marker.range), expectedMarker)
            XCTAssertTrue(
                (marker.attributes[.font] as? UIFont)?
                    .fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true
            )
        }
    }

    func testCheckboxLookalikesAreNotStyled() {
        for line in ["[ ] Not a list\n", "Text [X] inline\n", "- [X]touching text\n"] {
            XCTAssertTrue(OrgHighlighter.styles(inLine: line).isEmpty)
        }
    }

    func testSourceBlockHidesDelimiterPrefixesAndStylesItsBody() throws {
        let text = "#+begin_src swift\nlet value = 1\n#+end_src\n" as NSString
        let lines = paragraphRanges(in: text)
        let cache = OrgBlockParser.Cache()

        for line in [lines[0], lines[2]] {
            let styles = OrgHighlighter.styles(
                forParagraph: line,
                in: text,
                blockStateCache: cache
            )
            let hidden = try XCTUnwrap(styles.last)
            XCTAssertEqual(
                (text.substring(with: line) as NSString).substring(with: hidden.range).lowercased(),
                line == lines[0] ? "#+begin_" : "#+end_"
            )
            XCTAssertEqual((hidden.attributes[.foregroundColor] as? UIColor), .clear)
            XCTAssertLessThan((hidden.attributes[.font] as? UIFont)?.pointSize ?? 1, 0.1)
        }

        let bodyStyles = OrgHighlighter.styles(
            forParagraph: lines[1],
            in: text,
            blockStateCache: cache
        )
        let body = try XCTUnwrap(bodyStyles.first)
        let font = try XCTUnwrap(body.attributes[.font] as? UIFont)
        let paragraph = try XCTUnwrap(body.attributes[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        XCTAssertGreaterThan(paragraph.firstLineHeadIndent, 0)
        XCTAssertEqual(paragraph.headIndent, paragraph.firstLineHeadIndent)
    }

    func testQuoteBlockHidesDelimiterPrefixesButLeavesBodyUnindented() throws {
        let text = "  #+BEGIN_QUOTE\nA quoted line.\n  #+END_QUOTE\n" as NSString
        let lines = paragraphRanges(in: text)
        let cache = OrgBlockParser.Cache()

        XCTAssertFalse(OrgHighlighter.styles(
            forParagraph: lines[0], in: text, blockStateCache: cache
        ).isEmpty)
        XCTAssertTrue(OrgHighlighter.styles(
            forParagraph: lines[1], in: text, blockStateCache: cache
        ).isEmpty)
        XCTAssertFalse(OrgHighlighter.styles(
            forParagraph: lines[2], in: text, blockStateCache: cache
        ).isEmpty)
    }

    func testOnlyMatchingEndDelimiterClosesASourceBlock() throws {
        let text = "#+begin_src\n* code, not a heading\n#+end_quote\n* still code\n#+end_src\n* Heading\n" as NSString
        let lines = paragraphRanges(in: text)
        let cache = OrgBlockParser.Cache()

        for index in [1, 2, 3] {
            let style = try XCTUnwrap(
                OrgHighlighter.styles(
                    forParagraph: lines[index],
                    in: text,
                    blockStateCache: cache
                ).first
            )
            XCTAssertNotNil(style.attributes[.font] as? UIFont, "line \(index) was not source")
        }
        XCTAssertEqual(
            OrgHighlighter.styles(
                forParagraph: lines[5],
                in: text,
                blockStateCache: cache
            ).first?.range,
            NSRange(location: 0, length: 9)
        )
    }

    func testBlockStateCacheScansLargeDocumentLinearly() {
        let text = (["#+begin_src", "code", "#+end_src"]
            + (1...1000).map { "paragraph \($0)" })
            .joined(separator: "\n") as NSString
        let lines = paragraphRanges(in: text)
        let cache = OrgBlockParser.Cache()

        for line in lines {
            _ = OrgHighlighter.styles(
                forParagraph: line,
                in: text,
                blockStateCache: cache
            )
        }

        XCTAssertLessThanOrEqual(cache.scannedParagraphs, lines.count)
        let scansAfterFirstPass = cache.scannedParagraphs
        for line in lines.reversed() {
            _ = OrgHighlighter.styles(
                forParagraph: line,
                in: text,
                blockStateCache: cache
            )
        }
        XCTAssertEqual(cache.scannedParagraphs, scansAfterFirstPass)
    }

    func testBlockStateCacheInvalidatesAfterDelimiterEdit() throws {
        let text = NSMutableString(string: "#+begin_src\n* code\n#+end_src\n")
        let cache = OrgBlockParser.Cache()
        var lines = paragraphRanges(in: text)

        let sourceStyle = try XCTUnwrap(OrgHighlighter.styles(
            forParagraph: lines[1],
            in: text,
            blockStateCache: cache
        ).first)
        XCTAssertTrue(
            (sourceStyle.attributes[.font] as? UIFont)?
                .fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true
        )

        let editRange = NSRange(location: 2, length: 1)
        cache.invalidate(from: OrgBlockParser.editImpact(
            in: text,
            replacing: editRange,
            with: ""
        ).paragraphStart)
        text.deleteCharacters(in: editRange)
        lines = paragraphRanges(in: text)

        let headingStyle = try XCTUnwrap(OrgHighlighter.styles(
            forParagraph: lines[1],
            in: text,
            blockStateCache: cache
        ).first)
        XCTAssertEqual(
            headingStyle.attributes[.foregroundColor] as? UIColor,
            OrgTheme.color(forHeadingLevel: 1)
        )
    }

    func testCompletingAndRemovingDelimiterInvalidatesFollowingParagraphs() {
        let incomplete = "#+begin_sr\ncode\n" as NSString
        let completedDelimiter = OrgBlockParser.editImpact(
            in: incomplete,
            replacing: NSRange(location: 10, length: 0),
            with: "c"
        )
        XCTAssertEqual(completedDelimiter.paragraphStart, 0)
        XCTAssertTrue(completedDelimiter.delimitersChanged)

        let complete = "#+begin_src\ncode\n#+end_src\nafter\n" as NSString
        XCTAssertTrue(OrgBlockParser.editImpact(
            in: complete,
            replacing: NSRange(location: 2, length: 1),
            with: ""
        ).delimitersChanged)
        XCTAssertFalse(OrgBlockParser.editImpact(
            in: complete,
            replacing: NSRange(location: 13, length: 0),
            with: "x"
        ).delimitersChanged)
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

    private func paragraphRanges(in string: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var location = 0
        while location < string.length {
            let range = string.lineRange(for: NSRange(location: location, length: 0))
            ranges.append(range)
            location = NSMaxRange(range)
        }
        return ranges
    }

    /// A text view's TextKit 2 stack, assembled directly so layout can be driven, with
    /// the same delegate the controller installs.
    @MainActor
    private final class Stack: NSObject, @preconcurrency NSTextContentStorageDelegate {
        let contentStorage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        private(set) var builtParagraphs = 0
        private(set) var styledParagraphs = 0
        private let blockStateCache = OrgBlockParser.Cache()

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

        func textContentStorage(
            _ textContentStorage: NSTextContentStorage,
            textParagraphWith range: NSRange
        ) -> NSTextParagraph? {
            builtParagraphs += 1
            guard styled,
                  let textStorage = textContentStorage.textStorage,
                  let paragraph = OrgHighlighter.styledParagraph(
                    for: range,
                    in: textStorage,
                    blockStateCache: blockStateCache
                  ) else {
                return nil
            }
            styledParagraphs += 1
            return paragraph
        }

        func fragment(atUTF16Offset offset: Int) -> NSTextLayoutFragment? {
            guard let location = contentStorage.location(
                contentStorage.documentRange.location, offsetBy: offset
            ) else { return nil }
            return layoutManager.textLayoutFragment(for: location)
        }
    }
}
