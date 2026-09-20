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
    func testPlanningTimestampsUseOrgModernActiveAndInactiveHighlights() {
        let line = "SCHEDULED: <2026-09-15 Tue 09:00 +1w> DEADLINE: <2026-09-16 Wed -2d> CLOSED: [2026-09-14 Mon 10:30]"
        let styles = OrgHighlighter.styles(inLine: line)
        let keywords = styles.filter {
            $0.attributes[.foregroundColor] as? UIColor == OrgTheme.planningKeywordColor
        }
        XCTAssertEqual(keywords.map { (line as NSString).substring(with: $0.range) }, [
            "SCHEDULED:", "DEADLINE:", "CLOSED:"
        ])
        let highlights = styles.filter { $0.attributes[.orgTaskHighlight] != nil }
        XCTAssertEqual(highlights.map { (line as NSString).substring(with: $0.range) }, [
            "2026-09-15 Tue ", "09:00 +1w", "2026-09-16 Wed -2d", "2026-09-14 Mon ", "10:30"
        ])
        XCTAssertEqual(highlights[0].attributes[.orgTaskHighlight] as? UIColor,
                       OrgTheme.activeDateHighlightColor)
        XCTAssertEqual(highlights[1].attributes[.orgTaskHighlight] as? UIColor,
                       OrgTheme.activeTimeHighlightColor)
        XCTAssertEqual(highlights[2].attributes[.orgTaskHighlight] as? UIColor,
                       OrgTheme.activeDateHighlightColor)
        XCTAssertEqual(highlights[3].attributes[.orgTaskHighlight] as? UIColor,
                       OrgTheme.inactiveDateHighlightColor)
        XCTAssertEqual(highlights[4].attributes[.orgTaskHighlight] as? UIColor,
                       OrgTheme.inactiveTimeHighlightColor)
    }

    func testPlanningTimestampsRenderInAnyFieldOrder() {
        for line in [
            "CLOSED: [2026-09-14 Mon] SCHEDULED: <2026-09-15 Tue>",
            "DEADLINE: <2026-09-16 Wed> CLOSED: [2026-09-14 Mon]",
            "SCHEDULED: <2026-09-15 Tue> DEADLINE: <2026-09-16 Wed>"
        ] {
            let styles = OrgHighlighter.styles(inLine: line)
            XCTAssertEqual(styles.filter {
                $0.attributes[.foregroundColor] as? UIColor == OrgTheme.planningKeywordColor
            }.count, 2, line)
            XCTAssertEqual(styles.filter {
                $0.attributes[.orgTaskHighlight] != nil
            }.count, 2, line)
        }
    }

    func testPlanningTimestampIsNotStyledInsideSourceBlocksOrProse() {
        let text = "#+BEGIN_SRC text\nSCHEDULED: <2026-09-15 Tue>\n#+END_SRC" as NSString
        XCTAssertFalse(OrgHighlighter.styles(
            forParagraph: text.range(of: "SCHEDULED: <2026-09-15 Tue>"),
            in: text, blockStateCache: OrgBlockParser.Cache()
        ).contains { $0.attributes[.orgTaskHighlight] != nil })
        for line in [
            "Mention CLOSED: [2026-09-14 Mon 10:30]",
            "Mention SCHEDULED: <2026-09-15 Tue>",
            "Mention DEADLINE: <2026-09-16 Wed>"
        ] {
            XCTAssertFalse(OrgHighlighter.styles(inLine: line)
                .contains { $0.attributes[.orgTaskHighlight] != nil })
        }
    }

    func testFileLocalTodoKeywordsStyleHeadlinesBeforeTheDirective() throws {
        let text = "* FEEDBACK Review\n* CANCELED Drop\n* TODO Ordinary\n* VERIFYING Ordinary\n#+TODO: TODO FEEDBACK VERIFY | DONE CANCELED\n" as NSString
        let cache = OrgBlockParser.Cache()
        for (title, done) in [("* FEEDBACK Review", false), ("* CANCELED Drop", true), ("* TODO Ordinary", false)] {
            let styles = OrgHighlighter.styles(
                forParagraph: text.range(of: title), in: text, blockStateCache: cache
            )
            let chip = try XCTUnwrap(styles.first { $0.attributes[.orgTaskHighlight] != nil })
            XCTAssertEqual(chip.attributes[.foregroundColor] as? UIColor,
                           done ? OrgTheme.doneColor : OrgTheme.todoColor)
            if done {
                XCTAssertEqual(styles.first?.attributes[.foregroundColor] as? UIColor,
                               OrgTheme.doneHeadingColor)
            }
        }
        XCTAssertFalse(OrgHighlighter.styles(
            forParagraph: text.range(of: "* VERIFYING Ordinary"), in: text, blockStateCache: cache
        ).contains { $0.attributes[.orgTaskHighlight] != nil })
    }

    func testTodoDirectiveReplacementAndRemovalRefreshCachedKeywords() {
        let text = NSMutableString(string: "* WAIT Work\n#+TODO: WAIT | CLOSED\n")
        let cache = OrgBlockParser.Cache()
        XCTAssertTrue(cache.todoKeywords(in: text).contains("WAIT"))
        XCTAssertFalse(cache.todoKeywords(in: text).contains("TODO"))
        let range = text.range(of: "#+TODO: WAIT | CLOSED\n")
        let impact = OrgBlockParser.editImpact(in: text, replacing: range, with: "")
        XCTAssertTrue(impact.todoKeywordsChanged)
        text.deleteCharacters(in: range)
        cache.invalidate(from: impact.paragraphStart)
        XCTAssertEqual(cache.todoKeywords(in: text), .default)
    }

    func testTodoDirectiveSyntaxAndBlockExclusion() {
        let text = "#+BEGIN_SRC text\n#+TODO: FAKE | BAD\n#+END_SRC\n#+BEGIN_QUOTE\n#+TODO: ALSOFAKE | BAD\n#+END_QUOTE\n#+todo:\tWAIT REVIEW | CLOSED CANCELED\n" as NSString
        let keywords = OrgBlockParser.Cache().todoKeywords(in: text)
        XCTAssertEqual(keywords.active, ["WAIT", "REVIEW"])
        XCTAssertEqual(keywords.completed, ["CLOSED", "CANCELED"])
        for unsupported in [" #+TODO: WAIT | CLOSED", "#+SEQ_TODO: WAIT | CLOSED", "#+TODO: WAIT(w) | CLOSED(c)"] {
            XCTAssertEqual(OrgBlockParser.Cache().todoKeywords(in: unsupported as NSString), .default)
        }
        XCTAssertEqual(OrgBlockParser.Cache().todoKeywords(in: "#+TODO: WAIT CLOSED" as NSString).completed, ["CLOSED"])
    }

    // MARK: - Line parsing

    func testHeadingStylesCoverTheWholeHeadlineExceptItsLineBreak() {
        let styles = OrgHighlighter.styles(inLine: "** Some heading\n")
        XCTAssertEqual(styles.first?.range, NSRange(location: 0, length: 15))
    }

    func testHeadingsUseBoldBodyFontAndSemanticColorForTheirDepth() throws {
        for level in 1...16 {
            let line = String(repeating: "*", count: level) + " Heading"
            let style = try XCTUnwrap(OrgHighlighter.styles(inLine: line).first)
            let color = try XCTUnwrap(style.attributes[.foregroundColor] as? UIColor)
            let font = try XCTUnwrap(style.attributes[.font] as? UIFont)
            XCTAssertEqual(
                font.pointSize,
                UIFont.preferredFont(forTextStyle: .body).pointSize
            )
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
            for appearance in [UIUserInterfaceStyle.dark, .light] {
                let traits = UITraitCollection(userInterfaceStyle: appearance)
                XCTAssertEqual(color.resolvedColor(with: traits),
                               OrgTheme.headingColor(for: level).resolvedColor(with: traits))
            }
        }
    }

    func testDefaultCapricaHeadingColorsCycleEveryThreeLevels() {
        let previous = AppConfiguration.shared.current
        defer { AppConfiguration.shared.apply(previous) }
        AppConfiguration.shared.apply(OrgConfiguration())

        for level in 1...16 {
            for appearance in [UIUserInterfaceStyle.dark, .light] {
                let traits = UITraitCollection(userInterfaceStyle: appearance)
                XCTAssertEqual(
                    OrgTheme.headingColor(for: level).resolvedColor(with: traits),
                    OrgTheme.headingColor(for: level + 3).resolvedColor(with: traits)
                )
            }
        }
    }

    func testOledpuccinUsesLatteInLightModeAndOledMochaInDarkMode() {
        let previous = AppConfiguration.shared.current
        defer { AppConfiguration.shared.apply(previous) }
        AppConfiguration.shared.apply(OrgConfiguration(theme: .oledpuccin))

        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)

        XCTAssertEqual(
            OrgTheme.backgroundColor.resolvedColor(with: light),
            UIColor(red: 0xEF / 255, green: 0xF1 / 255, blue: 0xF5 / 255, alpha: 1)
        )
        XCTAssertEqual(
            OrgTheme.backgroundColor.resolvedColor(with: dark),
            UIColor.black
        )
    }

    func testCapricaUsesItsHeadingColorsInLightAndDarkMode() {
        let previous = AppConfiguration.shared.current
        defer { AppConfiguration.shared.apply(previous) }
        AppConfiguration.shared.apply(OrgConfiguration(theme: .caprica))

        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        let expected: [(light: UInt32, dark: UInt32)] = [
            (0xE95389, 0xFF8BC2),
            (0x8A951C, 0xC6D156),
            (0x019FCC, 0x36D8FF)
        ]

        for (index, colors) in expected.enumerated() {
            XCTAssertEqual(
                OrgTheme.headingColor(for: index + 1).resolvedColor(with: light),
                testColor(colors.light)
            )
            XCTAssertEqual(
                OrgTheme.headingColor(for: index + 1).resolvedColor(with: dark),
                testColor(colors.dark)
            )
        }

        for traits in [light, dark] {
            XCTAssertEqual(
                OrgTheme.todoHighlightColor.resolvedColor(with: traits),
                OrgTheme.headingColor(for: 2).resolvedColor(with: traits)
            )
            XCTAssertEqual(
                OrgTheme.inlineCodeColor.resolvedColor(with: traits),
                OrgTheme.headingColor(for: 3).resolvedColor(with: traits)
            )
            XCTAssertEqual(
                OrgTheme.planningKeywordColor.resolvedColor(with: traits),
                UIColor.secondaryLabel.resolvedColor(with: traits)
            )
        }
    }

    private func testColor(_ rgb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }

    func testEmphasisKeepsTheHeadingLevelSize() throws {
        let line = "* Heading with *bold*"
        let styles = OrgHighlighter.styles(inLine: line)
        let emphasis = try XCTUnwrap(styles.first {
            (line as NSString).substring(with: $0.range) == "*bold*"
        })
        let font = try XCTUnwrap(emphasis.attributes[.font] as? UIFont)
        XCTAssertEqual(font.pointSize, UIFont.preferredFont(forTextStyle: .body).pointSize)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    func testDeepHeadingEmphasisPreservesExplicitBoldAndItalic() throws {
        for (markup, bold, italic) in [("*bold*", true, false), ("/italic/", true, true)] {
            let line = "*** Heading with " + markup
            let style = try XCTUnwrap(OrgHighlighter.styles(inLine: line).first {
                (line as NSString).substring(with: $0.range) == markup
            })
            let font = try XCTUnwrap(style.attributes[.font] as? UIFont)
            XCTAssertEqual(font.fontDescriptor.symbolicTraits.contains(.traitBold), bold)
            XCTAssertEqual(font.fontDescriptor.symbolicTraits.contains(.traitItalic), italic)
        }
    }

    /// Pressing Return on a heading creates a line whose content is just the marker;
    /// it must still highlight as a heading before anything is typed after it.
    func testHeadingWithNoTextStillHighlights() {
        XCTAssertFalse(OrgHighlighter.styles(inLine: "* ").isEmpty)
        XCTAssertFalse(OrgHighlighter.styles(inLine: "** ").isEmpty)
        XCTAssertFalse(OrgHighlighter.styles(inLine: "*\n").isEmpty)
    }

    func testNonHeadingsAreUnstyled() {
        for line in ["Plain text\n", "*bold-ish but no space\n", "\n"] {
            XCTAssertTrue(OrgHighlighter.styles(inLine: line).isEmpty, "styled: \(line.debugDescription)")
        }
    }

    func testMetadataLinesAreMutedAndHideTheirSigil() throws {
        for line in [
            "#+STARTUP: overview\n",
            "  #+title: A quiet title\n",
            "#+PROPERTY: header-args :results silent"
        ] {
            let styles = OrgHighlighter.styles(inLine: line)
            let metadata = try XCTUnwrap(styles.first)
            let hiddenSigil = try XCTUnwrap(styles.last)
            let nsLine = line as NSString
            let contentLength = nsLine.length
                - (line.hasSuffix("\n") ? 1 : 0)

            XCTAssertEqual(
                metadata.range,
                NSRange(location: 0, length: contentLength),
                line
            )
            XCTAssertEqual(
                metadata.attributes[.foregroundColor] as? UIColor,
                OrgTheme.blockDelimiterColor,
                line
            )
            XCTAssertEqual(nsLine.substring(with: hiddenSigil.range), "#+", line)
            XCTAssertEqual(hiddenSigil.attributes[.foregroundColor] as? UIColor, .clear, line)
            XCTAssertLessThan(
                (hiddenSigil.attributes[.font] as? UIFont)?.pointSize ?? 1,
                0.1,
                line
            )
        }
    }

    func testMetadataStylingRequiresAnOrgKeywordColon() {
        for line in ["#+ Not metadata", "#+almost", "Text #+TITLE: inline"] {
            XCTAssertTrue(OrgHighlighter.styles(inLine: line).isEmpty, line)
        }
    }

    func testSelectionAnywhereOnMetadataLineRevealsItsSigil() {
        for line in ["#+STARTUP: overview", "  #+TITLE: A title 😀"] {
            for caret in 0...line.utf16.count {
                let styles = OrgHighlighter.styles(
                    inLine: line,
                    selectedRange: NSRange(location: caret, length: 0)
                )
                XCTAssertFalse(styles.contains {
                    ($0.attributes[.foregroundColor] as? UIColor) == .clear
                }, "line: \(line), caret: \(caret)")
            }
        }
    }

    func testMetadataSelectionUsesDocumentOffsetsOnALaterParagraph() {
        let text = "before\n#+STARTUP: overview\nafter\n" as NSString
        let paragraph = text.paragraphRange(for: NSRange(location: 7, length: 0))
        let cache = OrgBlockParser.Cache()

        let revealed = OrgHighlighter.styles(
            forParagraph: paragraph,
            in: text,
            blockStateCache: cache,
            selectedRange: text.range(of: "overview")
        )
        XCTAssertFalse(revealed.contains {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        })

        let hidden = OrgHighlighter.styles(
            forParagraph: paragraph,
            in: text,
            blockStateCache: cache,
            selectedRange: NSRange(location: NSMaxRange(paragraph), length: 0)
        )
        XCTAssertTrue(hidden.contains {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        })
    }

    func testDisablingMarkerHidingKeepsMetadataSigilVisible() {
        var features = OrgFeatures.default
        features.hideEmphasisMarkers = false

        XCTAssertFalse(OrgHighlighter.styles(
            inLine: "#+STARTUP: overview",
            features: features
        ).contains {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        })
    }

    func testTaskKeywordsUseGruvboxLabelColoursAndBodySize() {
        func keywordAttributes(_ line: String) -> [NSAttributedString.Key: Any]? {
            let styles = OrgHighlighter.styles(inLine: line)
            return styles.first { $0.attributes[.orgTaskHighlight] != nil }?.attributes
        }
        let todo = keywordAttributes("* TODO Write it\n")
        XCTAssertEqual(todo?[.foregroundColor] as? UIColor, OrgTheme.todoColor)
        XCTAssertEqual(todo?[.orgTaskHighlight] as? UIColor, OrgTheme.todoHighlightColor)
        XCTAssertEqual(
            (todo?[.font] as? UIFont)?.pointSize,
            OrgTheme.bodyFont.pointSize
        )

        let done = keywordAttributes("** DONE Wrote it\n")
        XCTAssertEqual(done?[.foregroundColor] as? UIColor, OrgTheme.doneColor)
        XCTAssertEqual(done?[.orgTaskHighlight] as? UIColor, OrgTheme.doneHighlightColor)

        XCTAssertNil(keywordAttributes("* TODOs are a trap\n"))
        XCTAssertNil(keywordAttributes("* Nothing here\n"))
    }

    func testTaskChipWaitsForKeywordSeparator() {
        for keyword in ["TODO", "DONE"] {
            for suffix in ["", "\n", "\r\n", "s "] {
                let styles = OrgHighlighter.styles(inLine: "* \(keyword)\(suffix)")
                XCTAssertFalse(styles.contains { $0.attributes[.orgTaskHighlight] != nil })
                XCTAssertFalse(styles.contains { $0.attributes[.kern] != nil })
            }
            for suffix in [" ", "\t", " \n", " Title"] {
                let styles = OrgHighlighter.styles(inLine: "* \(keyword)\(suffix)")
                XCTAssertTrue(styles.contains { $0.attributes[.orgTaskHighlight] != nil })
                XCTAssertEqual(styles.filter { $0.attributes[.kern] != nil }.count, 2)
            }
        }
    }

    func testDoneMutesTheWholeHeadline() throws {
        let style = try XCTUnwrap(OrgHighlighter.styles(
            inLine: "** DONE Finished heading\n"
        ).first)
        XCTAssertEqual(
            style.attributes[.foregroundColor] as? UIColor,
            OrgTheme.doneHeadingColor
        )
    }

    func testTaskChipPreservesWordSizedSpaceOnBothSides() throws {
        for line in ["* TODO Next action\n", "* DONE Previous action\n"] {
            let spacing = OrgHighlighter.styles(inLine: line).filter {
                $0.attributes[.kern] != nil
            }
            XCTAssertEqual(spacing.count, 2)
            XCTAssertEqual(spacing.map { $0.range.location }, [1, 5])
            for style in spacing {
                XCTAssertEqual(
                    style.attributes[.kern] as? CGFloat,
                    OrgTheme.taskHighlightHorizontalPadding
                )
            }
        }
    }

    func testTaskTitleStartsAtTheExistingCaretPosition() throws {
        for keyword in ["TODO", "DONE"] {
            let prefix = "* \(keyword) "
            var positions: [CGFloat] = []
            for suffix in ["", "x"] {
                let string = prefix + suffix
                let text = NSMutableAttributedString(string: string, attributes: OrgTheme.bodyAttributes)
                for style in OrgHighlighter.styles(inLine: string) {
                    text.addAttributes(style.attributes, range: style.range)
                }
                let storage = NSTextContentStorage()
                let manager = NSTextLayoutManager()
                storage.addTextLayoutManager(manager)
                manager.textContainer = NSTextContainer(size: CGSize(width: 500, height: 500))
                storage.textStorage?.setAttributedString(text)
                manager.ensureLayout(for: storage.documentRange)
                let fragment = try XCTUnwrap(manager.textLayoutFragment(for: storage.documentRange.location))
                let line = try XCTUnwrap(fragment.textLineFragments.first)
                positions.append(line.locationForCharacter(at: prefix.utf16.count).x)
            }
            XCTAssertEqual(positions[0], positions[1], accuracy: 0.01, keyword)
        }
    }

    func testTaskBackgroundPaddingDoesNotIncludeKerning() throws {
        for keyword in ["TODO", "DONE"] {
            var rects: [CGRect] = []
            for spacing: CGFloat in [0, OrgTheme.taskHighlightHorizontalPadding] {
                let text = NSMutableAttributedString(
                    string: "* \(keyword) Title",
                    attributes: [.font: OrgTheme.headingFont()]
                )
                let keywordRange = NSRange(location: 2, length: keyword.utf16.count)
                text.addAttribute(.font, value: OrgTheme.taskKeywordFont, range: keywordRange)
                for location in [1, NSMaxRange(keywordRange) - 1] {
                    text.addAttribute(.kern, value: spacing, range: NSRange(location: location, length: 1))
                }
                let storage = NSTextContentStorage()
                let manager = NSTextLayoutManager()
                storage.addTextLayoutManager(manager)
                manager.textContainer = NSTextContainer(size: CGSize(width: 500, height: 500))
                storage.textStorage?.setAttributedString(text)
                manager.ensureLayout(for: storage.documentRange)
                let fragment = try XCTUnwrap(manager.textLayoutFragment(for: storage.documentRange.location))
                let line = try XCTUnwrap(fragment.textLineFragments.first)
                rects.append(TaskTextLayoutFragment.highlightRect(for: keywordRange, in: line))
            }
            XCTAssertEqual(rects[1].width, rects[0].width, accuracy: 0.01)
            XCTAssertEqual(
                rects[1].minX - rects[0].minX,
                OrgTheme.taskHighlightHorizontalPadding,
                accuracy: 0.01
            )
        }
    }

    func testCheckboxMarkerUsesMonospacedFont() throws {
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

    func testNativeCheckboxSymbolsAndPlainTextOptOut() throws {
        for (marker, symbol) in [("[ ]", "square"), ("[X]", "checkmark.square.fill"),
                                 ("[x]", "checkmark.square.fill"), ("[-]", "minus.square")] {
            let line = "- \(marker) Task\n"
            let style = try XCTUnwrap(OrgHighlighter.styles(inLine: line).first {
                $0.attributes[.orgListMarkerSymbol] != nil
            })
            XCTAssertEqual(style.attributes[.orgListMarkerSymbol] as? String, symbol)
            XCTAssertEqual(style.attributes[.foregroundColor] as? UIColor, .clear)
            XCTAssertEqual((line as NSString).substring(with: style.range), marker)
            var features = OrgFeatures.default
            features.nativeCheckboxes = false
            let plain = OrgHighlighter.styles(inLine: line, features: features)
            XCTAssertFalse(plain.contains { $0.attributes[.orgListMarkerSymbol] != nil })
            XCTAssertFalse(plain.contains { ($0.attributes[.foregroundColor] as? UIColor) == .clear })
        }
    }

    func testNativeCheckboxHidesBulletButPreservesNestingIndentation() throws {
        for (line, expectedRange) in [("- [ ] Task", NSRange(location: 0, length: 2)),
                                      ("  + [X] Task", NSRange(location: 2, length: 2)),
                                      ("    - [-] Task", NSRange(location: 4, length: 2))] {
            let hiddenPrefix = try XCTUnwrap(OrgHighlighter.styles(inLine: line).first {
                ($0.attributes[.font] as? UIFont) == OrgTheme.hiddenMarkerFont
            })
            XCTAssertEqual(hiddenPrefix.range, expectedRange)
            XCTAssertEqual(hiddenPrefix.attributes[.foregroundColor] as? UIColor, .clear)
        }
        XCTAssertEqual(OrgHighlighter.styles(inLine: "- Ordinary list item").compactMap {
            $0.attributes[.orgListMarkerSymbol] as? String
        }, ["minus"])
    }

    func testListLabelsAlignAcrossBulletsAndCheckboxStyles() throws {
        for indentation in ["", "  ", "    "] {
            for checkboxStyle in OrgFeatures.CheckboxStyle.allCases {
                var features = OrgFeatures.default
                features.checkboxStyle = checkboxStyle
                var positions: [CGFloat] = []
                for prefix in ["- ", "+ ", "- [ ] ", "+ [X] ", "- [-] "] {
                    let source = indentation + prefix + "Label"
                    let text = NSMutableAttributedString(string: source, attributes: OrgTheme.bodyAttributes)
                    for style in OrgHighlighter.styles(inLine: source, features: features) {
                        text.addAttributes(style.attributes, range: style.range)
                    }
                    let storage = NSTextContentStorage()
                    let manager = NSTextLayoutManager()
                    storage.addTextLayoutManager(manager)
                    manager.textContainer = NSTextContainer(size: CGSize(width: 500, height: 500))
                    storage.textStorage?.setAttributedString(text)
                    manager.ensureLayout(for: storage.documentRange)
                    let fragment = try XCTUnwrap(manager.textLayoutFragment(for: storage.documentRange.location))
                    let line = try XCTUnwrap(fragment.textLineFragments.first)
                    positions.append(line.locationForCharacter(at: (source as NSString).range(of: "Label").location).x)
                    XCTAssertEqual(text.string, source)
                }
                for position in positions.dropFirst() {
                    XCTAssertEqual(position, positions[0], accuracy: 0.05)
                }
            }
        }
        XCTAssertNil(OrgEditing.listBulletRange(inLine: "* Heading"))
    }

    func testConfiguredCheckboxStylesRenderAllStates() throws {
        let cases: [(OrgFeatures.CheckboxStyle, [String])] = [
            (.squareFilled, ["square", "checkmark.square.fill", "minus.square"]),
            (.square, ["square", "checkmark.square", "minus.square"]),
            (.circleFilled, ["circle", "checkmark.circle.fill", "minus.circle"]),
            (.circle, ["circle", "checkmark.circle", "minus.circle"])
        ]
        for (style, symbols) in cases {
            var features = OrgFeatures.default
            features.checkboxStyle = style
            for (marker, symbol) in zip(["[ ]", "[X]", "[-]"], symbols) {
                let rendered = try XCTUnwrap(OrgHighlighter.styles(inLine: "- \(marker) Task", features: features).first {
                    $0.attributes[.orgListMarkerSymbol] != nil
                })
                XCTAssertEqual(rendered.attributes[.orgListMarkerSymbol] as? String, symbol)
                XCTAssertNotNil(UIImage(systemName: symbol))
            }
        }
    }

    func testCheckboxLookalikesKeepTheirText() {
        for line in ["[ ] Not a list\n", "Text [X] inline\n", "- [X]touching text\n"] {
            let bracket = (line as NSString).range(of: "[").location
            XCTAssertFalse(OrgHighlighter.styles(inLine: line).contains {
                NSLocationInRange(bracket, $0.range)
                    && ($0.attributes[.foregroundColor] as? UIColor) == .clear
            })
        }
    }

    func testEveryOrgEmphasisKindStylesItsMarkedText() throws {
        let cases: [(line: String, attribute: NSAttributedString.Key)] = [
            ("*bold*", .font),
            ("/italic/", .font),
            ("_underlined_", .underlineStyle),
            ("=verbatim=", .font),
            ("~code~", .font),
            ("+strike-through+", .strikethroughStyle)
        ]

        for testCase in cases {
            let contentStyle = try XCTUnwrap(
                OrgHighlighter.styles(inLine: testCase.line).first {
                    $0.attributes[testCase.attribute] != nil
                        && ($0.attributes[.foregroundColor] as? UIColor) != .clear
                }
            )
            XCTAssertEqual(
                (testCase.line as NSString).substring(with: contentStyle.range),
                testCase.line,
                testCase.line
            )
        }

        let boldFont = try XCTUnwrap(
            OrgHighlighter.styles(inLine: "*bold*").first?.attributes[.font] as? UIFont
        )
        XCTAssertTrue(boldFont.fontDescriptor.symbolicTraits.contains(.traitBold))

        let italicFont = try XCTUnwrap(
            OrgHighlighter.styles(inLine: "/italic/").first?.attributes[.font] as? UIFont
        )
        XCTAssertTrue(italicFont.fontDescriptor.symbolicTraits.contains(.traitItalic))

        for line in ["=verbatim=", "~code~"] {
            let attributes = try XCTUnwrap(OrgHighlighter.styles(inLine: line).first?.attributes)
            let font = try XCTUnwrap(attributes[.font] as? UIFont)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace), line)
            XCTAssertEqual(attributes[.foregroundColor] as? UIColor, OrgTheme.inlineCodeColor)
        }

        let verbatim = try XCTUnwrap(OrgHighlighter.styles(inLine: "=verbatim=").first)
        XCTAssertEqual(
            verbatim.attributes[.backgroundColor] as? UIColor,
            OrgTheme.verbatimBackgroundColor
        )
        XCTAssertNil(OrgHighlighter.styles(inLine: "~code~").first?.attributes[.backgroundColor])
    }

    func testEmphasisUsesOrgBoundaryRules() {
        XCTAssertFalse(OrgHighlighter.styles(inLine: "(*bold*), and /italic/.").isEmpty)

        for line in [
            "word*bold*",
            "before * bold*",
            "before *bold *",
            "before *bold*x"
        ] {
            XCTAssertTrue(
                OrgHighlighter.styles(inLine: line).isEmpty,
                "styled: \(line.debugDescription)"
            )
        }
    }

    func testTableRulesAreNotStrikeThroughAndEmphasisDoesNotCrossCells() {
        for line in ["+---+", "|---+---|", " | *left|right* |"] {
            XCTAssertTrue(OrgHighlighter.styles(inLine: line).isEmpty, line)
        }
        XCTAssertFalse(OrgHighlighter.styles(inLine: "| *bold* | plain |").isEmpty)
    }

    func testHeadingStarsAreNotEmphasisButMarkupInAHeadingIs() {
        let line = "** Heading with *bold*"
        let styles = OrgHighlighter.styles(inLine: line)
        let hiddenRanges = styles.filter {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        }.map(\.range)

        XCTAssertEqual(hiddenRanges, [
            NSRange(location: 16, length: 1),
            NSRange(location: 21, length: 1)
        ])
        XCTAssertEqual(styles.first?.range, NSRange(location: 0, length: 22))
    }

    func testEmphasisMarkersHideByDefaultAndCanBeDisabled() {
        func hiddenMarkerRanges(
            features: OrgFeatures = .default,
            selection: NSRange? = nil
        ) -> [NSRange] {
            OrgHighlighter.styles(
                inLine: "*bold* ",
                features: features,
                selectedRange: selection
            ).filter {
                ($0.attributes[.foregroundColor] as? UIColor) == .clear
            }.map(\.range)
        }

        XCTAssertTrue(OrgFeatures.default.hideEmphasisMarkers)
        XCTAssertEqual(hiddenMarkerRanges(), [
            NSRange(location: 0, length: 1),
            NSRange(location: 5, length: 1)
        ])

        var features = OrgFeatures.default
        features.hideEmphasisMarkers = false
        XCTAssertTrue(hiddenMarkerRanges(features: features).isEmpty)
    }

    func testSelectionRevealsMarkersUntilTheCaretMovesPastFollowingSpace() {
        func markersAreHidden(at caret: Int) -> Bool {
            OrgHighlighter.styles(
                inLine: "*bold* ",
                selectedRange: NSRange(location: caret, length: 0)
            ).contains {
                ($0.attributes[.foregroundColor] as? UIColor) == .clear
            }
        }

        for caret in 0...6 {
            XCTAssertFalse(markersAreHidden(at: caret), "caret: \(caret)")
        }
        XCTAssertTrue(markersAreHidden(at: 7), "the space separates the caret from markup")
    }

    func testSelectionUsesDocumentOffsetsWhenStylingALaterParagraph() {
        let text = "before\n*bold* \n" as NSString
        let paragraph = text.paragraphRange(for: NSRange(location: 7, length: 0))

        let revealed = OrgHighlighter.styles(
            forParagraph: paragraph,
            in: text,
            blockStateCache: OrgBlockParser.Cache(),
            selectedRange: NSRange(location: 13, length: 0)
        )
        XCTAssertFalse(revealed.contains {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        })

        let hidden = OrgHighlighter.styles(
            forParagraph: paragraph,
            in: text,
            blockStateCache: OrgBlockParser.Cache(),
            selectedRange: NSRange(location: 14, length: 0)
        )
        XCTAssertTrue(hidden.contains {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        })
    }

    func testVerbatimAndCodeDoNotProcessInnerOrgSyntax() {
        for line in ["=literal *stars*=", "~literal /slashes/~"] {
            let contentFontStyles = OrgHighlighter.styles(inLine: line).filter {
                let font = $0.attributes[.font] as? UIFont
                return font?.pointSize ?? 0 > 0.1
            }
            XCTAssertEqual(contentFontStyles.count, 1, line)
            XCTAssertTrue(
                (contentFontStyles.first?.attributes[.font] as? UIFont)?
                    .fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true,
                line
            )
        }
    }

    func testNestedEmphasisCombinesFacesAndHandlesBothMarkerPairs() throws {
        let line = "/This is *bold and italic*/"
        let styles = OrgHighlighter.styles(inLine: line)
        let fontStyles = styles.filter {
            ($0.attributes[.font] as? UIFont)?.pointSize ?? 0 > 0.1
        }

        XCTAssertEqual(fontStyles.count, 2)
        let innerStyle = try XCTUnwrap(fontStyles.first {
            (line as NSString).substring(with: $0.range) == "*bold and italic*"
        })
        let innerFont = try XCTUnwrap(innerStyle.attributes[.font] as? UIFont)
        XCTAssertTrue(innerFont.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertTrue(innerFont.fontDescriptor.symbolicTraits.contains(.traitItalic))

        XCTAssertEqual(styles.filter {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        }.map(\.range), [
            NSRange(location: 0, length: 1),
            NSRange(location: 26, length: 1),
            NSRange(location: 9, length: 1),
            NSRange(location: 25, length: 1)
        ])

        XCTAssertFalse(OrgHighlighter.styles(
            inLine: line,
            selectedRange: NSRange(location: 15, length: 0)
        ).contains {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        })
    }

    func testQuoteBodiesStyleEmphasisButSourceBodiesRemainLiteral() {
        let quote = "#+begin_quote\n*bold*\n#+end_quote\n" as NSString
        let quoteLines = paragraphRanges(in: quote)
        XCTAssertFalse(OrgHighlighter.styles(
            forParagraph: quoteLines[1],
            in: quote,
            blockStateCache: OrgBlockParser.Cache()
        ).isEmpty)

        let source = "#+begin_src\n*bold*\n#+end_src\n" as NSString
        let sourceLines = paragraphRanges(in: source)
        let sourceStyles = OrgHighlighter.styles(
            forParagraph: sourceLines[1],
            in: source,
            blockStateCache: OrgBlockParser.Cache()
        )
        XCTAssertEqual(sourceStyles.count, 1)
        XCTAssertEqual(sourceStyles.first?.range, NSRange(location: 0, length: 7))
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
        XCTAssertEqual(paragraph.firstLineHeadIndent, 0)
        XCTAssertEqual(paragraph.headIndent, 0)
        XCTAssertEqual(
            body.attributes[.orgSourceBlockBackground] as? UIColor,
            OrgTheme.sourceBlockBackgroundColor
        )
        XCTAssertNil(body.attributes[.backgroundColor])
        XCTAssertEqual(
            body.attributes[.foregroundColor] as? UIColor,
            OrgTheme.sourceBlockTextColor
        )
        for line in [lines[0], lines[2]] {
            let delimiter = try XCTUnwrap(OrgHighlighter.styles(
                forParagraph: line,
                in: text,
                blockStateCache: cache
            ).first)
            XCTAssertEqual(
                delimiter.attributes[.orgSourceBlockBackground] as? UIColor,
                OrgTheme.sourceBlockBackgroundColor
            )
            XCTAssertNil(delimiter.attributes[.backgroundColor])
        }
    }

    func testBlockDelimiterPrefixIsVisibleWhileItsLineIsSelected() {
        let text = "before\n#+begin_src swift\ncode\n#+end_src\n" as NSString
        let lines = paragraphRanges(in: text)
        let cache = OrgBlockParser.Cache()

        let selected = OrgHighlighter.styles(
            forParagraph: lines[1],
            in: text,
            blockStateCache: cache,
            selectedRange: NSRange(location: lines[1].location + 14, length: 0)
        )
        XCTAssertFalse(selected.contains {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        })

        let unselected = OrgHighlighter.styles(
            forParagraph: lines[1],
            in: text,
            blockStateCache: cache,
            selectedRange: NSRange(location: lines[2].location, length: 0)
        )
        XCTAssertTrue(unselected.contains {
            ($0.attributes[.foregroundColor] as? UIColor) == .clear
        })
    }

    func testSourceParagraphDoesNotUseTheViewportWrappingIndent() throws {
        let text = "#+begin_src\na long source line\n#+end_src\n" as NSString
        let source = try XCTUnwrap(OrgHighlighter.styles(
            forParagraph: paragraphRanges(in: text)[1],
            in: text,
            blockStateCache: OrgBlockParser.Cache()
        ).first)
        let style = try XCTUnwrap(source.attributes[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(style.tailIndent, 0)
    }

    func testQuoteBlockUsesSourceBackgroundAndHidesDelimiterPrefixes() throws {
        let text = "  #+BEGIN_QUOTE\nA quoted line.\n  #+END_QUOTE\n" as NSString
        let lines = paragraphRanges(in: text)
        let cache = OrgBlockParser.Cache()

        for line in lines {
            let styles = OrgHighlighter.styles(
                forParagraph: line, in: text, blockStateCache: cache
            )
            XCTAssertTrue(styles.contains {
                ($0.attributes[.orgSourceBlockBackground] as? UIColor)
                    == OrgTheme.sourceBlockBackgroundColor
            })
        }
        for line in [lines[0], lines[2]] {
            XCTAssertTrue(OrgHighlighter.styles(
                forParagraph: line, in: text, blockStateCache: cache
            ).contains {
                ($0.attributes[.foregroundColor] as? UIColor) == .clear
            })
        }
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
            OrgTheme.headingColor(for: 1)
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
        XCTAssertFalse(OrgBlockParser.editImpact(
            in: complete,
            replacing: NSRange(location: 13, length: 0),
            with: "x"
        ).structureChanged)
        XCTAssertTrue(OrgBlockParser.editImpact(
            in: complete,
            replacing: NSRange(location: 17, length: 0),
            with: "\n"
        ).structureChanged)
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

    /// Color gives headings prominence without changing their layout metrics.
    func testHeadingKeepsBodyFontLayoutMetrics() throws {
        func headlineWidth(styled: Bool) throws -> CGFloat {
            let stack = Stack(text: "* Heading line\n", styled: styled)
            stack.layoutManager.ensureLayout(for: stack.contentStorage.documentRange)
            let fragment = try XCTUnwrap(stack.fragment(atUTF16Offset: 0))
            return try XCTUnwrap(fragment.textLineFragments.first).typographicBounds.width
        }

        XCTAssertEqual(
            try headlineWidth(styled: true), try headlineWidth(styled: false),
            accuracy: 0.01
        )
    }

    func testWideContainerWrapsProseButKeepsSourceOnOneLine() throws {
        let prose = String(repeating: "ordinary words ", count: 30)
        let source = String(repeating: "0123456789", count: 40)
        let text = "\(prose)\n#+begin_src text\n\(source)\n#+end_src\n"
        let stack = Stack(
            text: text,
            sourceScrolling: true
        )
        stack.layoutManager.ensureLayout(for: stack.contentStorage.documentRange)

        let proseFragment = try XCTUnwrap(stack.fragment(atUTF16Offset: 0))
        let sourceOffset = (text as NSString).range(of: source).location
        let sourceFragment = try XCTUnwrap(stack.fragment(atUTF16Offset: sourceOffset))
        XCTAssertGreaterThan(proseFragment.textLineFragments.count, 1)
        XCTAssertEqual(sourceFragment.textLineFragments.count, 1)
        XCTAssertGreaterThan(stack.layoutManager.usageBoundsForTextContainer.width, 280)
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

    func testSourceOffsetMovesTextInsideAFixedRenderingSurface() throws {
        let code = String(repeating: "0123456789", count: 60)
        let text = "Prose\n#+begin_src\n\(code)\n#+end_src\n"
        let stack = Stack(text: text, sourceScrolling: true)
        let container = try XCTUnwrap(stack.layoutManager.textContainer as? OrgTextContainer)
        let sourceOffset = container.sourceOffset
        container.sourceOffset = { location in
            sourceOffset?(location).map { _ in 140 }
        }
        stack.layoutManager.ensureLayout(for: stack.contentStorage.documentRange)
        let source = try XCTUnwrap(stack.fragment(atUTF16Offset: (text as NSString).range(of: code).location))
        XCTAssertEqual(source.layoutFragmentFrame.minX, container.lineFragmentPadding - 140, accuracy: 0.1)
        XCTAssertEqual(source.renderingSurfaceBounds.width, 320, accuracy: 0.1)
        XCTAssertEqual(source.renderingSurfaceBounds.minX + source.layoutFragmentFrame.minX, 0, accuracy: 0.1)
        let prose = try XCTUnwrap(stack.fragment(atUTF16Offset: 0))
        XCTAssertEqual(prose.layoutFragmentFrame.minX, container.lineFragmentPadding, accuracy: 0.1)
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
    private final class Stack: NSObject, @preconcurrency NSTextContentStorageDelegate, @preconcurrency NSTextLayoutManagerDelegate {
        let contentStorage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        private(set) var builtParagraphs = 0
        private(set) var styledParagraphs = 0
        private let blockStateCache = OrgBlockParser.Cache()

        private let styled: Bool

        init(
            text: String,
            styled: Bool = true,
            sourceScrolling: Bool = false
        ) {
            self.styled = styled
            super.init()
            contentStorage.delegate = self
            contentStorage.addTextLayoutManager(layoutManager)
            if sourceScrolling {
                layoutManager.delegate = self
                let container = OrgTextContainer(size: CGSize(
                    width: OrgTextContainer.sourceWidth, height: CGFloat.greatestFiniteMagnitude
                ))
                container.viewportWidth = 320
                container.sourceOffset = { [weak self] location in
                    guard let self, let string = contentStorage.textStorage?.mutableString,
                          location < string.length else { return nil }
                    let range = string.paragraphRange(for: NSRange(location: location, length: 0))
                    if case .sourceBody = OrgBlockParser.paragraph(
                        for: range, in: string, cache: blockStateCache
                    ) { return 0 }
                    return nil
                }
                layoutManager.textContainer = container
                // Simulate UITextView updating its container during layout.
                container.size = CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
            } else {
                layoutManager.textContainer = NSTextContainer(
                    size: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
                )
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.preferredFont(forTextStyle: .body),
                .foregroundColor: UIColor.label
            ]
            contentStorage.textStorage?.setAttributedString(
                NSAttributedString(string: text, attributes: attributes)
            )
        }

        func resetCount() {
            builtParagraphs = 0
            styledParagraphs = 0
        }

        func textLayoutManager(
            _ textLayoutManager: NSTextLayoutManager,
            textLayoutFragmentFor location: any NSTextLocation,
            in textElement: NSTextElement
        ) -> NSTextLayoutFragment {
            let fragment = TaskTextLayoutFragment(textElement: textElement, range: nil)
            if let paragraph = textElement as? NSTextParagraph,
               paragraph.attributedString.length > 0,
               let color = paragraph.attributedString.attribute(
                .orgSourceBlockBackground, at: 0, effectiveRange: nil
               ) as? UIColor {
                fragment.sourceBlockBackground = color
                fragment.sourceBlockWidth = 320
            }
            return fragment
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
