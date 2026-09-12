import XCTest
import UIKit
@testable import Caprica

@MainActor
final class OrgEditingTests: XCTestCase {
    func testBodyWrappingMovesFoldMarkerAndKeepsToolbarFoldTargetCurrent() async throws {
        let initialText = "* First\nBody\n* Second\nSecond body"
        let url = try makeTemporaryFile(contents: initialText)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = FileViewController(file: .init(url: url, isEmpty: false))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let loaded = await eventually { controller.textView.text == initialText }
        XCTAssertTrue(loaded)
        let textView = controller.textView
        let secondLocation = (initialText as NSString).range(of: "* Second").location
        XCTAssertEqual(controller.toggleFold(at: secondLocation), .folded)
        window.layoutIfNeeded()
        textView.layoutIfNeeded()
        let overlay = try XCTUnwrap(textView.subviews.compactMap { $0 as? FoldOverlayView }.first)
        let originalMarker = try XCTUnwrap(overlay.markerOrigins.first)

        let range = NSRange(location: (initialText as NSString).range(of: "Body").location, length: 0)
        let insertion = String(repeating: "wrapping words ", count: 12)
        textView.selectedRange = range
        XCTAssertTrue(controller.textView(textView, shouldChangeTextIn: range, replacementText: insertion))
        textView.textStorage.replaceCharacters(in: range, with: insertion)
        textView.selectedRange = NSRange(location: range.location + insertion.utf16.count, length: 0)
        controller.textViewDidChange(textView)
        textView.layoutIfNeeded()

        let movedMarker = try XCTUnwrap(overlay.markerOrigins.first)
        XCTAssertGreaterThan(movedMarker.y, originalMarker.y)
        textView.selectedRange = NSRange(
            location: secondLocation + insertion.utf16.count,
            length: 0
        )
        XCTAssertEqual(controller.cycleFoldAtSelection(), .subtree)
        XCTAssertEqual(controller.toggleFold(at: secondLocation + insertion.utf16.count), .folded)
        if let document = controller.document {
            let closed = await document.close()
            XCTAssertTrue(closed)
        }
    }

    func testToolbarFoldActsOnTheHeadingContainingTheCaret() throws {
        let text = "* Heading\nBody"
        let url = try makeTemporaryFile(contents: text)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = FileViewController(file: .init(url: url, isEmpty: false))
        controller.loadViewIfNeeded()
        let textView = controller.textView
        textView.text = text

        textView.selectedRange = NSRange(location: 2, length: 0)
        XCTAssertEqual(controller.cycleFoldAtSelection(), .folded)
        XCTAssertEqual(controller.cycleFoldAtSelection(), .subtree)

        textView.selectedRange = NSRange(location: (text as NSString).range(of: "Body").location, length: 0)
        XCTAssertEqual(controller.cycleFoldAtSelection(), .folded)
    }

    func testCheckboxMarkerRangeCoversOnlyTheThreeCharacterCell() {
        let cases: [(String, NSRange?)] = [
            ("- [ ] Open", NSRange(location: 2, length: 3)),
            ("  + [X] Done", NSRange(location: 4, length: 3)),
            ("\t- [x] Done", NSRange(location: 3, length: 3)),
            ("- [-] Partial", NSRange(location: 2, length: 3)),
            ("- [ ]\r\n", NSRange(location: 2, length: 3)),
            ("Text [ ] inline", nil),
            ("- [X]touching", nil)
        ]

        for (line, expected) in cases {
            XCTAssertEqual(OrgEditing.checkboxMarkerRange(inLine: line), expected, line)
        }
    }

    func testTappingCheckboxStateTogglesItAndPreservesSelection() throws {
        let selection = NSRange(location: 10, length: 0)
        let cases = [
            ("- [ ] Open", 2, "- [X] Open"),
            ("- [X] Done", 4, "- [ ] Done"),
            ("- [x] Done", 3, "- [ ] Done"),
            ("- [-] Partial", 2, "- [ ] Partial")
        ]

        for (text, location, expected) in cases {
            let markerRange = try XCTUnwrap(OrgEditing.checkboxMarkerRange(
                in: text as NSString,
                containing: location
            ))
            let edit = OrgEditing.checkboxToggleEdit(
                in: text as NSString,
                markerRange: markerRange,
                selectedRange: selection
            )
            XCTAssertEqual(applying(edit, to: text), expected)
            XCTAssertEqual(edit.selectedRange, selection)
        }
    }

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
                in: text as NSString,
                selectedRange: caret(atEndOf: text),
                replacementText: "\n"
            ))
            XCTAssertEqual(applying(edit, to: text), text + "\n" + expectedPrefix)
        }
    }

    func testReturnAfterFoldedHeadingInsertsSiblingAfterItsSubtree() throws {
        let initialText = "* Parent\nBody\n** Child\nChild body\n* Peer"
        let (controller, textView, _) = try makeEditor(initialText: initialText)
        textView.selectedRange = NSRange(location: "* Parent".utf16.count, length: 0)

        XCTAssertEqual(controller.toggleFold(at: 0), .folded)
        type("\n", in: controller, textView: textView)

        XCTAssertEqual(
            textView.text,
            "* Parent\nBody\n** Child\nChild body\n* \n* Peer"
        )
        XCTAssertEqual(
            textView.selectedRange,
            NSRange(location: ("* Parent\nBody\n** Child\nChild body\n* ").utf16.count, length: 0)
        )
        XCTAssertEqual(
            controller.toggleFold(at: 0),
            .children,
            "the parent should remain folded after inserting its sibling"
        )
    }

    func testBackspaceAfterReturnOnFoldedHeadingReturnsToParentHeadline() throws {
        for suffix in ["", "\n* Peer"] {
            let initialText = "* Parent\n** Child" + suffix
            let (controller, textView, _) = try makeEditor(initialText: initialText)
            textView.selectedRange = NSRange(location: "* Parent".utf16.count, length: 0)

            XCTAssertEqual(controller.toggleFold(at: 0), .folded)
            type("\n", in: controller, textView: textView)

            let spaceBeforeCaret = NSRange(
                location: textView.selectedRange.location - 1,
                length: 1
            )
            XCTAssertFalse(deletes(spaceBeforeCaret, in: controller, textView: textView))

            XCTAssertEqual(textView.text, initialText, suffix)
            XCTAssertEqual(
                textView.selectedRange,
                NSRange(location: "* Parent".utf16.count, length: 0),
                suffix
            )
            XCTAssertEqual(
                controller.toggleFold(at: 0),
                .children,
                "the parent should stay folded after removing the sibling"
            )
        }
    }

    func testReturnsAfterFinalFoldedHeadingCreateSiblingThenRevealContent() throws {
        for suffix in ["Body", "Body\n"] {
            let initialText = "* Parent\n" + suffix
            let (controller, textView, _) = try makeEditor(initialText: initialText)
            textView.selectedRange = NSRange(location: "* Parent".utf16.count, length: 0)

            XCTAssertEqual(controller.toggleFold(at: 0), .folded)
            type("\n", in: controller, textView: textView)

            XCTAssertEqual(textView.text, "* Parent\nBody\n* ", suffix)
            XCTAssertEqual(textView.selectedRange, caret(atEndOf: textView.text), suffix)

            type("\n", in: controller, textView: textView)

            XCTAssertEqual(textView.text, "* Parent\nBody\n", suffix)
            XCTAssertEqual(textView.selectedRange, caret(atEndOf: textView.text), suffix)
            XCTAssertEqual(
                controller.toggleFold(at: 0),
                .folded,
                "the parent should have been unfolded before typing resumed"
            )
        }
    }

    func testCaretAfterAPrefixCountsAsTheStartOfTheLine() {
        for prefix in ["* ", "*** ", "  - ", "\t+ ", "  - [ ] ", "- [X] "] {
            let text = "before\n" + prefix
            XCTAssertTrue(OrgEditing.caretFollowsPrefix(
                in: text as NSString,
                selectedRange: caret(atEndOf: text)
            ), text)
        }

        for (text, location) in [("", 0), ("*", 1), ("plain ", 6), ("* heading ", 10),
                                 ("  x ", 4), ("* heading", 1)] {
            XCTAssertFalse(OrgEditing.caretFollowsPrefix(
                in: text as NSString,
                selectedRange: NSRange(location: location, length: 0)
            ), text)
        }
    }

    func testReturnDoesNotContinueIndentedStarsAsHeadings() {
        for text in ["  * note", "\t* note", "  ** note"] {
            XCTAssertNil(OrgEditing.edit(
                in: text as NSString,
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

    func testEmptyHeadingOutdentsOneLevelAtATimeThenExits() throws {
        var text = "*** "

        for expected in ["** ", "* ", ""] {
            let edit = try returnEdit(atEndOf: text)
            text = applying(edit, to: text)
            XCTAssertEqual(text, expected)
        }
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

    func testBackspaceAtItemStartJoinsTheItemAbove() throws {
        // A checkbox and a nesting level still belong to the list their bullet names.
        let cases = [
            ("- Parent\n- |Item", "- Parent|Item"),
            ("- Parent\n  - [X] |Task", "- Parent|Task"),
            ("* Heading\n** |Subheading", "* Heading|Subheading"),
            ("- Parent\n- |", "- Parent|")
        ]

        for (markedText, expected) in cases {
            XCTAssertEqual(try backspacing(markedText), expected, "text: \(markedText)")
        }
    }

    func testBackspaceDoesNotJoinAnItemBuiltFromADifferentMarker() throws {
        // A line above from another list is no more joinable than a paragraph, so the
        // text stays put and only loses its marker.
        let cases = [
            ("* Heading\n- |Item", "* Heading\n|Item"),
            ("- Parent\n+ |Item", "- Parent\n|Item"),
            ("+ Parent\n  - [ ] |Task", "+ Parent\n  |Task"),
            ("- Item\n* |Heading", "- Item\n|Heading")
        ]

        for (markedText, expected) in cases {
            XCTAssertEqual(try backspacing(markedText), expected, "text: \(markedText)")
        }
    }

    func testBackspaceAtItemStartJoinsAcrossLineEndingStyles() throws {
        for lineEnding in ["\n", "\r\n", "\r"] {
            let markedText = "- Parent\(lineEnding)  - [ ] |Task"

            XCTAssertEqual(
                try backspacing(markedText),
                "- Parent|Task",
                "line ending: \(lineEnding.debugDescription)"
            )
        }
    }

    func testBackspaceWithNoItemAboveRemovesOnlyTheMarker() throws {
        // The top of the document, a plain paragraph, and a blank line are nothing to
        // join, so the text keeps its own line and its indentation.
        let cases = [
            ("- |Item", "|Item"),
            ("  + [ ] |Task", "  |Task"),
            ("** |Heading", "|Heading"),
            ("- |", "|"),
            ("Intro\n* |Heading", "Intro\n|Heading"),
            ("- Parent\n\n  - |Item", "- Parent\n\n  |Item")
        ]

        for (markedText, expected) in cases {
            XCTAssertEqual(try backspacing(markedText), expected, "text: \(markedText)")
        }
    }

    func testOnlyBackspaceRemovesThePrefixAtTheDelegateBoundary() throws {
        let (controller, textView, _) = try makeEditor(initialText: "- Item")
        // The space closing the prefix, deleted three ways.
        let space = NSRange(location: 1, length: 1)

        textView.selectedRange = space
        XCTAssertTrue(deletes(space, in: controller, textView: textView), "selection")

        textView.selectedRange = NSRange(location: space.location, length: 0)
        XCTAssertTrue(deletes(space, in: controller, textView: textView), "forward delete")

        textView.selectedRange = NSRange(location: NSMaxRange(space), length: 0)
        XCTAssertFalse(deletes(space, in: controller, textView: textView), "backspace")
        XCTAssertEqual(textView.text, "Item")
    }

    func testBackspaceElsewhereFallsBackToNormalDeletion() {
        // Inside the prefix, inside the text, on a plain line, and deleting a selection.
        let cases = [
            ("- Item", NSRange(location: 0, length: 1)),
            ("- Item", NSRange(location: 3, length: 1)),
            ("plain text", NSRange(location: 5, length: 1)),
            ("- Item", NSRange(location: 0, length: 2))
        ]

        for (text, range) in cases {
            XCTAssertNil(
                OrgEditing.edit(in: text as NSString, selectedRange: range, replacementText: ""),
                "text: \(text), range: \(NSStringFromRange(range))"
            )
        }
    }

    func testDisabledPrefixShortcutsLeaveEveryStructuralEditToUIKit() {
        var features = OrgFeatures.default
        features.prefixShortcuts = false

        // Return continuing a list, Backspace taking a prefix, and a marker nesting
        // or replacing another all go quiet.
        let cases: [(String, NSRange, String)] = [
            ("- Item", caret(atEndOf: "- Item"), "\n"),
            ("- ", NSRange(location: 1, length: 1), ""),
            ("- -", caret(atEndOf: "- -"), " "),
            ("* *", caret(atEndOf: "* *"), " "),
            ("- ", caret(atEndOf: "- "), "+")
        ]

        for (text, range, replacement) in cases {
            XCTAssertNil(
                OrgEditing.edit(
                    in: text as NSString,
                    selectedRange: range,
                    replacementText: replacement,
                    features: features
                ),
                "text: \(text), replacement: \(replacement.debugDescription)"
            )
            XCTAssertNil(
                OrgEditing.pendingShortcutEdit(
                    in: text as NSString,
                    selectedRange: range,
                    replacementText: replacement,
                    features: features
                ),
                "text: \(text), replacement: \(replacement.debugDescription)"
            )
        }

        // Return and Backspace stop being offered to the editor at all. A space is
        // still worth a look while the checkbox trigger is live.
        let caret = caret(atEndOf: "- Item")
        for replacement in ["\n", "+", "*"] {
            XCTAssertFalse(
                OrgEditing.handlesReplacement(
                    replacement,
                    replacementRange: caret,
                    selectedRange: caret,
                    features: features
                ),
                replacement.debugDescription
            )
        }
        let deletion = NSRange(location: 1, length: 1)
        XCTAssertFalse(OrgEditing.handlesReplacement(
            "",
            replacementRange: deletion,
            selectedRange: NSRange(location: NSMaxRange(deletion), length: 0),
            features: features
        ))
    }

    func testDisabledPrefixShortcutsKeepTheCheckboxTrigger() throws {
        var features = OrgFeatures.default
        features.prefixShortcuts = false
        let text = "x"
        let range = caret(atEndOf: text)

        XCTAssertTrue(OrgEditing.handlesReplacement(
            " ",
            replacementRange: range,
            selectedRange: range,
            features: features
        ))
        let edit = try XCTUnwrap(OrgEditing.edit(
            in: text as NSString,
            selectedRange: range,
            replacementText: " ",
            features: features
        ))

        XCTAssertEqual(applying(edit, to: text), "- [ ] ")
    }

    func testDisabledCheckboxShortcutLeavesTheXLiteral() {
        var features = OrgFeatures.default
        features.checkboxShortcut = false

        for text in ["x", "- x", "+ [ ] x"] {
            let range = caret(atEndOf: text)
            XCTAssertNil(
                OrgEditing.edit(
                    in: text as NSString,
                    selectedRange: range,
                    replacementText: " ",
                    features: features
                ),
                "text: \(text)"
            )
            XCTAssertNil(
                OrgEditing.pendingShortcutEdit(
                    in: text as NSString,
                    selectedRange: range,
                    replacementText: "x",
                    features: features
                ),
                "text: \(text)"
            )
        }
    }

    func testDisabledCheckboxShortcutKeepsTheOtherMarkers() throws {
        var features = OrgFeatures.default
        features.checkboxShortcut = false
        let text = "- +"
        let edit = try XCTUnwrap(OrgEditing.edit(
            in: text as NSString,
            selectedRange: caret(atEndOf: text),
            replacementText: " ",
            features: features
        ))

        XCTAssertEqual(applying(edit, to: text), "+ ")
        // A checkbox already in the document is still continued; the flag governs
        // typing one, not reading one.
        XCTAssertEqual(
            applying(try returnEdit(atEndOf: "- [X] Done"), to: "- [X] Done"),
            "- [X] Done\n- [ ] "
        )
    }

    func testAutocapitalizationSettingControlsTheWholeKeyboardTrait() throws {
        let (controller, textView, _) = try makeEditor(initialText: "- ")
        // The trait is only kept honest while the text view is first responder, which
        // it can only become on screen.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(textView)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        XCTAssertTrue(textView.becomeFirstResponder())

        controller.textViewDidChangeSelection(textView)
        XCTAssertEqual(textView.autocapitalizationType, .words)

        var features = OrgFeatures.default
        features.autocapitalization = false
        controller.features = features

        XCTAssertEqual(textView.autocapitalizationType, .none)

        textView.text = "A sentence. "
        textView.selectedRange = caret(atEndOf: textView.text)
        controller.textViewDidChangeSelection(textView)
        XCTAssertEqual(textView.autocapitalizationType, .none)

        controller.features = .default
        XCTAssertEqual(textView.autocapitalizationType, .sentences)
    }

    func testAppliedEditsCarryTheDocumentsTypingAttributes() throws {
        // An insertion into empty storage has nothing to inherit attributes from, so
        // this is where an unattributed edit shows up: invisible text and a caret
        // sized for the system default font.
        let (controller, textView, _) = try makeEditor(initialText: "")
        let expected = textView.typingAttributes

        type("x", in: controller, textView: textView)

        XCTAssertEqual(textView.text, "x")
        let attributes = textView.textStorage.attributes(at: 0, effectiveRange: nil)
        XCTAssertEqual(attributes[.font] as? UIFont, expected[.font] as? UIFont)
        XCTAssertEqual(
            attributes[.foregroundColor] as? UIColor,
            expected[.foregroundColor] as? UIColor
        )
    }

    func testCheckboxShortcutIsARegularMechanicalEdit() throws {
        let typedText = "x"
        let edit = try XCTUnwrap(OrgEditing.edit(
            in: typedText as NSString,
            selectedRange: caret(atEndOf: typedText),
            replacementText: " "
        ))

        XCTAssertEqual(applying(edit, to: typedText), "- [ ] ")
    }

    func testMarkerReplacementAndNestingAreMechanicalEdits() throws {
        // A repeated marker nests; any other one — a heading star included — replaces
        // the marker standing there.
        let cases = [
            ("- +", "+ "),
            ("+ -", "- "),
            ("- -", "  - "),
            ("- x", "- [ ] "),
            ("+ [ ] x", "  + [ ] "),
            ("- *", "* "),
            ("- [X] *", "* "),
            ("* -", "- "),
            ("** +", "+ "),
            ("* x", "- [ ] ")
        ]

        for (text, expected) in cases {
            let edit = try XCTUnwrap(OrgEditing.edit(
                in: text as NSString,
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
                in: text as NSString,
                selectedRange: caret(atEndOf: text),
                replacementText: " "
            ))
            XCTAssertEqual(applying(edit, to: text), expected, "text: \(text)")
        }
    }

    func testMarkerShortcutsNeedAnEmptyPrefixWithSomewhereToGo() {
        // A line with text of its own is left alone, and an indented line has no
        // heading to become — a heading only exists flush with the left margin.
        for text in ["* Heading *", "- Item +", "  - *", "  - [ ] *", "  * *", "\t- *"] {
            XCTAssertNil(
                OrgEditing.edit(
                    in: text as NSString,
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
                        in: text as NSString,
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

    func testDocumentTracksUndoThroughTheTextViewUndoManager() async throws {
        let url = try makeTemporaryFile(contents: "")
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = FileViewController(file: .init(url: url, isEmpty: false))
        controller.loadViewIfNeeded()
        let textView = controller.textView
        let document = try XCTUnwrap(controller.document)
        let didLoad = await eventually { textView.isEditable }
        XCTAssertTrue(didLoad)
        XCTAssertTrue(document.undoManager === textView.undoManager)

        let undoManager = try XCTUnwrap(textView.undoManager)
        type("x", in: controller, textView: textView, grouped: true)
        let didRecordChange = await eventually { document.hasUnsavedChanges }
        XCTAssertTrue(didRecordChange)

        undoManager.undo()
        XCTAssertEqual(textView.text, "")
        let didRecordUndo = await eventually { !document.hasUnsavedChanges }
        XCTAssertTrue(didRecordUndo)

        undoManager.redo()
        XCTAssertEqual(textView.text, "x")
        let didRecordRedo = await eventually { document.hasUnsavedChanges }
        XCTAssertTrue(didRecordRedo)

        let closeSucceeded = await document.close()
        XCTAssertTrue(closeSucceeded)
    }

    func testReleasingAnOpeningDocumentClosesItAfterOpenFinishes() async throws {
        let url = try makeTemporaryFile(contents: "Contents")
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = FileViewController(file: .init(url: url, isEmpty: false))
        let parent = UIViewController()
        parent.addChild(controller)
        controller.didMove(toParent: parent)
        controller.loadViewIfNeeded()
        let document = try XCTUnwrap(controller.document)

        // The open completion runs on the main actor, so releasing synchronously here
        // reliably exercises the in-flight path before that completion can execute.
        controller.willMove(toParent: nil)
        controller.removeFromParent()
        XCTAssertNil(controller.document)
        let didCloseAfterOpening = await eventually {
            document.fileModificationDate != nil && document.documentState.contains(.closed)
        }
        XCTAssertTrue(didCloseAfterOpening)
    }

    func testKnownEmptyFileRequestsFocusOnFirstAppearance() async throws {
        let url = try makeTemporaryFile(contents: "")
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = FileViewController(file: .init(url: url, isEmpty: true))
        let windowScene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.first as? UIWindowScene
        )
        let window = UIWindow(windowScene: windowScene)
        defer { window.isHidden = true }
        let root = UIViewController()
        let navigationController = UINavigationController(rootViewController: root)
        window.rootViewController = navigationController
        window.makeKeyAndVisible()
        navigationController.pushViewController(controller, animated: false)

        let didFocus = await eventually { controller.textView.isFirstResponder }
        XCTAssertTrue(didFocus)

        let document = try XCTUnwrap(controller.document)
        navigationController.popViewController(animated: false)
        let didClose = await eventually { document.documentState.contains(.closed) }
        XCTAssertTrue(didClose)
    }

    func testTypingBeforeKnownEmptyFileFinishesOpeningIsPreserved() async throws {
        let url = try makeTemporaryFile(contents: "")
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = FileViewController(file: .init(url: url, isEmpty: true))
        controller.loadViewIfNeeded()
        let textView = controller.textView
        let document = try XCTUnwrap(controller.document)

        XCTAssertTrue(textView.isEditable)
        textView.text = "x"
        controller.textViewDidChange(textView)

        let didRecordChange = await eventually { document.hasUnsavedChanges }
        XCTAssertTrue(didRecordChange)
        XCTAssertEqual(textView.text, "x")
        XCTAssertEqual(document.text, "x")
        XCTAssertTrue(document.hasUnsavedChanges)

        let closeSucceeded = await document.close()
        XCTAssertTrue(closeSucceeded)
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

    /// Whether the editor left `range`'s deletion to UIKit, given the text view's
    /// current selection.
    private func deletes(
        _ range: NSRange,
        in controller: FileViewController,
        textView: UITextView
    ) -> Bool {
        controller.textView(textView, shouldChangeTextIn: range, replacementText: "")
    }

    /// Backspaces at the `|` caret marker in `markedText` and returns the resulting
    /// text, marked the same way at the caret the edit leaves behind.
    private func backspacing(_ markedText: String) throws -> String {
        let caretIndex = try XCTUnwrap(markedText.firstIndex(of: "|"))
        let caret = markedText[..<caretIndex].utf16.count
        let text = markedText.replacingOccurrences(of: "|", with: "")

        let edit = try XCTUnwrap(OrgEditing.edit(
            in: text as NSString,
            selectedRange: NSRange(location: caret - 1, length: 1),
            replacementText: ""
        ))
        return (applying(edit, to: text) as NSString)
            .replacingCharacters(in: edit.selectedRange, with: "|")
    }

    private func returnEdit(atEndOf text: String) throws -> OrgEditing.Edit {
        try XCTUnwrap(OrgEditing.edit(
            in: text as NSString,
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

    private func makeTemporaryFile(contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString)
            .appendingPathExtension("org")
        try Data(contents.utf8).write(to: url, options: .atomic)
        return url
    }

    private func eventually(
        timeout: Duration = .seconds(2),
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func makeEditor(
        initialText: String
    ) throws -> (FileViewController, UITextView, UndoManager) {
        let controller = FileViewController(file: .init(
            url: URL(fileURLWithPath: "/tmp/OrgEditingTests.org"),
            isEmpty: false
        ))
        let textView = controller.textView
        textView.delegate = controller
        textView.text = initialText
        textView.selectedRange = caret(atEndOf: initialText)
        let undoManager = try XCTUnwrap(textView.undoManager)
        return (controller, textView, undoManager)
    }
}
