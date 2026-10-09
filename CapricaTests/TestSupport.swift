import Foundation
@testable import Caprica

/// Conveniences that only tests need, built on the same API the app uses.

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
