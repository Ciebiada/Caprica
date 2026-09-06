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

    private struct Outline {
        let headings: [OutlineHeading]
        let documentLength: Int
        private let indicesByLocation: [Int: Int]

        init(headings: [OutlineHeading], documentLength: Int) {
            self.headings = headings
            self.documentLength = documentLength
            indicesByLocation = Dictionary(uniqueKeysWithValues: headings.indices.map {
                (headings[$0].lineRange.location, $0)
            })
        }

        func index(at location: Int) -> Int? {
            indicesByLocation[location]
        }

        func range(at index: Int) -> NSRange {
            let heading = headings[index]
            let end = headings[(index + 1)...].first { $0.level <= heading.level }?
                .lineRange.location ?? documentLength
            return NSRange(
                location: heading.lineRange.location,
                length: end - heading.lineRange.location
            )
        }

        func directChildren(of parentIndex: Int) -> [Int] {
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
        private var outlineCache: Outline?

        func reset() {
            collapsedLocations = []
            sectionCollapsedLocations = []
            childrenLocations = []
            concealedRanges = []
            hiddenRanges = []
            headingCache = [:]
            outlineCache = nil
        }

        /// Keeps folds attached to headings shifted by an edit and discards parsed
        /// boundaries that describe the pre-edit text.
        func prepareForEdit(replacing range: NSRange, with replacement: String) {
            headingCache = [:]
            outlineCache = nil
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
            let outline = outline(in: string, blockStateCache: blockStateCache)
            let headings = outline.headings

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
                        outline: outline,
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

            case .children, .content:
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
            let outline = outline(in: string, blockStateCache: blockStateCache)
            guard let index = outline.index(at: lineRange.location),
                  outline.headings[index].lineRange == lineRange,
                  let heading = OrgFolding.heading(
                      at: index,
                      in: outline,
                      string: string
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
            outline(in: string, blockStateCache: blockStateCache).headings.compactMap {
                guard !isHidden($0.lineRange.location) else { return nil }
                return heading(
                    at: $0.lineRange,
                    in: string,
                    blockStateCache: blockStateCache
                )
            }
        }

        private func outline(
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Outline {
            if let outlineCache { return outlineCache }
            let outline = OrgFolding.outline(in: string, blockStateCache: blockStateCache)
            outlineCache = outline
            return outline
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
                let hiddenRange = sectionRange(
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
                let sectionRange = sectionRange(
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
            guard sectionRange(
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
                collapseSection(
                    of: heading,
                    in: string,
                    blockStateCache: blockStateCache
                )
            }
        }

        private func sectionRange(
            of heading: Heading,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> NSRange {
            let outline = outline(in: string, blockStateCache: blockStateCache)
            let start = NSMaxRange(heading.lineRange)
            let end = outline.index(at: heading.lineRange.location).flatMap { index in
                outline.headings.indices.contains(index + 1)
                    ? outline.headings[index + 1].lineRange.location
                    : nil
            } ?? NSMaxRange(heading.contentRange)
            return NSRange(location: start, length: max(0, end - start))
        }

        private func revealAncestors(
            of selectedHeading: Heading,
            in string: NSString,
            outline: Outline,
            blockStateCache: OrgBlockParser.Cache
        ) {
            let headings = outline.headings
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
                        outline.range(at: index)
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
                for childIndex in outline.directChildren(of: ancestorIndex)
                    where childIndex != pathChildIndex {
                    concealedRanges.append(outline.range(at: childIndex))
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
            let outline = outline(in: string, blockStateCache: blockStateCache)
            guard let parentIndex = outline.index(at: parent.lineRange.location) else {
                return (false, [])
            }
            let children = outline.directChildren(of: parentIndex)
            return (children.isEmpty == false, children.compactMap {
                heading(
                    at: outline.headings[$0].lineRange,
                    in: string,
                    blockStateCache: blockStateCache
                )
            })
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

    private static func outline(
        in string: NSString,
        blockStateCache: OrgBlockParser.Cache
    ) -> Outline {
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
        return Outline(headings: headings, documentLength: string.length)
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
        let outline = outline(in: string, blockStateCache: blockStateCache)
        guard let index = outline.index(at: lineRange.location),
              outline.headings[index].lineRange == lineRange else { return nil }
        return heading(at: index, in: outline, string: string)
    }

    private static func heading(
        at index: Int,
        in outline: Outline,
        string: NSString
    ) -> Heading? {
        let outlineHeading = outline.headings[index]
        let lineRange = outlineHeading.lineRange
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

        let contentEnd = NSMaxRange(outline.range(at: index))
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
        selectionAfterHiding(
            selectedRange,
            hiddenRange: heading.contentRange,
            heading: heading,
            hiddenRangeEndsAtDocumentEnd: heading.contentEndsAtDocumentEnd
        )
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
