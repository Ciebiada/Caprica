import XCTest
@testable import Caprica

final class FileSearchTests: XCTestCase {
    func testNameMatchIgnoresCaseAndDiacritics() {
        XCTAssertNotNil(FileSearch.firstMatch(of: "cafe", in: "Café.org"))
        XCTAssertNotNil(FileSearch.firstMatch(of: "INBOX", in: "inbox.org"))
        XCTAssertNil(FileSearch.firstMatch(of: "work", in: "inbox.org"))
    }

    func testContentMatchIgnoresCaseAndDiacritics() {
        XCTAssertNotNil(FileSearch.firstMatch(of: "cafe", in: "* Gęśla café\n"))
        XCTAssertNotNil(FileSearch.firstMatch(of: "TODO", in: "* todo item"))
    }

    func testRangeIsUTF16AfterEmojiAndPolishCharacters() {
        let text = "😀 zażółć\nneedle here"
        let range = FileSearch.firstMatch(of: "needle", in: text)
        XCTAssertEqual(range, (text as NSString).range(of: "needle"))
        XCTAssertEqual(range?.location, 10)
    }

    func testReturnsFirstOfSeveralMatches() {
        XCTAssertEqual(FileSearch.firstMatch(of: "a", in: "xxa a")?.location, 2)
    }

    func testEmptyOrWhitespaceQueryDoesNotFilter() {
        XCTAssertFalse(FileSearch.isActive(""))
        XCTAssertFalse(FileSearch.isActive("  \n"))
        XCTAssertNil(FileSearch.firstMatch(of: " ", in: "some text"))
    }

    func testNoMatchIsNil() {
        XCTAssertNil(FileSearch.firstMatch(of: "missing", in: "some text"))
    }
}
