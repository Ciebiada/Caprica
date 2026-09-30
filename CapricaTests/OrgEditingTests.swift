import XCTest
import UIKit
@testable import Caprica

@MainActor
final class OrgEditingTests: XCTestCase {
    func testTargetRenderingRefreshesAfterTrailingSpaceAndBackspace() async throws {
        let url = try makeTemporaryFile(contents: "<<link>>")
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = FileViewController(file: .init(url: url))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let textView = controller.textView
        let loaded = await eventually { textView.text == "<<link>>" && textView.isEditable }
        XCTAssertTrue(loaded)
        XCTAssertTrue(textView.becomeFirstResponder())
        textView.selectedRange = NSRange(location: 8, length: 0)
        func hasHiddenMarkers() -> Bool? {
            textView.layoutIfNeeded()
            guard let fragment = try? self.textFragment(in: textView, at: 0),
                  let line = fragment.textLineFragments.first else { return nil }
            return line.attributedString.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == .clear
        }
        let revealedAtCaret = await eventually { hasHiddenMarkers() == false }
        XCTAssertTrue(revealedAtCaret)
        textView.insertText(" ")
        XCTAssertEqual(textView.text, "<<link>> ")
        let hiddenAfterSpace = await eventually { hasHiddenMarkers() == true }
        XCTAssertTrue(hiddenAfterSpace, "Typing a space must hide the markers without another edit")
        textView.deleteBackward()
        XCTAssertEqual(textView.text, "<<link>>")
        let revealedAfterBackspace = await eventually { hasHiddenMarkers() == false }
        XCTAssertTrue(revealedAfterBackspace)
    }

    func testFollowingLinkMovesCaretWithoutEditingDocument() throws {
        let source = "[[Link][Go]]\n** Link\nprose <<Link>>\n"
        let (controller, textView, _) = try makeEditor(initialText: source)
        XCTAssertTrue(controller.followLink("Link"))
        XCTAssertEqual(textView.selectedRange, NSRange(location: (source as NSString).range(of: "<<Link>>").location, length: 0))
        XCTAssertEqual(textView.text, source)
        let selection = textView.selectedRange
        XCTAssertFalse(controller.followLink("missing"))
        XCTAssertEqual(textView.selectedRange, selection)
    }

    func testSelectingFoldedHeadingCopiesAndDeletesItsSubtree() async throws {
        let source = "* Parent\nBody\n** Child\nChild body\n* Peer"
        let url = try makeTemporaryFile(contents: source)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = FileViewController(file: .init(url: url))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap {
            $0 as? UIWindowScene
        }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let textView = controller.textView
        let loaded = await eventually { textView.text == source && textView.isEditable }
        XCTAssertTrue(loaded)
        XCTAssertTrue(textView.becomeFirstResponder())
        XCTAssertEqual(controller.toggleFold(at: 0), .folded)

        let visibleSelection = (source as NSString).range(of: "Parent")
        textView.selectedRange = visibleSelection
        controller.textViewDidChangeSelection(textView)
        let expected = "* Parent\nBody\n** Child\nChild body\n"
        XCTAssertEqual(textView.selectedRange, visibleSelection)

        textView.copy(nil)
        XCTAssertEqual(textView.selectedRange, visibleSelection)
        XCTAssertEqual(UIPasteboard.general.string, expected)
        textView.deleteBackward()
        XCTAssertEqual(textView.text, "* Peer")
    }

    func testCuttingFoldedHeadingUsesVisibleSelectionAndRemovesSubtree() throws {
        let source = "* Parent\nBody\n* Peer"
        let (controller, textView, _) = try makeEditor(initialText: source)
        textView.isEditable = true
        XCTAssertEqual(controller.toggleFold(at: 0), .folded)
        let visibleSelection = (source as NSString).range(of: "* Parent")
        textView.selectedRange = visibleSelection

        textView.cut(nil)

        XCTAssertEqual(UIPasteboard.general.string, "* Parent\nBody\n")
        XCTAssertEqual(textView.text, "* Peer")
    }

    func testReplacingFoldedHeadingKeepsFollowingSiblingOnItsOwnLine() throws {
        let source = "* Parent\nBody\n** Child\nChild body\n* Peer"
        let cases = [
            ("New", "New\n* Peer"),
            ("* New\nNotes", "* New\nNotes\n* Peer"),
            ("* New\n", "* New\n* Peer")
        ]
        for (replacement, expected) in cases {
            let (controller, textView, _) = try makeEditor(initialText: source)
            textView.isEditable = true
            XCTAssertEqual(controller.toggleFold(at: 0), .folded)
            let visibleSelection = (source as NSString).range(of: "Parent")
            textView.selectedRange = visibleSelection

            XCTAssertFalse(controller.textView(
                textView, shouldChangeTextIn: visibleSelection, replacementText: replacement
            ))
            XCTAssertEqual(textView.text, expected)
        }
    }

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

    func testStartupFoldMarkersSurviveOpeningAnotherFileWithoutFocusing() async throws {
        let foldedText = "#+STARTUP: overview\n* Short\nHidden body\n* "
            + String(repeating: "Wrapped heading ", count: 8) + "\nHidden body"
        let foldedURL = try makeTemporaryFile(contents: foldedText)
        let otherURL = try makeTemporaryFile(contents: "* Other file\nVisible body")
        defer {
            try? FileManager.default.removeItem(at: foldedURL)
            try? FileManager.default.removeItem(at: otherURL)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        for url in [foldedURL, otherURL, foldedURL] {
            let controller = FileViewController(file: .init(url: url))
            navigation.pushViewController(controller, animated: false)
            let textView = controller.textView
            let loaded = await eventually { textView.isEditable }
            XCTAssertTrue(loaded)
            XCTAssertFalse(textView.isFirstResponder)
            if url == foldedURL {
                XCTAssertEqual(textView.text, foldedText)
                for headline in ["* Short", "* Wrapped"] {
                    let offset = (foldedText as NSString).range(of: headline).location
                    let rendered = await eventually {
                        (try? self.textFragment(in: textView, at: offset).foldMarkerRect) != nil
                    }
                    XCTAssertTrue(rendered)
                    let fragment = try textFragment(in: textView, at: offset)
                    let rect = try XCTUnwrap(fragment.foldMarkerRect)
                    let lastLine = try XCTUnwrap(fragment.textLineFragments.last {
                        $0.typographicBounds.width > 0
                    })
                    XCTAssertEqual(rect.minX, lastLine.typographicBounds.maxX, accuracy: 0.5)
                    XCTAssertEqual(rect.midY, lastLine.typographicBounds.midY, accuracy: 0.5)
                    XCTAssertTrue(fragment.renderingSurfaceBounds.contains(rect))
                    XCTAssertEqual(fragment.foldMarker?.string, "...")
                    // Render just the marker's region: geometry alone would not
                    // catch a marker that was configured but never drawn.
                    let width = Int(ceil(rect.width))
                    let height = Int(ceil(rect.height))
                    let context = try XCTUnwrap(CGContext(
                        data: nil, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ))
                    context.clear(CGRect(x: 0, y: 0, width: width, height: height))
                    fragment.draw(at: CGPoint(x: -rect.minX, y: -rect.minY), in: context)
                    let pixels = try XCTUnwrap(context.data)
                    XCTAssertTrue(UnsafeRawBufferPointer(
                        start: pixels, count: width * height * 4
                    ).contains { $0 != 0 })
                }
            }
            let document = try XCTUnwrap(controller.document)
            navigation.popViewController(animated: false)
            let closed = await eventually { document.documentState.contains(.closed) }
            XCTAssertTrue(closed)
        }
    }

    private func textFragment(in textView: UITextView, at offset: Int) throws -> TaskTextLayoutFragment {
        let manager = try XCTUnwrap(textView.textLayoutManager)
        let content = try XCTUnwrap(manager.textContentManager)
        let location = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: offset))
        return try XCTUnwrap(manager.textLayoutFragment(for: location) as? TaskTextLayoutFragment)
    }

    func testExpandedSectionScrollingAndOffscreenFoldMarker() async throws {
        let initialText = "* Heading\n" + String(repeating: "Body line\n", count: 80) + "* Peer\nEnd"
        let url = try makeTemporaryFile(contents: initialText)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = FileViewController(file: .init(url: url))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let loaded = await eventually { controller.textView.text == initialText }
        XCTAssertTrue(loaded)
        let textView = controller.textView
        window.layoutIfNeeded()
        // Model the space occupied by the keyboard toolbar without opening it.
        textView.contentInset.bottom = 60
        textView.selectedRange = NSRange(location: 2, length: 0)
        XCTAssertEqual(controller.toggleFold(at: 0), .folded)
        XCTAssertEqual(controller.toggleFold(at: 0), .subtree)
        let lastBodyCharacter = (initialText as NSString).range(of: "* Peer").location - 1
        let end = try XCTUnwrap(textView.position(
            from: textView.beginningOfDocument, offset: lastBodyCharacter
        ))

        for _ in 0..<3 {
            // A late caret reveal or viewport correction must not win over the
            // section reveal, even on a subsequent layout pass.
            textView.scrollRangeToVisible(textView.selectedRange)
            textView.setContentOffset(.zero, animated: false)
            textView.setNeedsLayout()
            textView.layoutIfNeeded()
            XCTAssertEqual(
                textView.caretRect(for: end).maxY,
                textView.contentOffset.y + textView.bounds.height - textView.adjustedContentInset.bottom,
                accuracy: 1
            )
            XCTAssertEqual(textView.selectedRange, NSRange(location: 2, length: 0))
            await Task.yield()
        }

        controller.scrollViewWillBeginDragging(textView)
        textView.setContentOffset(.zero, animated: false)
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        XCTAssertEqual(textView.contentOffset.y, 0, accuracy: 1)

        textView.setContentOffset(CGPoint(
            x: 0,
            y: textView.caretRect(for: end).maxY - textView.bounds.height
                + textView.adjustedContentInset.bottom
        ), animated: false)
        textView.layoutIfNeeded()
        for _ in 0..<3 {
            // Collapse while the expanded section's heading is offscreen. The
            // restored viewport must show its marker without a scroll or tap.
            XCTAssertEqual(controller.toggleFold(at: 0), .folded)
            textView.layoutIfNeeded()
            let fragment = try textFragment(in: textView, at: 0)
            let marker = try XCTUnwrap(fragment.foldMarkerRect).offsetBy(
                dx: fragment.layoutFragmentFrame.minX + textView.textContainerInset.left,
                dy: fragment.layoutFragmentFrame.minY + textView.textContainerInset.top
            )
            XCTAssertTrue(textView.bounds.intersects(marker))
            XCTAssertEqual(controller.toggleFold(at: 0), .subtree)
            textView.layoutIfNeeded()
            XCTAssertNil(try textFragment(in: textView, at: 0).foldMarker)

        }
        if let document = controller.document {
            let closed = await document.close()
            XCTAssertTrue(closed)
        }
    }

    func testHeadingQueriesBetweenEditApprovalAndStorageMutationUseCurrentOffsets() throws {
        let initialText = "* " + String(repeating: "a", count: 30)
        let (controller, textView, _) = try makeEditor(initialText: initialText)
        XCTAssertEqual(textView.textStorage.length, 32)
        XCTAssertNil(controller.cycleFoldAtSelection())
        controller.textViewDidChangeSelection(textView)

        for replacement in ["b", "c", ""] {
            let range = NSRange(
                location: textView.textStorage.length - (replacement.isEmpty ? 1 : 0),
                length: replacement.isEmpty ? 1 : 0
            )
            textView.selectedRange = range
            XCTAssertTrue(controller.textView(
                textView, shouldChangeTextIn: range, replacementText: replacement
            ))
            // UIKit can ask for the toolbar's heading before performing the edit.
            // Previously the cached final headline already extended beyond storage.
            XCTAssertNil(controller.cycleFoldAtSelection())
            controller.textViewDidChangeSelection(textView)
            textView.textStorage.replaceCharacters(in: range, with: replacement)
            textView.selectedRange = NSRange(
                location: range.location + replacement.utf16.count, length: 0
            )
            controller.textViewDidChange(textView)
            XCTAssertNil(controller.cycleFoldAtSelection())
            controller.textViewDidChangeSelection(textView)
        }
        XCTAssertEqual(textView.text, initialText + "b")
    }

    func testBodyWrappingMovesFoldMarkerAndKeepsToolbarFoldTargetCurrent() async throws {
        let initialText = "* First\nBody\n* Second\nSecond body"
        let url = try makeTemporaryFile(contents: initialText)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = FileViewController(file: .init(url: url))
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
        let originalFragment = try textFragment(in: textView, at: secondLocation)
        let originalMarkerY = originalFragment.layoutFragmentFrame.minY
            + (try XCTUnwrap(originalFragment.foldMarkerRect)).minY

        let range = NSRange(location: (initialText as NSString).range(of: "Body").location, length: 0)
        let insertion = String(repeating: "wrapping words ", count: 12)
        textView.selectedRange = range
        XCTAssertTrue(controller.textView(textView, shouldChangeTextIn: range, replacementText: insertion))
        textView.textStorage.replaceCharacters(in: range, with: insertion)
        textView.selectedRange = NSRange(location: range.location + insertion.utf16.count, length: 0)
        controller.textViewDidChange(textView)
        textView.layoutIfNeeded()

        let movedFragment = try textFragment(in: textView, at: secondLocation + insertion.utf16.count)
        let movedMarkerY = movedFragment.layoutFragmentFrame.minY
            + (try XCTUnwrap(movedFragment.foldMarkerRect)).minY
        XCTAssertGreaterThan(movedMarkerY, originalMarkerY)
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
        let controller = FileViewController(file: .init(url: url))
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
            ("- [ ] Open", "- [X] Open"),
            ("- [X] Done", "- [ ] Done"),
            ("- [x] Done", "- [ ] Done"),
            ("- [-] Partial", "- [ ] Partial")
        ]

        for (text, expected) in cases {
            let markerRange = try XCTUnwrap(OrgEditing.checkboxMarkerRange(inLine: text))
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

    func testTypingNewSiblingKeepsPreviousHeadingFolded() throws {
        for suffix in ["", "\n", "\n* Peer"] {
            for coalescesAttributes in [false, true] {
                let initialText = "* Parent\nBody\n** Child\nChild body" + suffix
                let (controller, textView, _) = try makeEditor(initialText: initialText)
                textView.selectedRange = NSRange(location: "* Parent".utf16.count, length: 0)
                XCTAssertEqual(controller.toggleFold(at: 0), .folded)
                type("\n", in: controller, textView: textView)
                let siblingStart = textView.selectedRange.location

                for character in "New sibling 😀" {
                    let replacement = String(character)
                    let range = textView.selectedRange
                    let acceptsEdit = controller.textView(
                        textView, shouldChangeTextIn: range, replacementText: replacement
                    )
                    if acceptsEdit {
                        textView.textStorage.beginEditing()
                        textView.textStorage.replaceCharacters(in: range, with: replacement)
                        if coalescesAttributes {
                            // UIKit can report a range that includes nearby typing
                            // or checking attributes, not just the inserted text.
                            textView.textStorage.addAttribute(
                                .foregroundColor,
                                value: OrgTheme.textColor,
                                range: NSRange(location: 0, length: textView.textStorage.length)
                            )
                        }
                        textView.textStorage.endEditing()
                        textView.selectedRange = NSRange(
                            location: range.location + replacement.utf16.count, length: 0
                        )
                        controller.textViewDidChange(textView)
                    }
                }

                XCTAssertEqual(textView.selectedRange.location,
                               siblingStart + "New sibling 😀".utf16.count)
                XCTAssertTrue(textView.text.contains("\n* New sibling 😀"))
                XCTAssertEqual(controller.toggleFold(at: 0), .children,
                               "typing the sibling must leave the parent folded")
            }
        }
    }

    func testDoubleSpacePeriodInNewSiblingKeepsPreviousHeadingFolded() throws {
        for (suffix, bypassesDelegate) in [
            ("", false), ("\n", false), ("\n* Peer", false),
            ("", true), ("\n* Peer", true)
        ] {
            let initialText = "* Parent\nBody\n** Child\nChild body" + suffix
            let (controller, textView, _) = try makeEditor(initialText: initialText)
            textView.selectedRange = NSRange(location: "* Parent".utf16.count, length: 0)
            XCTAssertEqual(controller.toggleFold(at: 0), .folded)
            type("\n", in: controller, textView: textView)

            func replace(
                _ range: NSRange, with replacement: String, bypassingDelegate: Bool = false
            ) {
                if bypassingDelegate || controller.textView(
                    textView, shouldChangeTextIn: range, replacementText: replacement
                ) {
                    textView.textStorage.replaceCharacters(in: range, with: replacement)
                    textView.selectedRange = NSRange(
                        location: range.location + replacement.utf16.count, length: 0
                    )
                    controller.textViewDidChange(textView)
                }
            }
            for character in "Sibling " {
                replace(textView.selectedRange, with: String(character))
            }
            // The keyboard's double-space shortcut replaces the previous space.
            let space = NSRange(location: textView.selectedRange.location - 1, length: 1)
            // On device it can reach the storage without a delegate callback.
            replace(space, with: ". ", bypassingDelegate: bypassesDelegate)

            XCTAssertTrue(textView.text.contains("\n* Sibling. "), suffix)
            XCTAssertEqual(controller.toggleFold(at: 0), .children,
                           "the double-space period must leave the parent folded")
        }
    }

    func testTypingInHeadingAfterFoldedPeerKeepsPeerFolded() throws {
        let initialText = "* Folded\nHidden body\n* Editing"
        let (controller, textView, _) = try makeEditor(initialText: initialText)
        XCTAssertEqual(controller.toggleFold(at: 0), .folded)

        let range = NSRange(location: initialText.utf16.count, length: 0)
        textView.selectedRange = range
        XCTAssertTrue(controller.textView(
            textView,
            shouldChangeTextIn: range,
            replacementText: " text"
        ))
        textView.textStorage.replaceCharacters(in: range, with: " Text")
        controller.textViewDidChange(textView)

        XCTAssertEqual(controller.toggleFold(at: 0), .subtree)
    }

    func testFoldedBodyDoesNotDrawTemporaryUnderlinesAndDrawsAgainWhenExpanded() throws {
        let (controller, textView, _) = try makeEditor(initialText: "* Parent\nmispelled\n* Peer")
        let manager = try XCTUnwrap(textView.textLayoutManager)
        let content = try XCTUnwrap(manager.textContentManager as? NSTextContentStorage)
        content.delegate = controller
        textView.textContainer.size = CGSize(width: 320, height: 600)
        let bodyOffset = "* Parent\n".utf16.count
        let location = try XCTUnwrap(content.location(content.documentRange.location,
                                                     offsetBy: bodyOffset))
        let end = try XCTUnwrap(content.location(location, offsetBy: "mispelled".utf16.count))
        let range = try XCTUnwrap(NSTextRange(location: location, end: end))

        func fragmentWithUnderline() throws -> NSTextLayoutFragment {
            manager.ensureLayout(for: content.documentRange)
            // Model a system decoration applied after paragraph styling. It must
            // disappear even when its color overrides the transparent foreground.
            manager.setRenderingAttributes([
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: UIColor.red
            ], for: range)
            manager.ensureLayout(for: content.documentRange)
            return try XCTUnwrap(manager.textLayoutFragment(for: location))
        }

        func drawsPixels(_ fragment: NSTextLayoutFragment) throws -> Bool {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 320, height: 100, bitsPerComponent: 8,
                bytesPerRow: 320 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.clear(CGRect(x: 0, y: 0, width: 320, height: 100))
            fragment.draw(at: CGPoint(x: 10, y: 40), in: context)
            let data = try XCTUnwrap(context.data)
            return UnsafeRawBufferPointer(start: data, count: 320 * 100 * 4).contains { $0 != 0 }
        }

        XCTAssertTrue(try drawsPixels(fragmentWithUnderline()))
        XCTAssertEqual(controller.toggleFold(at: 0), .folded)
        let hidden = try fragmentWithUnderline()
        XCTAssertTrue(hidden is FoldedTextLayoutFragment)
        XCTAssertFalse(try drawsPixels(hidden))
        XCTAssertEqual(controller.toggleFold(at: 0), .subtree)
        let visible = try fragmentWithUnderline()
        XCTAssertFalse(visible is FoldedTextLayoutFragment)
        XCTAssertTrue(try drawsPixels(visible))
        XCTAssertEqual(textView.text, "* Parent\nmispelled\n* Peer")
        XCTAssertNil(textView.textStorage.attribute(.underlineStyle, at: bodyOffset, effectiveRange: nil))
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

        let controller = FileViewController(file: .init(url: url))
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

        let controller = FileViewController(file: .init(url: url))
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

    func testEmptyFileRequestsFocusWhenItFinishesOpening() async throws {
        let url = try makeTemporaryFile(contents: "")
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = FileViewController(file: .init(url: url))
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

    func testSavingWritesTheEditorsTextWithoutItBeingCopiedIntoTheDocument() async throws {
        let url = try makeTemporaryFile(contents: "")
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = FileViewController(file: .init(url: url))
        controller.loadViewIfNeeded()
        let textView = controller.textView
        let document = try XCTUnwrap(controller.document)
        let didLoad = await eventually { textView.isEditable }
        XCTAssertTrue(didLoad)

        type("x", in: controller, textView: textView, grouped: true)
        XCTAssertEqual(textView.text, "x")

        let saved = try XCTUnwrap(document.contents(forType: "org") as? Data)
        XCTAssertEqual(String(decoding: saved, as: UTF8.self), "x")
        XCTAssertEqual(document.loadedText, "", "keystrokes must not copy the text into the document")

        let closeSucceeded = await document.close()
        XCTAssertTrue(closeSucceeded)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "x", "closing must save the editor's text")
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
            url: URL(fileURLWithPath: "/tmp/OrgEditingTests.org")
        ))
        let textView = controller.textView
        textView.delegate = controller
        textView.text = initialText
        textView.selectedRange = caret(atEndOf: initialText)
        let undoManager = try XCTUnwrap(textView.undoManager)
        return (controller, textView, undoManager)
    }
}
