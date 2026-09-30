import UIKit
@testable import Caprica

/// Conveniences that only tests need, built on the same API the app uses.

extension FileViewController {
    /// Folds or expands the heading whose headline starts at `location`.
    @discardableResult
    func toggleFold(at location: Int) -> OrgFolding.Visibility? {
        guard let heading = OrgFolding.State().heading(
            at: location,
            in: textView.textStorage.mutableString,
            blockStateCache: OrgBlockParser.Cache()
        ) else { return nil }
        return toggleFold(heading)
    }
}

extension OrgFolding.State {
    /// Every heading whose headline is not concealed by a fold.
    func visibleFoldableHeadings(
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache
    ) -> [OrgFolding.Heading] {
        var headings: [OrgFolding.Heading] = []
        var location = 0
        while location < string.length {
            let line = string.lineRange(for: NSRange(location: location, length: 0))
            if !isHidden(line.location),
               let heading = heading(at: line, in: string, blockStateCache: blockStateCache) {
                headings.append(heading)
            }
            location = NSMaxRange(line)
        }
        return headings
    }
}

@MainActor
extension OrgHighlighter {
    /// The styles of a single ordinary line, as if it stood alone in a document.
    static func styles(
        inLine line: String,
        features: OrgFeatures = .default,
        selectedRange: NSRange? = nil
    ) -> [Style] {
        styles(
            forParagraph: NSRange(location: 0, length: (line as NSString).length),
            in: line as NSString,
            blockStateCache: OrgBlockParser.Cache(),
            features: features,
            selectedRange: selectedRange
        )
    }
}
