import XCTest
@testable import Caprica

@MainActor
final class OrgReorderingTests: XCTestCase {
    func testMovesLinesBothWaysAndPreservesFinalNewlineStyle() throws {
        for separator in ["\n", "\r\n", "\r"] {
            for ending in ["", separator] {
                let text = "One" + separator + "Two😀" + separator + "Three" + ending
                let string = text as NSString
                let first = string.lineRange(for: NSRange(location: 0, length: 0))
                let down = try XCTUnwrap(OrgReordering.move(in: string, source: first, to: string.length))
                XCTAssertEqual(applying(down, to: string), "Two😀" + separator + "Three" + separator + "One" + ending)
                let last = string.lineRange(for: string.range(of: "Three"))
                let up = try XCTUnwrap(OrgReordering.move(in: string, source: last, to: 0))
                XCTAssertEqual(applying(up, to: string), "Three" + separator + "One" + separator + "Two😀" + ending)
                XCTAssertEqual((applying(down, to: string) as NSString).substring(from: down.edit.selectedRange.location), "One" + ending)
            }
        }
    }

    func testWholeSubtreeMovesAndNestedFoldsFollowIt() throws {
        let string = "* Parent\nBody\n** Child\n😀 Child body\n* Peer\nPeer body\n" as NSString
        let folds = OrgFolding.State()
        let cache = OrgBlockParser.Cache()
        let childLocation = string.range(of: "** Child").location
        let child = try XCTUnwrap(folds.heading(at: childLocation, in: string, blockStateCache: cache))
        folds.collapse(child)
        let parent = try XCTUnwrap(folds.heading(at: 0, in: string, blockStateCache: cache))
        folds.collapse(parent)
        _ = folds.refresh(in: string, blockStateCache: cache)
        let original = folds.snapshot()
        let source = try XCTUnwrap(OrgReordering.sourceRange(at: 3, in: string, folds: folds, cache: cache))
        XCTAssertEqual(source.length, string.range(of: "* Peer").location)
        let move = try XCTUnwrap(OrgReordering.move(in: string, source: source, to: string.length))
        let result = applying(move, to: string) as NSString
        XCTAssertEqual(result as String, "* Peer\nPeer body\n* Parent\nBody\n** Child\n😀 Child body\n")
        folds.restore(original.moving(move))
        cache.reset()
        _ = folds.refresh(in: result, blockStateCache: cache)
        let moved = try XCTUnwrap(folds.heading(at: result.range(of: "* Parent").location, in: result, blockStateCache: cache))
        XCTAssertEqual(folds.visibility(of: moved), .folded)
        XCTAssertTrue(folds.isHidden(result.range(of: "😀").location))
        let movedChild = try XCTUnwrap(folds.heading(at: result.range(of: "** Child").location, in: result, blockStateCache: cache))
        XCTAssertEqual(folds.visibility(of: movedChild), .folded)
        // Undo restores the previous fold offsets as well as the text.
        folds.restore(original)
        cache.reset()
        _ = folds.refresh(in: string, blockStateCache: cache)
        XCTAssertEqual(folds.visibility(of: parent), .folded)
        XCTAssertEqual(folds.visibility(of: child), .folded)
    }

    func testSourceBlockStarsAreOnlyALineAndLeafHeadingsMove() throws {
        let string = "#+BEGIN_SRC text\n* Literal\nBody\n#+END_SRC\n* Leaf\n* Next" as NSString
        let folds = OrgFolding.State()
        let cache = OrgBlockParser.Cache()
        for title in ["* Literal", "* Leaf"] {
            let range = try XCTUnwrap(OrgReordering.sourceRange(at: string.range(of: title).location, in: string, folds: folds, cache: cache))
            XCTAssertEqual(string.substring(with: range), title + "\n")
        }
    }

    func testRejectsSelfDropsAndNonLineBoundaries() {
        let string = "One\nTwo\nThree" as NSString
        let source = NSRange(location: 4, length: 4)
        for destination in [4, 5, 8, -1, 99, 2] {
            XCTAssertNil(OrgReordering.move(in: string, source: source, to: destination))
        }
    }

    func testAllSpanRotationsPreserveLinesAndHeadingOffsets() throws {
        let lines = ["* One", "** Two😀", "*** Three", "* Four"]
        for separator in ["\n", "\r\n"] {
            for ending in ["", separator] {
                let string = (lines.joined(separator: separator) + ending) as NSString
                let boundaries = lines.map { string.range(of: $0).location } + [string.length]
                for start in lines.indices {
                    for end in (start + 1)...lines.count {
                        for destination in 0...lines.count where destination < start || destination > end {
                            let source = NSRange(location: boundaries[start], length: boundaries[end] - boundaries[start])
                            let move = try XCTUnwrap(OrgReordering.move(in: string, source: source, to: boundaries[destination]))
                            var expected = lines
                            let moved = Array(expected[start..<end])
                            expected.removeSubrange(start..<end)
                            expected.insert(contentsOf: moved, at: destination < start ? destination : destination - (end - start))
                            let result = applying(move, to: string) as NSString
                            XCTAssertEqual(result as String, expected.joined(separator: separator) + ending)
                            for title in lines {
                                XCTAssertEqual(move.location(afterMoving: string.range(of: title).location), result.range(of: title).location)
                            }
                            let restored = result.replacingCharacters(in: move.edit.insertedRange, with: string.substring(with: move.edit.range))
                            XCTAssertEqual(restored, string as String)
                        }
                    }
                }
            }
        }
    }

    func testEmptyLinesAndUnicodeKeepTheirContents() throws {
        let string = "😀 Alpha\n\nBeta" as NSString
        let empty = string.lineRange(for: NSRange(location: 9, length: 0))
        let move = try XCTUnwrap(OrgReordering.move(in: string, source: empty, to: 0))
        XCTAssertEqual(applying(move, to: string), "\n😀 Alpha\nBeta")
        XCTAssertEqual(move.location(afterMoving: string.range(of: "Beta").location), string.range(of: "Beta").location)
    }

    private func applying(_ move: OrgReordering.Move, to string: NSString) -> String {
        string.replacingCharacters(in: move.edit.range, with: move.edit.replacement)
    }
}
