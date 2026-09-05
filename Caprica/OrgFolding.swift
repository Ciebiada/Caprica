//
//  OrgFolding.swift
//  Caprica
//

import Foundation

/// Finds foldable Org subtrees without changing the plain-text document.
enum OrgFolding {
    enum Visibility: Equatable {
        case folded
        case children
        case content
        case subtree

        var showsFoldMarker: Bool {
            self == .folded || self == .content
        }
    }

    enum InitialVisibility: Equatable {
        case overview
        case content
        case showLevels(Int)
        case showAll
        case showEverything
    }

    struct Heading: Equatable {
        let lineRange: NSRange
        let headlineRange: NSRange
        let markerRange: NSRange
        let contentRange: NSRange
        let contentEndsAtDocumentEnd: Bool
    }

    struct OutlineHeading {
        let lineRange: NSRange
        let markerRange: NSRange

        var level: Int { markerRange.length }
    }

    private enum DirectiveVisibility {
        case folded
        case children
        case content
        case all
    }

    private struct VisibilityDirective {
        let headingLocation: Int
        let visibility: DirectiveVisibility
    }

    /// The view-local folding state. Document text remains the source of truth; this
    /// object only tracks which headline offsets are collapsed and the ranges those
    /// folds currently hide.
    final class State {
        private var collapsedLocations: Set<Int> = []
        /// Headings whose own entry text is hidden while following subheadings stay
        /// visible. This is the extra state needed by Org's CONTENT visibility.
        private var sectionCollapsedLocations: Set<Int> = []
        /// Headings currently showing their entry and direct child headlines. The
        /// direct children themselves are represented in `collapsedLocations`, so
        /// they can be cycled independently just like they can in Org Mode.
        private var childrenLocations: Set<Int> = []
        /// Ranges that include headline text itself. These cover sparse levels in a
        /// SHOWnLEVELS view and sibling branches hidden while revealing a directive.
        private var concealedRanges: [NSRange] = []
        private var hiddenRanges: [NSRange] = []
        private var headingCache: [Int: Heading] = [:]

        func reset() {
            collapsedLocations = []
            sectionCollapsedLocations = []
            childrenLocations = []
            concealedRanges = []
            hiddenRanges = []
            headingCache = [:]
        }

        /// Keeps folds attached to headings shifted by an edit and discards parsed
        /// boundaries that describe the pre-edit text.
        func prepareForEdit(replacing range: NSRange, with replacement: String) {
            headingCache = [:]
            let delta = replacement.utf16.count - range.length
            collapsedLocations = shifted(
                collapsedLocations,
                replacing: range,
                by: delta
            )
            sectionCollapsedLocations = shifted(
                sectionCollapsedLocations,
                replacing: range,
                by: delta
            )
            childrenLocations = shifted(
                childrenLocations,
                replacing: range,
                by: delta
            )
            concealedRanges = concealedRanges.compactMap { concealedRange in
                if NSMaxRange(range) <= concealedRange.location {
                    return NSRange(
                        location: concealedRange.location + delta,
                        length: concealedRange.length
                    )
                }
                if range.location >= NSMaxRange(concealedRange) {
                    return concealedRange
                }
                return nil
            }
        }

        private func shifted(
            _ locations: Set<Int>,
            replacing range: NSRange,
            by delta: Int
        ) -> Set<Int> {
            Set(locations.compactMap { location in
                if NSMaxRange(range) <= location { return location + delta }
                if range.location > location { return location }
                return nil
            })
        }

        func isCollapsed(_ heading: Heading) -> Bool {
            collapsedLocations.contains(heading.lineRange.location)
                || sectionCollapsedLocations.contains(heading.lineRange.location)
        }

        func visibility(of heading: Heading) -> Visibility {
            if collapsedLocations.contains(heading.lineRange.location) {
                return .folded
            }
            if childrenLocations.contains(heading.lineRange.location) {
                return .children
            }
            if sectionCollapsedLocations.contains(heading.lineRange.location) {
                return .content
            }
            return .subtree
        }

        func isHidden(_ location: Int) -> Bool {
            hiddenRanges.contains { NSLocationInRange(location, $0) }
        }

        func collapse(_ heading: Heading) {
            childrenLocations.remove(heading.lineRange.location)
            sectionCollapsedLocations.remove(heading.lineRange.location)
            collapsedLocations.insert(heading.lineRange.location)
        }

        func expand(_ heading: Heading) {
            collapsedLocations.remove(heading.lineRange.location)
            sectionCollapsedLocations.remove(heading.lineRange.location)
            childrenLocations.remove(heading.lineRange.location)
        }

        /// Applies the file's `#+STARTUP` option followed by per-entry VISIBILITY
        /// properties. Like Org Mode, this is view state and never edits the file.
        func applyInitialVisibility(
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) {
            reset()
            let initialVisibility = OrgFolding.initialVisibility(
                in: string,
                blockStateCache: blockStateCache
            )
            let headings = OrgFolding.outlineHeadings(
                in: string,
                blockStateCache: blockStateCache
            )

            switch initialVisibility {
            case .overview:
                let topLevel = headings.first?.level ?? 1
                for outlineHeading in headings where outlineHeading.level <= topLevel {
                    if let heading = heading(
                        at: outlineHeading.lineRange,
                        in: string,
                        blockStateCache: blockStateCache
                    ) {
                        collapse(heading)
                    }
                }
            case .content:
                collapseSections(
                    at: headings.map(\.lineRange.location),
                    in: string,
                    blockStateCache: blockStateCache
                )
            case let .showLevels(level):
                for outlineHeading in headings {
                    guard let heading = heading(
                        at: outlineHeading.lineRange,
                        in: string,
                        blockStateCache: blockStateCache
                    ) else { continue }
                    if outlineHeading.level < level {
                        collapseSection(
                            of: heading,
                            in: string,
                            blockStateCache: blockStateCache
                        )
                    } else if outlineHeading.level == level {
                        collapse(heading)
                    }
                }
                concealHeadingsDeeper(
                    than: level,
                    headings: headings,
                    documentLength: string.length
                )
            case .showAll, .showEverything:
                break
            }

            // `showeverything` is deliberately stronger than `showall`: in Org it
            // suppresses property-driven folding as well as exposing drawers.
            if initialVisibility != .showEverything {
                for directive in OrgFolding.visibilityDirectives(
                    in: string,
                    headings: headings,
                    blockStateCache: blockStateCache
                ) {
                    guard let selectedHeading = heading(
                        at: directive.headingLocation,
                        in: string,
                        blockStateCache: blockStateCache
                    ) else { continue }

                    revealAncestors(
                        of: selectedHeading,
                        in: string,
                        headings: headings,
                        blockStateCache: blockStateCache
                    )
                    clearVisibility(in: selectedHeading)

                    switch directive.visibility {
                    case .folded:
                        collapse(selectedHeading)
                    case .children:
                        let children = directChildren(
                            of: selectedHeading,
                            in: string,
                            blockStateCache: blockStateCache
                        )
                        if children.hasAny {
                            collapsedLocations.formUnion(
                                children.foldable.map { $0.lineRange.location }
                            )
                            childrenLocations.insert(selectedHeading.lineRange.location)
                        }
                    case .content:
                        let subtreeLocations = headings.lazy
                            .filter {
                                $0.lineRange.location == selectedHeading.lineRange.location
                                    || NSLocationInRange(
                                        $0.lineRange.location,
                                        selectedHeading.contentRange
                                    )
                            }
                            .map(\.lineRange.location)
                        collapseSections(
                            at: Array(subtreeLocations),
                            in: string,
                            blockStateCache: blockStateCache
                        )
                    case .all:
                        break
                    }
                }
            }

            _ = refresh(in: string, blockStateCache: blockStateCache)
        }

        /// Matches Org Mode's local visibility cycle: FOLDED -> CHILDREN ->
        /// SUBTREE -> FOLDED. Org's default skips CHILDREN when the entry has no
        /// child headings. Moving a child away from its parent's canonical CHILDREN
        /// view leaves that parent partially expanded, so its next cycle folds it.
        @discardableResult
        func cycle(
            _ heading: Heading,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Visibility {
            let currentVisibility = visibility(of: heading)
            invalidateChildrenStateOfAncestors(
                of: heading,
                in: string,
                blockStateCache: blockStateCache
            )

            switch currentVisibility {
            case .folded:
                clearVisibility(in: heading)
                let children = directChildren(
                    of: heading,
                    in: string,
                    blockStateCache: blockStateCache
                )
                guard children.hasAny else { return .subtree }
                collapsedLocations.formUnion(
                    children.foldable.map { $0.lineRange.location }
                )
                childrenLocations.insert(heading.lineRange.location)
                return .children

            case .children:
                clearVisibility(in: heading)
                return .subtree

            case .content:
                clearVisibility(in: heading)
                return .subtree

            case .subtree:
                clearVisibility(in: heading)
                collapsedLocations.insert(heading.lineRange.location)
                return .folded
            }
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
            collapsedLocations.union(sectionCollapsedLocations).sorted().compactMap { location in
                guard !isHidden(location) else { return nil }
                return heading(
                    at: location,
                    in: string,
                    blockStateCache: blockStateCache
                )
            }
        }

        /// The visible collapsed heading whose headline ends at `location`. This is
        /// the point immediately before the fold marker, where inserting another
        /// heading should respect the concealed subtree instead of splitting it.
        func collapsedHeadingEnding(
            at location: Int,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Heading? {
            visibleCollapsedHeadings(
                in: string,
                blockStateCache: blockStateCache
            ).first { NSMaxRange($0.headlineRange) == location }
        }

        /// The visible folded heading whose concealed subtree ends where a same-level
        /// sibling begins. This lets an edit at that visible boundary return to the
        /// parent headline instead of landing on the last hidden descendant.
        func collapsedHeadingBeforeSibling(
            at location: Int,
            level: Int,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Heading? {
            visibleCollapsedHeadings(
                in: string,
                blockStateCache: blockStateCache
            ).first {
                NSMaxRange($0.contentRange) == location
                    && $0.markerRange.length == level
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
            collapsedSelection(
                containing: selectedRange,
                in: string,
                blockStateCache: blockStateCache
            )?.adjusted ?? selectedRange
        }

        /// An edit can move a fold boundary over its resulting selection. Reveal
        /// that subtree so the insertion point never ends up in concealed text.
        func revealCollapsedContent(
            containing selectedRange: NSRange,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) {
            guard let collapse = collapsedSelection(
                containing: selectedRange,
                in: string,
                blockStateCache: blockStateCache
            ) else { return }
            invalidateChildrenStateOfAncestors(
                of: collapse.heading,
                in: string,
                blockStateCache: blockStateCache
            )
            clearVisibility(in: collapse.heading)
        }

        private func collapsedSelection(
            containing selectedRange: NSRange,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> (heading: Heading, adjusted: NSRange)? {
            for location in collapsedLocations.sorted() {
                guard !isHidden(location), let heading = heading(
                    at: location,
                    in: string,
                    blockStateCache: blockStateCache
                ) else { continue }
                let adjusted = OrgFolding.selectionAfterFolding(
                    selectedRange,
                    heading: heading
                )
                if adjusted != selectedRange { return (heading, adjusted) }
            }
            for location in sectionCollapsedLocations.sorted() {
                guard !isHidden(location), let heading = heading(
                    at: location,
                    in: string,
                    blockStateCache: blockStateCache
                ) else { continue }
                let hiddenRange = OrgFolding.sectionRange(
                    of: heading,
                    in: string,
                    blockStateCache: blockStateCache
                )
                let adjusted = OrgFolding.selectionAfterHiding(
                    selectedRange,
                    hiddenRange: hiddenRange,
                    heading: heading,
                    hiddenRangeEndsAtDocumentEnd: NSMaxRange(hiddenRange) == string.length
                )
                if adjusted != selectedRange { return (heading, adjusted) }
            }
            return nil
        }

        /// Re-resolves subtree boundaries after text changes. The returned span is
        /// the presentation that crossed a visibility boundary and needs rebuilding.
        func refresh(
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> NSRange? {
            let oldRanges = hiddenRanges
            var validChildrenLocations: Set<Int> = []

            // A canonical CHILDREN view always folds the current direct children.
            // Rebuild those generated folds after an edit in case a heading moved,
            // appeared, or disappeared.
            for location in childrenLocations.sorted() {
                guard let parent = heading(
                    at: location,
                    in: string,
                    blockStateCache: blockStateCache
                ) else {
                    continue
                }
                let children = directChildren(
                    of: parent,
                    in: string,
                    blockStateCache: blockStateCache
                )
                guard children.hasAny else { continue }
                clearCollapsedLocations(in: parent)
                collapsedLocations.formUnion(
                    children.foldable.map { $0.lineRange.location }
                )
                validChildrenLocations.insert(location)
            }
            childrenLocations = validChildrenLocations

            var validLocations: Set<Int> = []
            concealedRanges = concealedRanges.compactMap { range in
                let validRange = NSIntersectionRange(
                    range,
                    NSRange(location: 0, length: string.length)
                )
                return validRange.length > 0 ? validRange : nil
            }
            var ranges = concealedRanges

            var validSectionLocations: Set<Int> = []
            for location in sectionCollapsedLocations.sorted() {
                guard let heading = heading(
                    at: location,
                    in: string,
                    blockStateCache: blockStateCache
                ) else { continue }
                let sectionRange = OrgFolding.sectionRange(
                    of: heading,
                    in: string,
                    blockStateCache: blockStateCache
                )
                guard sectionRange.length > 0 else { continue }
                validSectionLocations.insert(location)
                ranges.append(sectionRange)
            }
            sectionCollapsedLocations = validSectionLocations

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

        private func clearVisibility(in heading: Heading) {
            clearCollapsedLocations(in: heading, includingHeading: true)
            let start = heading.lineRange.location
            let end = NSMaxRange(heading.contentRange)
            sectionCollapsedLocations = sectionCollapsedLocations.filter {
                $0 < start || $0 >= end
            }
            concealedRanges.removeAll {
                start <= $0.location && $0.location < end
            }
            childrenLocations = childrenLocations.filter {
                $0 < start || $0 >= end
            }
        }

        private func collapseSection(
            of heading: Heading,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) {
            guard OrgFolding.sectionRange(
                of: heading,
                in: string,
                blockStateCache: blockStateCache
            ).length > 0 else { return }
            sectionCollapsedLocations.insert(heading.lineRange.location)
        }

        private func collapseSections(
            at locations: [Int],
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) {
            for location in locations {
                guard let heading = heading(
                    at: location,
                    in: string,
                    blockStateCache: blockStateCache
                ) else { continue }
                let range = OrgFolding.sectionRange(
                    of: heading,
                    in: string,
                    blockStateCache: blockStateCache
                )
                if range.length > 0 {
                    sectionCollapsedLocations.insert(location)
                }
            }
        }

        private func revealAncestors(
            of selectedHeading: Heading,
            in string: NSString,
            headings: [OutlineHeading],
            blockStateCache: OrgBlockParser.Cache
        ) {
            let selectedLocation = selectedHeading.lineRange.location
            let wasConcealed = concealedRanges.contains {
                NSLocationInRange(selectedLocation, $0)
            }
            concealedRanges.removeAll {
                NSLocationInRange(selectedLocation, $0)
            }

            guard let selectedIndex = headings.firstIndex(where: {
                $0.lineRange.location == selectedLocation
            }) else { return }
            let ancestorIndices = headings.indices.filter { index in
                index < selectedIndex
                    && headings[index].level < headings[selectedIndex].level
                    && NSLocationInRange(
                        selectedLocation,
                        OrgFolding.outlineRange(
                            at: index,
                            in: headings,
                            documentLength: string.length
                        )
                    )
            }
            guard let firstFoldedAncestor = ancestorIndices.firstIndex(where: { index in
                collapsedLocations.contains(headings[index].lineRange.location)
                    || childrenLocations.contains(headings[index].lineRange.location)
                    || (wasConcealed
                        && sectionCollapsedLocations.contains(
                            headings[index].lineRange.location
                        ))
            }) else { return }

            let path = Array(ancestorIndices[firstFoldedAncestor...]) + [selectedIndex]
            for (pathOffset, ancestorIndex) in path.dropLast().enumerated() {
                let ancestorLocation = headings[ancestorIndex].lineRange.location
                collapsedLocations.remove(ancestorLocation)
                childrenLocations.remove(ancestorLocation)
                if let ancestor = heading(
                    at: ancestorLocation,
                    in: string,
                    blockStateCache: blockStateCache
                ) {
                    collapseSection(
                        of: ancestor,
                        in: string,
                        blockStateCache: blockStateCache
                    )
                }

                let pathChildIndex = path[pathOffset + 1]
                for childIndex in OrgFolding.directChildIndices(
                    of: ancestorIndex,
                    in: headings
                ) where childIndex != pathChildIndex {
                    concealedRanges.append(OrgFolding.outlineRange(
                        at: childIndex,
                        in: headings,
                        documentLength: string.length
                    ))
                }
            }
        }

        private func concealHeadingsDeeper(
            than level: Int,
            headings: [OutlineHeading],
            documentLength: Int
        ) {
            var index = 0
            while index < headings.count {
                guard headings[index].level > level else {
                    index += 1
                    continue
                }
                let start = headings[index].lineRange.location
                index += 1
                while index < headings.count, headings[index].level > level {
                    index += 1
                }
                let end = index < headings.count
                    ? headings[index].lineRange.location
                    : documentLength
                concealedRanges.append(NSRange(location: start, length: end - start))
            }
        }

        private func clearCollapsedLocations(
            in heading: Heading,
            includingHeading: Bool = false
        ) {
            let start = includingHeading
                ? heading.lineRange.location
                : heading.contentRange.location
            let end = NSMaxRange(heading.contentRange)
            collapsedLocations = collapsedLocations.filter {
                $0 < start || $0 >= end
            }
        }

        private func invalidateChildrenStateOfAncestors(
            of selectedHeading: Heading,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) {
            let selectedLocation = selectedHeading.lineRange.location
            childrenLocations = childrenLocations.filter { location in
                guard location != selectedLocation,
                      let candidate = heading(
                          at: location,
                          in: string,
                          blockStateCache: blockStateCache
                      ) else {
                    return location == selectedLocation
                }
                return !NSLocationInRange(selectedLocation, candidate.contentRange)
            }
        }

        private func directChildren(
            of parent: Heading,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> (hasAny: Bool, foldable: [Heading]) {
            let parentLevel = parent.markerRange.length
            var ancestorLevels = [parentLevel]
            var hasAny = false
            var foldable: [Heading] = []
            var location = parent.contentRange.location
            let end = NSMaxRange(parent.contentRange)

            while location < end {
                let lineRange = string.lineRange(
                    for: NSRange(location: location, length: 0)
                )
                defer { location = NSMaxRange(lineRange) }
                guard case .ordinary = OrgBlockParser.paragraph(
                    for: lineRange,
                    in: string,
                    cache: blockStateCache
                ), let markerRange = OrgFolding.headingMarkerRange(
                    inLine: string.substring(with: lineRange)
                ) else {
                    continue
                }

                let level = markerRange.length
                while ancestorLevels.last.map({ $0 >= level }) == true {
                    ancestorLevels.removeLast()
                }
                guard ancestorLevels.last != nil else { break }

                if ancestorLevels.count == 1 {
                    hasAny = true
                    if let child = heading(
                        at: lineRange,
                        in: string,
                        blockStateCache: blockStateCache
                    ) {
                        foldable.append(child)
                    }
                }
                ancestorLevels.append(level)
            }
            return (hasAny, foldable)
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

    /// The last recognized visibility token wins, matching Org's accumulation of
    /// in-buffer startup options. The default uses SHOWALL's visible entry state so
    /// that VISIBILITY properties can still be applied.
    static func initialVisibility(
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache
    ) -> InitialVisibility {
        var visibility: InitialVisibility = .showAll
        var location = 0
        while location < string.length {
            let lineRange = string.lineRange(
                for: NSRange(location: location, length: 0)
            )
            defer { location = NSMaxRange(lineRange) }
            guard case .ordinary = OrgBlockParser.paragraph(
                for: lineRange,
                in: string,
                cache: blockStateCache
            ) else { continue }

            let line = string.substring(with: lineRange)
            let nsLine = line as NSString
            guard let match = startupExpression.firstMatch(
                in: line,
                range: NSRange(location: 0, length: nsLine.length)
            ) else { continue }

            let value = nsLine.substring(with: match.range(at: 1))
            for token in value.lowercased().split(whereSeparator: { $0.isWhitespace }) {
                switch token {
                case "fold", "overview": visibility = .overview
                case "content": visibility = .content
                case "nofold", "showall": visibility = .showAll
                case "showeverything": visibility = .showEverything
                case "show2levels": visibility = .showLevels(2)
                case "show3levels": visibility = .showLevels(3)
                case "show4levels": visibility = .showLevels(4)
                case "show5levels": visibility = .showLevels(5)
                default: continue
                }
            }
        }
        return visibility
    }

    private static func outlineHeadings(
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache
    ) -> [OutlineHeading] {
        var headings: [OutlineHeading] = []
        var location = 0
        while location < string.length {
            let lineRange = string.lineRange(
                for: NSRange(location: location, length: 0)
            )
            defer { location = NSMaxRange(lineRange) }
            guard let heading = outlineHeading(
                at: lineRange,
                in: string,
                blockStateCache: blockStateCache
            ) else { continue }
            headings.append(heading)
        }
        return headings
    }

    private static func outlineRange(
        at index: Int,
        in headings: [OutlineHeading],
        documentLength: Int
    ) -> NSRange {
        let start = headings[index].lineRange.location
        let level = headings[index].level
        let end = headings[(index + 1)...].first(where: { $0.level <= level })?
            .lineRange.location ?? documentLength
        return NSRange(location: start, length: end - start)
    }

    private static func directChildIndices(
        of parentIndex: Int,
        in headings: [OutlineHeading]
    ) -> [Int] {
        let parentLevel = headings[parentIndex].level
        var children: [Int] = []
        var index = parentIndex + 1
        while index < headings.count, headings[index].level > parentLevel {
            children.append(index)
            let childLevel = headings[index].level
            index += 1
            while index < headings.count, headings[index].level > childLevel {
                index += 1
            }
        }
        return children
    }

    private static func visibilityDirectives(
        in string: NSString,
        headings: [OutlineHeading],
        blockStateCache: OrgBlockParser.Cache
    ) -> [VisibilityDirective] {
        var directives: [VisibilityDirective] = []
        for (index, outlineHeading) in headings.enumerated() {
            let entryEnd = index + 1 < headings.count
                ? headings[index + 1].lineRange.location
                : string.length
            var location = NSMaxRange(outlineHeading.lineRange)
            var inPropertyDrawer = false
            var visibility: DirectiveVisibility?

            while location < entryEnd {
                let lineRange = string.lineRange(
                    for: NSRange(location: location, length: 0)
                )
                defer { location = NSMaxRange(lineRange) }
                guard case .ordinary = OrgBlockParser.paragraph(
                    for: lineRange,
                    in: string,
                    cache: blockStateCache
                ) else { break }

                let line = string.substring(with: lineRange)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !inPropertyDrawer {
                    if line.caseInsensitiveCompare(":PROPERTIES:") == .orderedSame {
                        inPropertyDrawer = true
                        continue
                    }
                    let lineRange = NSRange(location: 0, length: (line as NSString).length)
                    if planningExpression.firstMatch(in: line, range: lineRange) != nil
                        || commentExpression.firstMatch(in: line, range: lineRange) != nil {
                        continue
                    }
                    break
                }
                if line.caseInsensitiveCompare(":END:") == .orderedSame {
                    break
                }

                let nsLine = line as NSString
                guard let match = visibilityPropertyExpression.firstMatch(
                    in: line,
                    range: NSRange(location: 0, length: nsLine.length)
                ) else { continue }
                switch nsLine.substring(with: match.range(at: 1)).lowercased() {
                case "folded": visibility = .folded
                case "children": visibility = .children
                case "content": visibility = .content
                case "all", "showall": visibility = .all
                default: break
                }
            }

            if let visibility {
                directives.append(VisibilityDirective(
                    headingLocation: outlineHeading.lineRange.location,
                    visibility: visibility
                ))
            }
        }
        return directives
    }

    /// The entry section is the text between a headline and the next headline of
    /// any level. Hiding these ranges for every entry produces CONTENT without
    /// hiding any headline.
    private static func sectionRange(
        of heading: Heading,
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache
    ) -> NSRange {
        let start = NSMaxRange(heading.lineRange)
        var end = NSMaxRange(heading.contentRange)
        var location = start
        while location < end {
            let lineRange = string.lineRange(
                for: NSRange(location: location, length: 0)
            )
            if case .ordinary = OrgBlockParser.paragraph(
                for: lineRange,
                in: string,
                cache: blockStateCache
            ), headingMarkerRange(
                inLine: string.substring(with: lineRange)
            ) != nil {
                end = lineRange.location
                break
            }
            location = NSMaxRange(lineRange)
        }
        return NSRange(location: start, length: max(0, end - start))
    }

    private static func selectionAfterHiding(
        _ selectedRange: NSRange,
        hiddenRange: NSRange,
        heading: Heading,
        hiddenRangeEndsAtDocumentEnd: Bool
    ) -> NSRange {
        let becomesHidden: Bool
        if selectedRange.length == 0 {
            becomesHidden = NSLocationInRange(selectedRange.location, hiddenRange)
                || (hiddenRangeEndsAtDocumentEnd
                    && selectedRange.location == NSMaxRange(hiddenRange))
        } else {
            becomesHidden = NSIntersectionRange(selectedRange, hiddenRange).length > 0
        }
        guard becomesHidden else { return selectedRange }
        return NSRange(location: NSMaxRange(heading.headlineRange), length: 0)
    }

    /// Returns the heading beginning at `lineRange`, together with the part of its
    /// subtree that should disappear when it is folded. Empty/whitespace-only
    /// subtrees are not foldable because folding them would have no visible effect.
    static func heading(
        at lineRange: NSRange,
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache
    ) -> Heading? {
        guard let outlineHeading = outlineHeading(
            at: lineRange,
            in: string,
            blockStateCache: blockStateCache
        ) else {
            return nil
        }

        let level = outlineHeading.level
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
            markerRange: outlineHeading.markerRange,
            contentRange: contentRange,
            contentEndsAtDocumentEnd: contentEnd == string.length
        )
    }

    /// Parses any Org heading, whether or not it has content that can be folded.
    static func outlineHeading(
        at lineRange: NSRange,
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache
    ) -> OutlineHeading? {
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
        return OutlineHeading(
            lineRange: lineRange,
            markerRange: NSRange(
                location: lineRange.location + markerRange.location,
                length: markerRange.length
            )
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
    private static let startupExpression = try! NSRegularExpression(
        pattern: #"^[\t ]*#\+STARTUP:[\t ]*([^\r\n]*)"#,
        options: [.caseInsensitive]
    )
    private static let visibilityPropertyExpression = try! NSRegularExpression(
        pattern: #"^:VISIBILITY:[\t ]*(folded|children|content|all|showall)(?:[\t ]|$)"#,
        options: [.caseInsensitive]
    )
    private static let planningExpression = try! NSRegularExpression(
        pattern: #"^(?:CLOSED|DEADLINE|SCHEDULED):(?:[\t ]|$)"#,
        options: [.caseInsensitive]
    )
    private static let commentExpression = try! NSRegularExpression(
        pattern: #"^#(?:[\t ]|$)"#
    )
}
