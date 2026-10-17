import XCTest
import Foundation
@testable import Caprica

@MainActor
final class OrgTimestampTests: XCTestCase {
    private func strings(_ line: String) -> [String] {
        OrgTimestamp.timestamps(in: line).map { (line as NSString).substring(with: $0.range) }
    }

    func testTimestampsAnywhereInALine() {
        let line = "- State \"DONE\"       from \"TODO\"       [2026-10-13 Tue 19:46]\n"
        XCTAssertEqual(strings(line), ["[2026-10-13 Tue 19:46]"])
        XCTAssertEqual(strings(":LAST_REPEAT: [2026-10-13 Tue 19:46]"), ["[2026-10-13 Tue 19:46]"])
        XCTAssertEqual(strings("* TODO Call <2026-11-10 Tue +1m> and <2026-11-11>"), ["<2026-11-10 Tue +1m>", "<2026-11-11>"])
    }

    func testDateAndTimeAreSplitAndKindFollowsBrackets() throws {
        let line = "😀 <2026-11-10 Tue 9:00-10:30 +1w> [2026-10-13 Tue]" as NSString
        let timestamps = OrgTimestamp.timestamps(in: line as String)
        XCTAssertEqual(timestamps.map(\.isActive), [true, false])
        let time = try XCTUnwrap(timestamps.first?.timeRange)
        XCTAssertEqual(line.substring(with: time), "9:00-10:30 +1w")
        XCTAssertNil(try XCTUnwrap(timestamps.last).timeRange)
    }

    func testMismatchedBracketsAndLinksAreNotTimestamps() {
        XCTAssertTrue(strings("<2026-10-13 Tue] [2026-10-13 Tue>").isEmpty)
        XCTAssertTrue(strings("[[2026-10-13 Saturday]] [[id][2026-10-13]] [ ] [X]").isEmpty)
    }
}
