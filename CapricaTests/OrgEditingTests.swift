import XCTest
import Foundation
@testable import Caprica

@MainActor
final class OrgEditingTests: XCTestCase {

    func testTodoCyclePreservesCaretAndUsesDeclaredOrder() throws {
        let cases: [(String, String)] = [
            ("* |", "* TODO |"),
            ("* TODO |", "* DONE |"),
            ("* DONE |", "* |"),
            ("** A😀| title", "** TODO A😀| title"),
            ("|* Title", "|* TODO Title"),
            ("* TODO|", "* DONE |")
        ]
        for (before, after) in cases {
            let caret = (before as NSString).range(of: "|").location
            let source = before.replacingOccurrences(of: "|", with: "") as NSString
            let edit = try XCTUnwrap(OrgEditing.todoCycleEdit(
                in: source, selectedRange: NSRange(location: caret, length: 0),
                blockStateCache: OrgBlockParser.Cache(), features: OrgFeatures(logDone: false)
            ))
            let result = NSMutableString(string: source as String)
            result.replaceCharacters(in: edit.range, with: edit.replacement)
            result.insert("|", at: edit.selectedRange.location)
            XCTAssertEqual(result as String, after)
        }
        let custom = "#+TODO: ZETA ALPHA | FINISHED\n* ALPHA Title" as NSString
        let edit = try XCTUnwrap(OrgEditing.todoCycleEdit(
            in: custom, selectedRange: NSRange(location: custom.length, length: 0),
            blockStateCache: OrgBlockParser.Cache(), features: OrgFeatures(logDone: false)
        ))
        XCTAssertEqual(edit.replacement, "FINISHED")
    }

    func testTodoCycleOnlyAppliesToHeadlines() {
        for text in ["Body", "* Heading\nBody", "  * List", "#+BEGIN_SRC text\n* Fake", "#+BEGIN_QUOTE\n* Fake"] {
            XCTAssertNil(OrgEditing.todoCycleEdit(
                in: text as NSString, selectedRange: NSRange(location: text.utf16.count, length: 0),
                blockStateCache: OrgBlockParser.Cache()
            ))
        }
    }

    func testClosedTimestampMatchesEmacsPlanningBehavior() throws {
        let stamp = "CLOSED: [2026-09-14 Mon 10:30]"
        let cases: [(String, String)] = [
            ("* TODO A😀| title", "* DONE A😀| title\n" + stamp),
            ("* TODO |\nBody", "* DONE |\n" + stamp + "\nBody"),
            ("** TODO |\n:PROPERTIES:\n:ID: abc\n:END:", "** DONE |\n" + stamp + "\n:PROPERTIES:\n:ID: abc\n:END:"),
            ("* TODO |\nSCHEDULED: <2026-09-15 Tue>\nBody", "* DONE |\n" + stamp + " SCHEDULED: <2026-09-15 Tue>\nBody"),
            ("* DONE |\n" + stamp + "\nBody", "* |\nBody"),
            ("* DONE |\n" + stamp, "* |"),
            ("* DONE |\n" + stamp + "\n", "* |\n"),
            ("* DONE |\n" + stamp + " DEADLINE: <2026-09-15 Tue>", "* |\nDEADLINE: <2026-09-15 Tue>"),
            ("* DONE |\nSCHEDULED: <2026-09-15 Tue> " + stamp, "* |\nSCHEDULED: <2026-09-15 Tue>"),
            ("* TODO |\r\nBody", "* DONE |\r\n" + stamp + "\r\nBody"),
            ("* DONE |\nBody\n" + stamp, "* |\nBody\n" + stamp),
            ("* TODO |\n" + stamp + "\n* Child", "* DONE |\n" + stamp + "\n* Child")
        ]
        let now = ISO8601DateFormatter().date(from: "2026-09-14T10:30:00Z")!
        for (before, expected) in cases {
            let caret = (before as NSString).range(of: "|").location
            let source = before.replacingOccurrences(of: "|", with: "") as NSString
            let edit = try XCTUnwrap(OrgEditing.todoCycleEdit(
                in: source, selectedRange: NSRange(location: caret, length: 0),
                blockStateCache: OrgBlockParser.Cache(), now: now, timeZone: TimeZone(secondsFromGMT: 0)!
            ))
            let result = NSMutableString(string: source as String)
            result.replaceCharacters(in: edit.range, with: edit.replacement)
            result.insert("|", at: edit.selectedRange.location)
            XCTAssertEqual(result as String, expected, before)
        }
    }

    func testCustomCompletedStatesKeepOriginalClosedTime() throws {
        let directive = "#+TODO: NEXT WAIT | FINISHED CANCELED\n"
        let stamp = "CLOSED: [2020-01-01 Wed 10:00]"
        for (before, expected) in [
            (directive + "* FINISHED Title\n" + stamp, directive + "* CANCELED Title\n" + stamp),
            (directive + "* CANCELED Title\n" + stamp, directive + "* Title"),
            (directive + "* NEXT Title\n" + stamp, directive + "* WAIT Title")
        ] {
            let source = before as NSString
            let edit = try XCTUnwrap(OrgEditing.todoCycleEdit(
                in: source, selectedRange: NSRange(location: source.range(of: "Title").location, length: 5),
                blockStateCache: OrgBlockParser.Cache()
            ))
            let result = source.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
            XCTAssertEqual(result as String, expected)
            XCTAssertEqual(result.substring(with: edit.selectedRange), "Title")
        }
    }

    func testCustomStateClosesUsingLocalTime() throws {
        let source = "#+TODO: NEXT | FINISHED\n* NEXT Title" as NSString
        let edit = try XCTUnwrap(OrgEditing.todoCycleEdit(
            in: source, selectedRange: NSRange(location: source.length, length: 0),
            blockStateCache: OrgBlockParser.Cache(),
            now: ISO8601DateFormatter().date(from: "2026-09-14T23:30:00Z")!,
            timeZone: TimeZone(identifier: "Europe/Warsaw")!
        ))
        XCTAssertEqual(source.replacingCharacters(in: edit.range, with: edit.replacement),
                       "#+TODO: NEXT | FINISHED\n* FINISHED Title\nCLOSED: [2026-09-15 Tue 01:30]")
    }

    func testCheckboxBoxCoversOnlyTheThreeCharacterCell() {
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
            XCTAssertEqual(OrgEditing.listMarker(inLine: line)?.box, expected, line)
        }
    }

    func testListMarkerSpansThePrefixUpToTheItemsText() {
        typealias Marker = OrgEditing.ListMarker
        let cases: [(String, Marker?)] = [
            ("  - Item", Marker(range: NSRange(location: 2, length: 2), box: nil)),
            ("\t+ [X]  Done\r\n", Marker(
                range: NSRange(location: 1, length: 7), box: NSRange(location: 3, length: 3)
            )),
            ("- [ ]", Marker(
                range: NSRange(location: 0, length: 5), box: NSRange(location: 2, length: 3)
            )),
            ("* Heading", nil),
            ("  * Indented stars", nil),
            ("*Bold*", nil),
            ("Text", nil)
        ]

        for (line, expected) in cases {
            XCTAssertEqual(OrgEditing.listMarker(inLine: line), expected, line)
        }
    }

    func testListMarkersAreRenderedByTheirFeatures() throws {
        let bullet = try XCTUnwrap(OrgEditing.listMarker(inLine: "- Item"))
        let checkbox = try XCTUnwrap(OrgEditing.listMarker(inLine: "- [ ] Task"))
        let plain = OrgFeatures(nativeCheckboxes: false)

        XCTAssertTrue(checkbox.isRendered(with: .default))
        XCTAssertFalse(checkbox.isRendered(with: plain))
        XCTAssertTrue(bullet.isRendered(with: plain))
    }

    func testTappingCheckboxStateTogglesItAndPreservesSelection() throws {
        let selection = NSRange(location: 10, length: 0)
        let cases = [
            ("- [ ] Open", "- [X] Open"),
            ("- [X] Done", "- [ ] Done"),
            ("- [x] Done", "- [ ] Done"),
            ("- [-] Partial", "- [ ] Partial")
        ]

        for (text, expected) in cases {
            let markerRange = try XCTUnwrap(OrgEditing.listMarker(inLine: text)?.box)
            let edit = OrgEditing.checkboxToggleEdit(
                in: text as NSString,
                markerRange: markerRange,
                selectedRange: selection
            )
            XCTAssertEqual(applying(edit, to: text), expected)
            XCTAssertEqual(edit.selectedRange, selection)
        }
    }

    func testShortcutsLeaveSourceBlocksAndTheirDelimitersAlone() throws {
        func edit(_ text: String, replacing range: NSRange? = nil, with replacement: String) -> OrgEditing.Edit? {
            OrgEditing.edit(
                in: text as NSString,
                selectedRange: range ?? caret(atEndOf: text),
                replacementText: replacement
            )
        }
        func pending(_ text: String) -> OrgEditing.Edit? {
            OrgEditing.pendingShortcutEdit(
                in: text as NSString, selectedRange: caret(atEndOf: text), replacementText: "x"
            )
        }

        for prefix in ["", "#+end_src\n", "#+begin_quote\n"] {
            XCTAssertNotNil(edit(prefix + "- foo", with: "\n"), "control: \(prefix.debugDescription)")
        }
        XCTAssertNotNil(pending(""))

        let insideSource = "#+begin_src\n"
        XCTAssertNil(edit(insideSource + "- foo", with: "\n"), "Return must not continue a list in code")
        XCTAssertNil(edit(insideSource + "* foo", with: "\n"))
        XCTAssertNil(edit(insideSource + "x", with: " "), "x plus space must not open a checkbox in code")
        XCTAssertNil(pending(insideSource))
        let checkbox = insideSource + "- [ ] "
        XCTAssertNil(edit(
            checkbox,
            replacing: NSRange(location: checkbox.utf16.count - 1, length: 1),
            with: ""
        ), "Backspace must not take a whole prefix in code")

        // Prose after the block is prose again.
        XCTAssertNotNil(edit("#+begin_src\ncode\n#+end_src\n- foo", with: "\n"))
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

    func testFirstLetterAfterAPrefixIsCapitalized() {
        for prefix in ["* ", "** ", "- ", "  + ", "- [ ] ", "before\n- [X] "] {
            for (typed, expected) in [("i", "I"), ("x", "X"), ("ż", "Ż")] {
                XCTAssertEqual(OrgEditing.capitalizedReplacement(
                    for: typed,
                    in: prefix as NSString,
                    selectedRange: caret(atEndOf: prefix)
                ), expected, prefix)
            }
        }
    }

    func testOtherTypingIsNotCapitalized() {
        for (text, typed) in [("", "i"), ("plain ", "i"), ("- item ", "i"), ("* heading\n", "i"),
                              ("- ", "I"), ("- ", "1"), ("- ", " "), ("- ", "ab"), ("- ", "ß"),
                              ("#+BEGIN_SRC sh\n- ", "i")] {
            XCTAssertNil(OrgEditing.capitalizedReplacement(
                for: typed,
                in: text as NSString,
                selectedRange: caret(atEndOf: text)
            ), "\(text.debugDescription) + \(typed)")
        }

        XCTAssertNil(OrgEditing.capitalizedReplacement(
            for: "i", in: "- " as NSString, selectedRange: NSRange(location: 1, length: 1)
        ))

        var features = OrgFeatures.default
        features.autocapitalization = false
        XCTAssertNil(OrgEditing.capitalizedReplacement(
            for: "i", in: "- " as NSString, selectedRange: caret(atEndOf: "- "), features: features
        ))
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

}
