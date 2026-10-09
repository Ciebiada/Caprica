import XCTest
import Foundation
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
