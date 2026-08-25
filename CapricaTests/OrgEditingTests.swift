import XCTest
import UIKit
@testable import Caprica

@MainActor
final class OrgEditingTests: XCTestCase {
    func testReturnContinuesSupportedMarkersAndIndentation() throws {
        let cases = [
            ("* Heading", "* "),
            ("** Heading", "** "),
            ("*** Heading", "*** "),
            ("**** Heading", "**** "),
            ("*\tHeading", "*\t"),
            ("  - Item", "  - "),
            ("\t+ Item", "\t+ "),
            ("\t+\tItem", "\t+\t"),
            ("  - [ ] Task", "  - [ ] "),
            ("  + [X] Done", "  + [ ] ")
        ]

        for (text, expectedPrefix) in cases {
            let edit = try XCTUnwrap(OrgEditing.edit(
                in: text,
                selectedRange: caret(atEndOf: text),
                replacementText: "\n"
            ))
            XCTAssertEqual(applying(edit, to: text), text + "\n" + expectedPrefix)
        }
    }

    func testReturnDoesNotContinueIndentedStarsAsHeadings() {
        for text in ["  * note", "\t* note", "  ** note"] {
            XCTAssertNil(OrgEditing.edit(
                in: text,
                selectedRange: caret(atEndOf: text),
                replacementText: "\n"
            ))
        }
    }

    func testEmptyCheckboxWithoutTrailingSpaceIsRecognized() throws {
        let text = "- [ ]"
        let edit = try returnEdit(atEndOf: text)

        XCTAssertEqual(applying(edit, to: text), "")
    }

    func testEmptyNestedItemOutdentsThroughContiguousParentsThenExits() throws {
        var text = "- Parent\n  + Child\n    - [ ] "

        var edit = try returnEdit(atEndOf: text)
        text = applying(edit, to: text)
        XCTAssertEqual(text, "- Parent\n  + Child\n  - [ ] ")

        edit = try returnEdit(atEndOf: text)
        text = applying(edit, to: text)
        XCTAssertEqual(text, "- Parent\n  + Child\n- [ ] ")

        edit = try returnEdit(atEndOf: text)
        XCTAssertEqual(applying(edit, to: text), "- Parent\n  + Child\n")
    }

    func testEmptyNestedItemOutdentsAcrossLineEndingStyles() throws {
        for lineEnding in ["\n", "\r\n", "\r"] {
            let text = "- Parent\(lineEnding)  - [ ] "
            let edit = try returnEdit(atEndOf: text)

            XCTAssertEqual(
                applying(edit, to: text),
                "- Parent\(lineEnding)- [ ] ",
                "line ending: \(lineEnding.debugDescription)"
            )
        }
    }

    func testOutdentDoesNotUseAnUnrelatedEarlierList() throws {
        let text = "  - Earlier\n\n    - "
        let edit = try returnEdit(atEndOf: text)

        XCTAssertEqual(applying(edit, to: text), "  - Earlier\n\n    ")
    }

    func testCheckboxShortcutIsARegularMechanicalEdit() throws {
        let typedText = "x"
        let edit = try XCTUnwrap(OrgEditing.edit(
            in: typedText,
            selectedRange: caret(atEndOf: typedText),
            replacementText: " "
        ))

        XCTAssertEqual(applying(edit, to: typedText), "- [ ] ")
    }

    func testMarkerReplacementAndNestingAreMechanicalEdits() throws {
        let cases = [
            ("- +", "+ "),
            ("+ -", "- "),
            ("- -", "  - "),
            ("- x", "- [ ] "),
            ("+ [ ] x", "  + [ ] ")
        ]

        for (text, expected) in cases {
            let edit = try XCTUnwrap(OrgEditing.edit(
                in: text,
                selectedRange: caret(atEndOf: text),
                replacementText: " "
            ))
            XCTAssertEqual(applying(edit, to: text), expected)
        }
    }

    func testStarShortcutDemotesAnEmptyHeading() throws {
        let cases = [
            ("* *", "** "),
            ("** *", "*** "),
            ("*\t*", "**\t")
        ]

        for (text, expected) in cases {
            let edit = try XCTUnwrap(OrgEditing.edit(
                in: text,
                selectedRange: caret(atEndOf: text),
                replacementText: " "
            ))
            XCTAssertEqual(applying(edit, to: text), expected, "text: \(text)")
        }
    }

    func testStarShortcutOnlyAppliesToAnEmptyHeadingPrefix() {
        for text in ["* Heading *", "- *", "  - [ ] *", "  * *", "* -", "* x"] {
            XCTAssertNil(
                OrgEditing.edit(
                    in: text,
                    selectedRange: caret(atEndOf: text),
                    replacementText: " "
                ),
                "text: \(text)"
            )
        }
    }

    func testHeadingDemotionUndoRestoresTheOriginalHeading() throws {
        let (controller, textView, undoManager) = try makeEditor(initialText: "* ")

        type("*", in: controller, textView: textView, grouped: true)
        XCTAssertEqual(textView.text, "* *")

        type(" ", in: controller, textView: textView, grouped: true)
        XCTAssertEqual(textView.text, "** ")

        undoManager.undo()
        XCTAssertEqual(textView.text, "* ")
    }

    func testReturnBeforeOrInsidePrefixFallsBackToNormalInsertion() {
        let cases = [("* Heading", 2), ("- Item", 2), ("+ [ ] Task", 6)]
        for (text, prefixLength) in cases {
            for location in 0..<prefixLength {
                XCTAssertNil(
                    OrgEditing.edit(
                        in: text,
                        selectedRange: NSRange(location: location, length: 0),
                        replacementText: "\n"
                    ),
                    "text: \(text), location: \(location)"
                )
            }
        }
    }

    func testPotentialShortcutCharactersAreHandledAsExplicitEdits() throws {
        let initialCheckbox = try XCTUnwrap(OrgEditing.pendingShortcutEdit(
            in: "  ",
            selectedRange: NSRange(location: 2, length: 0),
            replacementText: "X"
        ))
        XCTAssertEqual(applying(initialCheckbox, to: "  "), "  X")

        let markerSwitch = try XCTUnwrap(OrgEditing.pendingShortcutEdit(
            in: "- ",
            selectedRange: NSRange(location: 2, length: 0),
            replacementText: "+"
        ))
        XCTAssertEqual(applying(markerSwitch, to: "- "), "- +")
    }

    func testCheckboxShortcutUndoRemovesTheCheckbox() throws {
        let (controller, textView, undoManager) = try makeEditor(initialText: "")

        type("x", in: controller, textView: textView, grouped: true)
        XCTAssertEqual(textView.text, "x")

        type(" ", in: controller, textView: textView, grouped: true)
        XCTAssertEqual(textView.text, "- [ ] ")

        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        XCTAssertEqual(textView.text, "")
    }

    func testExistingShortcutUndoRestoresTheLiteralText() throws {
        let cases = [("x", "- [ ] "), ("- +", "+ ")]

        for (initialText, expandedText) in cases {
            let (controller, textView, undoManager) = try makeEditor(initialText: initialText)

            type(" ", in: controller, textView: textView)
            XCTAssertEqual(textView.text, expandedText, "initial text: \(initialText)")

            undoManager.undo()
            XCTAssertEqual(textView.text, initialText, "initial text: \(initialText)")
        }
    }

    func testFreshMarkerShortcutUndoRestoresTheOriginalPrefix() throws {
        let (controller, textView, undoManager) = try makeEditor(initialText: "- ")

        type("+", in: controller, textView: textView, grouped: true)
        XCTAssertEqual(textView.text, "- +")

        type(" ", in: controller, textView: textView, grouped: true)
        XCTAssertEqual(textView.text, "+ ")

        undoManager.undo()
        XCTAssertEqual(textView.text, "- ")
    }

    /// Pressing Return on a heading creates a line whose content is just the marker;
    /// it must still highlight as a heading before anything is typed after it.
    func testHeadingWithNoTextStillHighlights() {
        XCTAssertFalse(OrgHighlighter.styles(in: "* ").isEmpty)
        XCTAssertFalse(OrgHighlighter.styles(in: "** ").isEmpty)
    }

    /// Feeds one character through the delegate and asserts the editor intercepted it.
    private func type(
        _ text: String,
        in controller: FileViewController,
        textView: UITextView,
        grouped: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let undoManager = textView.undoManager
        if grouped { undoManager?.beginUndoGrouping() }
        XCTAssertFalse(
            controller.textView(
                textView,
                shouldChangeTextIn: textView.selectedRange,
                replacementText: text
            ),
            "expected the editor to intercept \(text.debugDescription)",
            file: file,
            line: line
        )
        if grouped { undoManager?.endUndoGrouping() }
    }

    private func returnEdit(atEndOf text: String) throws -> OrgEditing.Edit {
        try XCTUnwrap(OrgEditing.edit(
            in: text,
            selectedRange: caret(atEndOf: text),
            replacementText: "\n"
        ))
    }

    private func caret(atEndOf text: String) -> NSRange {
        NSRange(location: text.utf16.count, length: 0)
    }

    private func applying(_ edit: OrgEditing.Edit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    private func makeEditor(
        initialText: String
    ) throws -> (FileViewController, UITextView, UndoManager) {
        let controller = FileViewController(file: .init(
            url: URL(fileURLWithPath: "/tmp/OrgEditingTests.org")
        ))
        let textView = controller.textViewForTesting
        textView.delegate = controller
        textView.text = initialText
        textView.selectedRange = caret(atEndOf: initialText)
        let undoManager = try XCTUnwrap(textView.undoManager)
        return (controller, textView, undoManager)
    }
}
