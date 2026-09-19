import XCTest
@testable import Caprica

@MainActor
final class OrgSourceScrollingTests: XCTestCase {
    func testLinesShareAnOffsetButSeparateBlocksDoNot() throws {
        let text = "#+begin_src\nfirst\nsecond\n#+end_src\nprose\n#+begin_src\nthird\n#+end_src\n" as NSString
        let state = OrgSourceScrolling()
        let cache = OrgBlockParser.Cache()
        let first = try XCTUnwrap(state.block(at: text.range(of: "first").location, in: text, cache: cache))
        let second = try XCTUnwrap(state.block(at: text.range(of: "second").location, in: text, cache: cache))
        let third = try XCTUnwrap(state.block(at: text.range(of: "third").location, in: text, cache: cache))
        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, third)
        state.setOffset(150, for: first, maximum: 200)
        XCTAssertEqual(state.offset(for: second), 150)
        XCTAssertEqual(state.offset(for: third), 0)
        XCTAssertNil(state.block(at: text.range(of: "prose").location, in: text, cache: cache))

        state.setOffset(500, for: first, maximum: 200)
        XCTAssertEqual(state.offset(for: first), 200)
        state.setOffset(-40, for: first, maximum: 200)
        XCTAssertEqual(state.offset(for: first), 0)
    }

    func testEditBeforeBlockPreservesItsScrollPosition() throws {
        let text = NSMutableString(string: "before\n#+begin_src\ncode\n#+end_src\n")
        let state = OrgSourceScrolling()
        let cache = OrgBlockParser.Cache()
        let original = try XCTUnwrap(state.block(at: text.range(of: "code").location, in: text, cache: cache))
        state.setOffset(70, for: original, maximum: 100)
        state.prepareEdit(NSRange(location: 0, length: 0), replacementLength: 4)
        text.insert("new\n", at: 0)
        cache.reset()
        let shifted = try XCTUnwrap(state.block(at: text.range(of: "code").location, in: text, cache: cache))
        XCTAssertEqual(shifted.location, original.location + 4)
        XCTAssertEqual(state.offset(for: shifted), 70)
    }
}
