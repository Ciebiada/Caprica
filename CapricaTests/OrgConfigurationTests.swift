import XCTest
@testable import Caprica

final class OrgConfigurationTests: XCTestCase {
    func testBlocksShareJavaScriptScopeAndRunInOrder() throws {
        let result = try OrgConfiguration.evaluate("""
        Prose is not JavaScript.
        #+BEGIN_SRC js
        const theme = "gruv" + "box";
        #+END_SRC
        #+begin_src javascript :results silent
        config.loadTheme(theme);
        config.setAppearance("dark");
        #+end_src
        """)
        XCTAssertEqual(result, OrgConfiguration(theme: .gruvbox, appearance: .dark))
    }

    func testExamplesAndOtherLanguagesAreNotEvaluated() throws {
        let text = """
        #+BEGIN_EXAMPLE
        #+BEGIN_SRC js
        throw new Error("example");
        #+END_SRC
        #+END_EXAMPLE
        #+BEGIN_SRC swift
        fatalError()
        #+END_SRC
        """
        XCTAssertEqual(try OrgConfiguration.evaluate(text), OrgConfiguration())
    }

    func testRejectsInvalidConfiguration() {
        for source in [
            "config.loadTheme(\"missing\");",
            "config.setAppearance(1);",
            "config.setAppearance(null);",
            "config.loadTheme(\"gruvbox\"); throw new Error('failure');",
            "const = ;"
        ] {
            XCTAssertThrowsError(try OrgConfiguration.evaluate("#+BEGIN_SRC js\n\(source)\n#+END_SRC"))
        }
        XCTAssertThrowsError(try OrgConfiguration.evaluate("#+BEGIN_SRC js\nconfig.missing()\n#+END_SRC"))
    }

    func testAppearanceAndFreshDefaults() throws {
        for appearance in ["light", "dark", "system"] {
            let result = try OrgConfiguration.evaluate("#+BEGIN_SRC js\nconfig.setAppearance('\(appearance)');\n#+END_SRC")
            XCTAssertEqual(result.appearance.rawValue, appearance)
        }
        XCTAssertEqual(try OrgConfiguration.evaluate(""), OrgConfiguration())
    }

    func testUnclosedJavaScriptBlockRejectsConfiguration() {
        XCTAssertThrowsError(try OrgConfiguration.evaluate("""
        #+BEGIN_SRC js
        config.loadTheme("gruvbox");
        """))
    }

    func testScriptPreservesLineNumbersWithWindowsLineEndings() throws {
        let text = "Prose\r\n#+BEGIN_SRC js\r\nconfig.loadTheme('gruvbox');\r\n#+END_SRC\r\n"
        XCTAssertEqual(
            try OrgConfiguration.script(in: text),
            "\n\nconfig.loadTheme('gruvbox');\n\n"
        )
    }
}
