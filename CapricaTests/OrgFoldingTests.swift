import XCTest
import UIKit
@testable import Caprica

@MainActor
final class OrgFoldingTests: XCTestCase {
    func testHeadingOwnsBodyAndDeeperHeadingsButStopsAtAPeer() throws {
        let text = "* Parent\nBody\n** Child\nChild body\n* Peer\nPeer body" as NSString
        let heading = try XCTUnwrap(OrgFolding.heading(
            at: 0,
            in: text,
            blockStateCache: OrgBlockParser.Cache()
        ))

        XCTAssertEqual(text.substring(with: heading.markerRange), "*")
        XCTAssertEqual(text.substring(with: heading.headlineRange), "* Parent")
        XCTAssertEqual(
            text.substring(with: heading.contentRange),
            "Body\n** Child\nChild body\n"
        )
    }

    func testLeafAndWhitespaceOnlyHeadingsAreNotFoldable() {
        for text in ["* Leaf", "* Empty\n", "* Empty\n  \n* Peer"] {
            XCTAssertNil(OrgFolding.heading(
                at: 0,
                in: text as NSString,
                blockStateCache: OrgBlockParser.Cache()
            ), text)
        }
    }

    func testDeeperHeadingCountsAsContent() throws {
        let text = "* Parent\n** Child" as NSString
        let heading = try XCTUnwrap(OrgFolding.heading(
            at: 0,
            in: text,
            blockStateCache: OrgBlockParser.Cache()
        ))
        XCTAssertEqual(text.substring(with: heading.contentRange), "** Child")
    }

    func testStarsInsideSourceBlocksAreNotHeadings() {
        let text = "#+begin_src\n* Not a heading\n#+end_src\n" as NSString
        let line = text.lineRange(for: NSRange(location: 12, length: 0))
        XCTAssertNil(OrgFolding.heading(
            at: line,
            in: text,
            blockStateCache: OrgBlockParser.Cache()
        ))
    }

    func testFoldingMovesOnlyASelectionThatWouldBecomeHidden() throws {
        let text = "* Heading\nBody\n* Peer" as NSString
        let heading = try XCTUnwrap(OrgFolding.heading(
            at: 0,
            in: text,
            blockStateCache: OrgBlockParser.Cache()
        ))
        let headlineEnd = NSMaxRange(heading.headlineRange)

        XCTAssertEqual(
            OrgFolding.selectionAfterFolding(
                NSRange(location: 12, length: 0),
                heading: heading
            ),
            NSRange(location: headlineEnd, length: 0)
        )
        XCTAssertEqual(
            OrgFolding.selectionAfterFolding(
                NSRange(location: 2, length: 3),
                heading: heading
            ),
            NSRange(location: 2, length: 3),
            "a selection on the visible headline should be preserved"
        )
        XCTAssertEqual(
            OrgFolding.selectionAfterFolding(
                NSRange(location: NSMaxRange(heading.contentRange), length: 0),
                heading: heading
            ),
            NSRange(location: NSMaxRange(heading.contentRange), length: 0),
            "a caret at the following peer should be preserved"
        )

        let finalHeadingText = "* Heading\nBody" as NSString
        let finalHeading = try XCTUnwrap(OrgFolding.heading(
            at: 0,
            in: finalHeadingText,
            blockStateCache: OrgBlockParser.Cache()
        ))
        XCTAssertEqual(
            OrgFolding.selectionAfterFolding(
                NSRange(location: finalHeadingText.length, length: 0),
                heading: finalHeading
            ),
            NSRange(location: NSMaxRange(finalHeading.headlineRange), length: 0),
            "a caret at the end of the final content line should move"
        )
    }

    func testFoldStateFollowsAHeadingWhenAnEarlierEditMovesIt() throws {
        let original = "Before\n* Heading\nBody" as NSString
        let cache = OrgBlockParser.Cache()
        let heading = try XCTUnwrap(OrgFolding.heading(
            at: original.lineRange(for: NSRange(location: 7, length: 0)),
            in: original,
            blockStateCache: cache
        ))
        let state = OrgFolding.State()
        state.collapse(heading)
        _ = state.refresh(in: original, blockStateCache: cache)

        state.prepareForEdit(
            replacing: NSRange(location: 0, length: 0),
            with: "X"
        )
        let edited = "XBefore\n* Heading\nBody" as NSString
        cache.reset()
        _ = state.refresh(in: edited, blockStateCache: cache)

        let movedHeading = try XCTUnwrap(state.visibleCollapsedHeadings(
            in: edited,
            blockStateCache: cache
        ).first)
        XCTAssertEqual(movedHeading.lineRange.location, heading.lineRange.location + 1)
        XCTAssertTrue(state.isHidden(movedHeading.contentRange.location))
    }

    func testFoldStateClampsSelectionsOutOfCollapsedContent() throws {
        let text = "* Heading\nBody\n* Peer" as NSString
        let cache = OrgBlockParser.Cache()
        let heading = try XCTUnwrap(OrgFolding.heading(
            at: 0,
            in: text,
            blockStateCache: cache
        ))
        let state = OrgFolding.State()
        state.collapse(heading)
        _ = state.refresh(in: text, blockStateCache: cache)

        XCTAssertEqual(
            state.selectionOutsideCollapsedContent(
                NSRange(location: heading.contentRange.location, length: 0),
                in: text,
                blockStateCache: cache
            ),
            NSRange(location: NSMaxRange(heading.headlineRange), length: 0)
        )
        let peerStart = NSMaxRange(heading.contentRange)
        XCTAssertEqual(
            state.selectionOutsideCollapsedContent(
                NSRange(location: peerStart, length: 0),
                in: text,
                blockStateCache: cache
            ),
            NSRange(location: peerStart, length: 0)
        )
    }

    func testVisibleFoldableHeadingsExcludeHeadingsHiddenByAParentFold() throws {
        let text = "* Parent\n** Child\nChild body" as NSString
        let cache = OrgBlockParser.Cache()
        let state = OrgFolding.State()
        let parent = try XCTUnwrap(OrgFolding.heading(
            at: 0,
            in: text,
            blockStateCache: cache
        ))

        XCTAssertEqual(
            state.visibleFoldableHeadings(in: text, blockStateCache: cache).count,
            2
        )
        state.collapse(parent)
        _ = state.refresh(in: text, blockStateCache: cache)

        XCTAssertEqual(
            state.visibleFoldableHeadings(in: text, blockStateCache: cache),
            [parent]
        )
    }

    func testHeadingCyclesThroughFoldedChildrenAndSubtree() throws {
        let text = """
        * Parent
        Parent body
        ** First
        First body
        *** Grandchild
        Grandchild body
        ** Leaf
        * Peer
        """ as NSString
        let cache = OrgBlockParser.Cache()
        let state = OrgFolding.State()
        let parent = try XCTUnwrap(OrgFolding.heading(
            at: 0,
            in: text,
            blockStateCache: cache
        ))
        let parentBody = text.range(of: "Parent body").location
        let firstHeading = text.range(of: "** First").location
        let firstBody = text.range(of: "First body").location
        let grandchildHeading = text.range(of: "*** Grandchild").location
        let leafHeading = text.range(of: "** Leaf").location

        XCTAssertEqual(state.visibility(of: parent), .subtree)

        XCTAssertEqual(
            state.cycle(parent, in: text, blockStateCache: cache),
            .folded
        )
        _ = state.refresh(in: text, blockStateCache: cache)
        XCTAssertTrue(state.isHidden(parentBody))
        XCTAssertTrue(state.isHidden(firstHeading))

        XCTAssertEqual(
            state.cycle(parent, in: text, blockStateCache: cache),
            .children
        )
        _ = state.refresh(in: text, blockStateCache: cache)
        XCTAssertFalse(state.isHidden(parentBody), "the current entry stays visible")
        XCTAssertFalse(state.isHidden(firstHeading), "direct child headlines are visible")
        XCTAssertTrue(state.isHidden(firstBody), "direct child bodies stay folded")
        XCTAssertTrue(state.isHidden(grandchildHeading), "deeper headings stay folded")
        XCTAssertFalse(state.isHidden(leafHeading), "leaf children are still visible")

        XCTAssertEqual(
            state.cycle(parent, in: text, blockStateCache: cache),
            .subtree
        )
        _ = state.refresh(in: text, blockStateCache: cache)
        for location in [parentBody, firstHeading, firstBody, grandchildHeading, leafHeading] {
            XCTAssertFalse(state.isHidden(location))
        }
    }

    func testHeadingWithoutChildrenSkipsChildrenState() throws {
        let text = "* Heading\nBody" as NSString
        let cache = OrgBlockParser.Cache()
        let state = OrgFolding.State()
        let heading = try XCTUnwrap(OrgFolding.heading(
            at: 0,
            in: text,
            blockStateCache: cache
        ))

        XCTAssertEqual(
            state.cycle(heading, in: text, blockStateCache: cache),
            .folded
        )
        _ = state.refresh(in: text, blockStateCache: cache)
        XCTAssertEqual(
            state.cycle(heading, in: text, blockStateCache: cache),
            .subtree
        )
    }

    func testChildCanCycleInsideAParentsChildrenView() throws {
        let text = """
        * Parent
        ** Child
        Child body
        *** Grandchild
        Grandchild body
        ** Sibling
        Sibling body
        """ as NSString
        let cache = OrgBlockParser.Cache()
        let state = OrgFolding.State()
        let parent = try XCTUnwrap(OrgFolding.heading(
            at: 0,
            in: text,
            blockStateCache: cache
        ))

        _ = state.cycle(parent, in: text, blockStateCache: cache)
        _ = state.refresh(in: text, blockStateCache: cache)
        _ = state.cycle(parent, in: text, blockStateCache: cache)
        _ = state.refresh(in: text, blockStateCache: cache)

        let childLocation = text.range(of: "** Child").location
        let child = try XCTUnwrap(state.heading(
            at: childLocation,
            in: text,
            blockStateCache: cache
        ))
        XCTAssertEqual(state.visibility(of: child), .folded)
        XCTAssertEqual(
            state.cycle(child, in: text, blockStateCache: cache),
            .children
        )
        _ = state.refresh(in: text, blockStateCache: cache)

        XCTAssertEqual(state.visibility(of: child), .children)
        XCTAssertFalse(state.isHidden(text.range(of: "Child body").location))
        XCTAssertFalse(state.isHidden(text.range(of: "*** Grandchild").location))
        XCTAssertTrue(state.isHidden(text.range(of: "Grandchild body").location))
        XCTAssertTrue(state.isHidden(text.range(of: "Sibling body").location))
    }

    func testFoldedParagraphStyleIsInvisibleAndNearZeroHeight() throws {
        let styles = OrgHighlighter.styles(
            forParagraph: NSRange(location: 0, length: 5),
            in: "Body\n" as NSString,
            blockStateCache: OrgBlockParser.Cache(),
            isFoldedContent: true
        )
        let style = try XCTUnwrap(styles.first)
        XCTAssertEqual(style.attributes[.foregroundColor] as? UIColor, .clear)
        XCTAssertLessThan((style.attributes[.font] as? UIFont)?.pointSize ?? 1, 0.1)
        XCTAssertLessThan(
            (style.attributes[.paragraphStyle] as? NSParagraphStyle)?.maximumLineHeight ?? 1,
            0.1
        )
    }
}
