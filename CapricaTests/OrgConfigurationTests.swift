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
        config.setFontSize(19.5);
        #+end_src
        """)
        XCTAssertEqual(
            result,
            OrgConfiguration(theme: .gruvbox, appearance: .dark, fontSize: 19.5)
        )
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
            "config.setFontSize('18');",
            "config.setFontSize(0);",
            "config.setFontSize(-1);",
            "config.setFontSize(Infinity);",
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
        let defaults = try OrgConfiguration.evaluate("")
        XCTAssertEqual(defaults, OrgConfiguration())
        XCTAssertEqual(defaults.theme, .caprica)
    }

    func testCapricaThemeIsSupported() throws {
        let result = try OrgConfiguration.evaluate(
            "#+BEGIN_SRC js\nconfig.loadTheme('caprica');\n#+END_SRC"
        )
        XCTAssertEqual(result.theme, .caprica)
    }

    func testFontSizeAndFreshDefault() throws {
        let result = try OrgConfiguration.evaluate(
            "#+BEGIN_SRC js\nconfig.setFontSize(22);\n#+END_SRC"
        )
        XCTAssertEqual(result.fontSize, 22)
        XCTAssertNil(try OrgConfiguration.evaluate("").fontSize)
    }

    func testFeaturesCanBeConfigured() throws {
        let result = try OrgConfiguration.evaluate("""
        #+BEGIN_SRC js
        config.setFeature('prefixShortcuts', false);
        config.setFeature('hideEmphasisMarkers', false);
        config.setFeature('dragToReorder', false);
        config.setFeature('animations', false);
        #+END_SRC
        """)
        XCTAssertFalse(result.features.prefixShortcuts)
        XCTAssertFalse(result.features.hideEmphasisMarkers)
        XCTAssertFalse(result.features.dragToReorder)
        XCTAssertFalse(result.features.animations)
        XCTAssertTrue(result.features.checkboxShortcut)
    }

    func testNativeCheckboxesDefaultAndOptOut() throws {
        XCTAssertTrue(try OrgConfiguration.evaluate("").features.nativeCheckboxes)
        XCTAssertTrue(try OrgConfiguration.evaluate("#+BEGIN_SRC js\nconfig.setFeature('logDone', false);\n#+END_SRC").features.nativeCheckboxes)
        XCTAssertFalse(try OrgConfiguration.evaluate("#+BEGIN_SRC js\nconfig.setFeature('nativeCheckboxes', false);\n#+END_SRC").features.nativeCheckboxes)
    }

    func testHeadingBulletsDefaultAndOptOut() throws {
        XCTAssertTrue(try OrgConfiguration.evaluate("").features.headingBullets)
        XCTAssertFalse(try OrgConfiguration.evaluate("#+BEGIN_SRC js\nconfig.setFeature('headingBullets', false);\n#+END_SRC").features.headingBullets)
    }

    func testCheckboxStylesAndDefault() throws {
        for style in OrgFeatures.CheckboxStyle.allCases {
            let result = try OrgConfiguration.evaluate("#+BEGIN_SRC js\nconfig.setCheckboxStyle('\(style.rawValue)');\n#+END_SRC")
            XCTAssertEqual(result.features.checkboxStyle, style)
        }
        XCTAssertEqual(try OrgConfiguration.evaluate("").features.checkboxStyle, .squareFilled)
        XCTAssertEqual(try OrgConfiguration.evaluate("#+BEGIN_SRC js\nconfig.setFeature('logDone', false);\n#+END_SRC").features.checkboxStyle, .squareFilled)
        for value in ["'invalid'", "true", "null", "1"] {
            XCTAssertThrowsError(try OrgConfiguration.evaluate("#+BEGIN_SRC js\nconfig.setCheckboxStyle(\(value));\n#+END_SRC"))
        }
    }

    func testInvalidFeatureConfigurationIsRejected() {
        for source in [
            "config.setFeature('missing', false);",
            "config.setFeature('logDone', 'yes');",
            "config.setFeature('checkboxStyle', true);",
            "config.setFeature('constructor', true);",
            "config.setFeature(1, true);"
        ] {
            XCTAssertThrowsError(try OrgConfiguration.evaluate(
                "#+BEGIN_SRC js\n\(source)\n#+END_SRC"
            ))
        }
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
