//
//  OrgFolding.swift
//  Caprica
//

import Foundation

/// Finds foldable Org subtrees without changing the plain-text document.
enum OrgFolding {
    struct Heading: Equatable {
        let lineRange: NSRange
        let headlineRange: NSRange
        let markerRange: NSRange
        let contentRange: NSRange
        let contentEndsAtDocumentEnd: Bool
    }

    /// The view-local folding state. Document text remains the source of truth; this
    /// object only tracks which headline offsets are collapsed and the ranges those
    /// folds currently hide.
    final class State {
        private var collapsedLocations: Set<Int> = []
        private var hiddenRanges: [NSRange] = []
        private var headingCache: [Int: Heading] = [:]

        func reset() {
            collapsedLocations = []
            hiddenRanges = []
            headingCache = [:]
        }

        /// Keeps folds attached to headings shifted by an edit and discards parsed
        /// boundaries that describe the pre-edit text.
        func prepareForEdit(replacing range: NSRange, with replacement: String) {
            headingCache = [:]
            guard !collapsedLocations.isEmpty else { return }
            let delta = replacement.utf16.count - range.length
            collapsedLocations = Set(collapsedLocations.compactMap { location in
                if NSMaxRange(range) <= location { return location + delta }
                if range.location > location { return location }
                return nil
            })
        }

        func isCollapsed(_ heading: Heading) -> Bool {
            collapsedLocations.contains(heading.lineRange.location)
        }

        func isHidden(_ location: Int) -> Bool {
            hiddenRanges.contains { NSLocationInRange(location, $0) }
        }

        func collapse(_ heading: Heading) {
            collapsedLocations.insert(heading.lineRange.location)
        }

        func expand(_ heading: Heading) {
            collapsedLocations.remove(heading.lineRange.location)
        }

        func heading(
            at lineRange: NSRange,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Heading? {
            if let cached = headingCache[lineRange.location] {
                return cached
            }
            guard let heading = OrgFolding.heading(
                at: lineRange,
                in: string,
                blockStateCache: blockStateCache
            ) else {
                return nil
            }
            headingCache[lineRange.location] = heading
            return heading
        }

        func heading(
            at location: Int,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Heading? {
            guard location >= 0, location < string.length else { return nil }
            let lineRange = string.lineRange(
                for: NSRange(location: location, length: 0)
            )
            guard lineRange.location == location else { return nil }
            return heading(
                at: lineRange,
                in: string,
                blockStateCache: blockStateCache
            )
        }

        func visibleCollapsedHeadings(
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> [Heading] {
            collapsedLocations.sorted().compactMap { location in
                guard !isHidden(location) else { return nil }
                return heading(
                    at: location,
                    in: string,
                    blockStateCache: blockStateCache
                )
            }
        }

        func visibleFoldableHeadings(
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> [Heading] {
            var headings: [Heading] = []
            var location = 0
            while location < string.length {
                let lineRange = string.lineRange(
                    for: NSRange(location: location, length: 0)
                )
                if !isHidden(location),
                   let heading = heading(
                       at: lineRange,
                       in: string,
                       blockStateCache: blockStateCache
                   ) {
                    headings.append(heading)
                }
                location = NSMaxRange(lineRange)
            }
            return headings
        }

        func selectionOutsideCollapsedContent(
            _ selectedRange: NSRange,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> NSRange {
            for heading in visibleCollapsedHeadings(
                in: string,
                blockStateCache: blockStateCache
            ) {
                let adjusted = OrgFolding.selectionAfterFolding(
                    selectedRange,
                    heading: heading
                )
                if adjusted != selectedRange {
                    return adjusted
                }
            }
            return selectedRange
        }

        /// Re-resolves subtree boundaries after text changes. The returned span is
        /// the presentation that crossed a visibility boundary and needs rebuilding.
        func refresh(
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> NSRange? {
            let oldRanges = hiddenRanges
            var validLocations: Set<Int> = []
            var ranges: [NSRange] = []

            for location in collapsedLocations.sorted() {
                guard let heading = heading(
                    at: location,
                    in: string,
                    blockStateCache: blockStateCache
                ) else {
                    continue
                }
                validLocations.insert(location)
                ranges.append(heading.contentRange)
            }

            collapsedLocations = validLocations
            hiddenRanges = Self.merged(ranges)
            guard hiddenRanges != oldRanges else { return nil }

            let changedRanges = oldRanges + hiddenRanges
            guard let start = changedRanges.map(\.location).min(),
                  let end = changedRanges.map(NSMaxRange).max() else {
                return nil
            }
            return NSRange(location: start, length: end - start)
        }

        private static func merged(_ ranges: [NSRange]) -> [NSRange] {
            var result: [NSRange] = []
            for range in ranges.sorted(by: { $0.location < $1.location }) {
                guard let last = result.last,
                      range.location <= NSMaxRange(last) else {
                    result.append(range)
                    continue
                }
                result[result.count - 1] = NSRange(
                    location: last.location,
                    length: max(NSMaxRange(last), NSMaxRange(range)) - last.location
                )
            }
            return result
        }
    }

    /// Returns the heading beginning at `lineRange`, together with the part of its
    /// subtree that should disappear when it is folded. Empty/whitespace-only
    /// subtrees are not foldable because folding them would have no visible effect.
    static func heading(
        at lineRange: NSRange,
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache
    ) -> Heading? {
        guard lineRange.location < string.length,
              case .ordinary = OrgBlockParser.paragraph(
                  for: lineRange,
                  in: string,
                  cache: blockStateCache
              ),
              let markerRange = headingMarkerRange(
                  inLine: string.substring(with: lineRange)
              ) else {
            return nil
        }

        let level = markerRange.length
        var headlineEnd = NSMaxRange(lineRange)
        while headlineEnd > lineRange.location,
              [10, 13].contains(string.character(at: headlineEnd - 1)) {
            headlineEnd -= 1
        }
        let headlineRange = NSRange(
            location: lineRange.location,
            length: headlineEnd - lineRange.location
        )
        let contentStart = NSMaxRange(lineRange)
        guard contentStart < string.length else { return nil }

        var contentEnd = string.length
        var location = contentStart
        while location < string.length {
            let candidateRange = string.lineRange(
                for: NSRange(location: location, length: 0)
            )
            if case .ordinary = OrgBlockParser.paragraph(
                for: candidateRange,
                in: string,
                cache: blockStateCache
            ), let candidateMarker = headingMarkerRange(
                inLine: string.substring(with: candidateRange)
            ), candidateMarker.length <= level {
                contentEnd = candidateRange.location
                break
            }
            location = NSMaxRange(candidateRange)
        }

        let contentRange = NSRange(
            location: contentStart,
            length: contentEnd - contentStart
        )
        guard contentRange.length > 0,
              string.substring(with: contentRange)
                  .contains(where: { !$0.isWhitespace }) else {
            return nil
        }

        return Heading(
            lineRange: lineRange,
            headlineRange: headlineRange,
            markerRange: NSRange(
                location: lineRange.location + markerRange.location,
                length: markerRange.length
            ),
            contentRange: contentRange,
            contentEndsAtDocumentEnd: contentEnd == string.length
        )
    }

    /// Emacs does not leave point inside invisible text after a command. Match the
    /// useful boundary result for a fold: only a selection swallowed by the subtree
    /// moves, and it lands at the end of the visible headline, before its ellipsis.
    static func selectionAfterFolding(
        _ selectedRange: NSRange,
        heading: Heading
    ) -> NSRange {
        let becomesHidden: Bool
        if selectedRange.length == 0 {
            becomesHidden = NSLocationInRange(
                selectedRange.location,
                heading.contentRange
            ) || (
                heading.contentEndsAtDocumentEnd
                    && selectedRange.location == NSMaxRange(heading.contentRange)
            )
        } else {
            becomesHidden = NSIntersectionRange(
                selectedRange,
                heading.contentRange
            ).length > 0
        }
        guard becomesHidden else { return selectedRange }
        return NSRange(location: NSMaxRange(heading.headlineRange), length: 0)
    }

    static func heading(
        at location: Int,
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache
    ) -> Heading? {
        guard location >= 0, location < string.length else { return nil }
        let lineRange = string.lineRange(
            for: NSRange(location: location, length: 0)
        )
        guard lineRange.location == location else { return nil }
        return heading(at: lineRange, in: string, blockStateCache: blockStateCache)
    }

    private static func headingMarkerRange(inLine line: String) -> NSRange? {
        let nsLine = line as NSString
        guard let match = headingExpression.firstMatch(
            in: line,
            range: NSRange(location: 0, length: nsLine.length)
        ) else {
            return nil
        }
        return match.range(at: 1)
    }

    private static let headingExpression = try! NSRegularExpression(
        pattern: #"^(\*+)(?=[\t \r\n]|$)"#
    )
}
