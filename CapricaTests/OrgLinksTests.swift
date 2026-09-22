import XCTest
import UIKit
@testable import Caprica

@MainActor
final class OrgLinksTests: XCTestCase {
    func testLinksPreserveUTF16RangesAndDescriptions() {
        let text = "😀 [[Link]] and [[Other][Display text]]"
        let links = OrgLinks.links(in: text)
        XCTAssertEqual(links.map(\.destination), ["Link", "Other"])
        XCTAssertEqual(links.map { (text as NSString).substring(with: $0.labelRange) }, ["Link", "Display text"])
        XCTAssertEqual(links.first?.range.location, 3)
    }

    func testExplicitTargetWinsOverEarlierHeadingAndLandsBeforeBrackets() {
        let text = "[[Link]]\n** Link\n😀 prose <<Link>> end\n" as NSString
        XCTAssertEqual(OrgLinks.destination(for: "Link", in: text, cache: .init()), text.range(of: "<<Link>>").location)
    }

    func testHeadingFallbackIgnoresTaskPriorityTagsAndCase() {
        let text = "#+TODO: WAIT | FINISHED\n[[link]]\n** WAIT [#A] Link :one:two:\n" as NSString
        XCTAssertEqual(OrgLinks.destination(for: "link", in: text, cache: .init()), text.range(of: "** WAIT").location)
        XCTAssertNil(OrgLinks.destination(for: "missing", in: text, cache: .init()))
    }

    func testLiteralSyntaxIsNeitherALinkNorATarget() {
        XCTAssertTrue(OrgLinks.links(in: "=[[Link]]= ~[[Link][label]]~").isEmpty)
        XCTAssertTrue(OrgLinks.targets(in: "=<<Link>>= ~<<Link>>~ <<<Link>>> [[Other][<<Link>>]]").isEmpty)
        let text = "#+BEGIN_SRC text\n<<Link>>\n* Link\n#+END_SRC\n# <<Link>>\n** Link\n" as NSString
        XCTAssertEqual(OrgLinks.destination(for: "Link", in: text, cache: .init()), text.range(of: "** Link").location)
    }

    func testTargetTreatmentPersistsWhenMarkersAreVisible() {
        let text = "<<Link>>"
        for hideMarkers in [true, false] {
            var features = OrgFeatures.default
            features.hideEmphasisMarkers = hideMarkers
            for selection: NSRange? in [nil, NSRange(location: 4, length: 0)] {
                let styled = NSMutableAttributedString(string: text, attributes: OrgTheme.bodyAttributes)
                let styles = OrgHighlighter.styles(
                    inLine: text, features: features, selectedRange: selection
                )
                for style in styles { styled.addAttributes(style.attributes, range: style.range) }
                XCTAssertTrue(styles.contains { $0.attributes[.orgTargetSymbol] != nil })
                XCTAssertNotNil(styled.attribute(.orgTaskHighlight, at: 2, effectiveRange: nil))
                for location in [0, 1, 6, 7] {
                    XCTAssertEqual(
                        styled.attribute(.foregroundColor, at: location, effectiveRange: nil) as? UIColor == .clear,
                        hideMarkers && selection == nil
                    )
                }
            }
        }
    }

    func testDescribedLinkUnderlinesLabelAndHidesSyntax() {
        let text = "[[Link][Display text]]"
        let styled = NSMutableAttributedString(string: text, attributes: OrgTheme.bodyAttributes)
        for style in OrgHighlighter.styles(inLine: text) {
            styled.addAttributes(style.attributes, range: style.range)
        }
        XCTAssertEqual(styled.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, .clear)
        XCTAssertNotEqual(styled.attribute(.foregroundColor, at: 8, effectiveRange: nil) as? UIColor, .clear)
        XCTAssertEqual(styled.attribute(.underlineStyle, at: 8, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)
    }

    func testTargetMarkersUseTheSameSelectionBoundariesAsEmphasis() {
        for markup in ["*Link*", "/Link/", "<<Link>>"] {
            let text = "before\n\n\(markup) after\n" as NSString
            let start = text.range(of: markup).location
            let end = start + markup.utf16.count
            let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
            for caret in [0, start - 1] + Array(start...end) + [end + 1] {
                let styles = OrgHighlighter.styles(
                    forParagraph: paragraph, in: text, blockStateCache: .init(),
                    selectedRange: NSRange(location: caret, length: 0)
                )
                let hidden = styles.contains { $0.attributes[.foregroundColor] as? UIColor == .clear }
                XCTAssertEqual(hidden, caret < start || caret > end, "\(markup), caret \(caret)")
            }
        }
    }


    func testFollowingVisibleHeadingPreservesItsFold() throws {
        let text = "* Link\nbody\n** Child\nchild body\n" as NSString
        let cache = OrgBlockParser.Cache()
        let folds = OrgFolding.State()
        let heading = try XCTUnwrap(folds.heading(at: 0, in: text, blockStateCache: cache))
        folds.collapse(heading)
        _ = folds.refresh(in: text, blockStateCache: cache)
        folds.revealLinkDestination(at: 0, in: text, blockStateCache: cache)
        _ = folds.refresh(in: text, blockStateCache: cache)
        XCTAssertEqual(folds.visibility(of: heading), .folded)
        XCTAssertTrue(folds.isHidden(text.range(of: "body").location))
    }

    func testFollowingHiddenHeadingRevealsHeadlineButKeepsBodyFolded() throws {
        let text = "#+STARTUP: overview\n* Parent\nparent body\n** Link\nbody\n** Sibling\nsibling body\n" as NSString
        let cache = OrgBlockParser.Cache()
        let folds = OrgFolding.State()
        folds.applyInitialVisibility(in: text, blockStateCache: cache)
        _ = folds.refresh(in: text, blockStateCache: cache)
        let location = text.range(of: "** Link").location
        let heading = try XCTUnwrap(folds.heading(at: location, in: text, blockStateCache: cache))
        XCTAssertTrue(folds.isHidden(location))
        folds.revealLinkDestination(at: location, in: text, blockStateCache: cache)
        _ = folds.refresh(in: text, blockStateCache: cache)
        XCTAssertFalse(folds.isHidden(location))
        XCTAssertEqual(folds.visibility(of: heading), .folded)
        XCTAssertTrue(folds.isHidden(heading.contentRange.location))
        XCTAssertTrue(folds.isHidden(text.range(of: "sibling body").location))
    }

    func testFoldedDestinationCanBeRevealedAtExactTarget() {
        let text = "#+STARTUP: overview\n* Parent\n** Child\n<<Link>>\n" as NSString
        let cache = OrgBlockParser.Cache()
        let folds = OrgFolding.State()
        folds.applyInitialVisibility(in: text, blockStateCache: cache)
        _ = folds.refresh(in: text, blockStateCache: cache)
        let location = OrgLinks.destination(for: "Link", in: text, cache: cache)!
        XCTAssertTrue(folds.isHidden(location))
        folds.revealLinkDestination(at: location, in: text, blockStateCache: cache)
        _ = folds.refresh(in: text, blockStateCache: cache)
        XCTAssertFalse(folds.isHidden(location))
    }
}
