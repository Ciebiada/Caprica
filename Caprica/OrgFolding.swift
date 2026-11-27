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
        var lineRange: NSRange
        let level: Int
        let hasLineBreak: Bool

        var markerRange: NSRange { NSRange(location: lineRange.location, length: level) }
    }

    private struct Outline {
        let headings: [OutlineHeading]
        let documentLength: Int
        private let indicesByLocation: [Int: Int]
        private let subtreeEnds: [Int]

        init(headings: [OutlineHeading], documentLength: Int) {
            self.headings = headings
            self.documentLength = documentLength
            indicesByLocation = Dictionary(uniqueKeysWithValues: headings.indices.map {
                (headings[$0].lineRange.location, $0)
            })
            var ends = Array(repeating: documentLength, count: headings.count)
            var stack: [Int] = []
            for index in headings.indices {
                while let previous = stack.last,
                      headings[previous].level >= headings[index].level {
                    ends[previous] = headings[index].lineRange.location
                    stack.removeLast()
                }
                stack.append(index)
            }
            subtreeEnds = ends
        }

        func index(at location: Int) -> Int? {
            indicesByLocation[location]
        }

        /// How many headings start at or before `location`.
        func count(atOrBefore location: Int) -> Int {
            var lower = 0
            var upper = headings.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if headings[middle].lineRange.location <= location {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return lower
        }

        func range(at index: Int) -> NSRange {
            let heading = headings[index]
            return NSRange(
                location: heading.lineRange.location,
                length: subtreeEnds[index] - heading.lineRange.location
            )
        }

        func shifted(replacing range: NSRange, by delta: Int) -> Outline {
            guard delta != 0 else { return self }
            return Outline(
                headings: headings.map { heading in
                    var heading = heading
                    if NSMaxRange(range) <= heading.lineRange.location {
                        heading.lineRange.location += delta
                    } else if range.location < NSMaxRange(heading.lineRange)
                        || (!heading.hasLineBreak && range.location == NSMaxRange(heading.lineRange)) {
                        heading.lineRange.length += delta
                    }
                    return heading
                },
                documentLength: documentLength + delta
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
        struct Snapshot {
            fileprivate var collapsed: Set<Int>
            fileprivate var sections: Set<Int>
            fileprivate var children: Set<Int>
            fileprivate var concealed: [NSRange]

            func moving(_ move: OrgReordering.Move) -> Snapshot {
                Snapshot(
                    collapsed: Set(collapsed.map { move.location(afterMoving: $0) }),
                    sections: Set(sections.map { move.location(afterMoving: $0) }),
                    children: Set(children.map { move.location(afterMoving: $0) }),
                    concealed: concealed.flatMap { move.ranges(afterMoving: $0) }
                )
            }
        }

        func snapshot() -> Snapshot {
            Snapshot(collapsed: collapsedLocations, sections: sectionCollapsedLocations,
                     children: childrenLocations, concealed: concealedRanges)
        }

        func restore(_ snapshot: Snapshot) {
            collapsedLocations = snapshot.collapsed
            sectionCollapsedLocations = snapshot.sections
            childrenLocations = snapshot.children
            concealedRanges = snapshot.concealed
            outlineCache = nil
            hiddenRanges = []
            hiddenRangesNeedRefresh = true
        }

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
        private var outlineCache: Outline?
        private var hiddenRangesNeedRefresh = false

        var hasFoldMarkers: Bool {
            !collapsedLocations.isEmpty || !sectionCollapsedLocations.isEmpty
        }

        func reset() {
            collapsedLocations = []
            sectionCollapsedLocations = []
            childrenLocations = []
            concealedRanges = []
            hiddenRanges = []
            outlineCache = nil
            hiddenRangesNeedRefresh = false
        }

        /// Keeps cached outline and folding offsets when an edit cannot alter Org
        /// structure. Structural edits discard the outline and rebuild it once.
        func prepareForEdit(
            replacing range: NSRange,
            with replacement: String,
            structureChanged: Bool = true
        ) {
            let delta = replacement.utf16.count - range.length
            if structureChanged {
                outlineCache = nil
                hiddenRangesNeedRefresh = true
            } else {
                outlineCache = outlineCache?.shifted(replacing: range, by: delta)
            }
            // Replacing a whole headline while preserving its stars keeps its fold.
            let headingEditRange = structureChanged
                ? range
                : NSRange(location: NSMaxRange(range), length: 0)
            collapsedLocations = shifted(
                collapsedLocations,
                replacing: headingEditRange,
                by: delta
            )
            sectionCollapsedLocations = shifted(
                sectionCollapsedLocations,
                replacing: headingEditRange,
                by: delta
            )
            childrenLocations = shifted(
                childrenLocations,
                replacing: headingEditRange,
                by: delta
            )
            if structureChanged {
                concealedRanges.removeAll {
                    range.location < NSMaxRange($0) && NSMaxRange(range) > $0.location
                }
            }
            concealedRanges = shifted(concealedRanges, replacing: range, by: delta)
            hiddenRanges = shifted(hiddenRanges, replacing: range, by: delta)
        }

        private func shifted(
            _ ranges: [NSRange],
            replacing editRange: NSRange,
            by delta: Int
        ) -> [NSRange] {
            ranges.compactMap { range in
                if NSMaxRange(editRange) <= range.location {
                    return NSRange(location: range.location + delta, length: range.length)
                }
                if editRange.location >= NSMaxRange(range) { return range }
                let start = min(range.location, editRange.location)
                let end = NSMaxRange(range) >= NSMaxRange(editRange)
                    ? NSMaxRange(range) + delta
                    : editRange.location
                return end > start ? NSRange(location: start, length: end - start) : nil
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
            guard let range = hiddenRange(atOrAfter: location) else { return false }
            return range.location <= location
        }

        /// Returns the final visible character in a subtree. In CHILDREN views the
        /// subtree may end in a folded child's body, so its raw end offset is not a
        /// useful scrolling target.
        func lastVisibleLocation(in range: NSRange) -> Int? {
            guard range.length > 0 else { return nil }
            var location = NSMaxRange(range) - 1
            while let hiddenRange = hiddenRange(atOrAfter: location),
                  hiddenRange.location <= location {
                guard hiddenRange.location > range.location else { return nil }
                location = hiddenRange.location - 1
            }
            return location
        }

        private func hiddenRange(atOrAfter location: Int) -> NSRange? {
            var lower = 0
            var upper = hiddenRanges.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if NSMaxRange(hiddenRanges[middle]) <= location {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return lower < hiddenRanges.count ? hiddenRanges[lower] : nil
        }

        private func intersectsHiddenContent(_ selection: NSRange, documentLength: Int) -> Bool {
            if selection.length == 0 {
                return isHidden(selection.location)
                    || (selection.location == documentLength
                        && hiddenRanges.last.map(NSMaxRange) == documentLength)
            }
            return hiddenRange(atOrAfter: selection.location).map {
                $0.location < NSMaxRange(selection)
            } ?? false
        }

        func collapse(_ heading: Heading) {
            hiddenRangesNeedRefresh = true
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
            hiddenRangesNeedRefresh = true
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
            let outline = outline(in: string, blockStateCache: blockStateCache)
            guard let index = outline.index(at: lineRange.location),
                  outline.headings[index].lineRange == lineRange else {
                return nil
            }
            return OrgFolding.heading(at: index, in: outline, string: string)
        }

        func heading(
            at location: Int,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Heading? {
            let outline = outline(in: string, blockStateCache: blockStateCache)
            guard let index = outline.index(at: location) else { return nil }
            return OrgFolding.heading(at: index, in: outline, string: string)
        }

        /// The deepest foldable heading whose subtree contains the caret. This lets
        /// toolbar commands operate from body text as well as from the headline.
        func heading(
            containing location: Int,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Heading? {
            let outline = outline(in: string, blockStateCache: blockStateCache)
            for index in outline.headings.indices.reversed()
            where outline.headings[index].lineRange.location <= location {
                let end = NSMaxRange(outline.range(at: index))
                guard location < end || (location == string.length && location == end) else {
                    continue
                }
                if let heading = OrgFolding.heading(at: index, in: outline, string: string) {
                    return heading
                }
            }
            return nil
        }

        /// The level of the heading whose section holds `location`: a headline's own
        /// level, and zero before the first heading.
        func outlineLevel(
            at location: Int,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Int {
            let outline = outline(in: string, blockStateCache: blockStateCache)
            let count = outline.count(atOrBefore: location)
            return count > 0 ? outline.headings[count - 1].level : 0
        }

        /// Where the first heading after `location` starts, or the document's end.
        func nextHeadingLocation(
            after location: Int,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> Int {
            let outline = outline(in: string, blockStateCache: blockStateCache)
            let count = outline.count(atOrBefore: location)
            return count < outline.headings.count
                ? outline.headings[count].lineRange.location
                : string.length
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
            if selectedRange.length > 0 {
                return selectionAtVisibleBoundaries(
                    selectedRange,
                    in: string,
                    blockStateCache: blockStateCache
                )
            }
            return collapsedSelection(
                containing: selectedRange,
                in: string,
                blockStateCache: blockStateCache
            )?.adjusted ?? selectedRange
        }

        /// Visible folded headings starting at or before `end`, each paired with
        /// the range its fold conceals.
        private func concealedRegions(
            upTo end: Int,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> [(heading: Heading, hidden: NSRange)] {
            guard hasFoldMarkers else { return [] }
            return visibleCollapsedHeadings(in: string, blockStateCache: blockStateCache)
                .prefix { $0.lineRange.location <= end }
                .map { heading in
                    let hidden = collapsedLocations.contains(heading.lineRange.location)
                        ? heading.contentRange
                        : sectionRange(of: heading, in: string, blockStateCache: blockStateCache)
                    return (heading, hidden)
                }
        }

        /// Keep both UIKit selection handles on visible text. A line selection may
        /// end just after the headline's newline, which is already concealed.
        private func selectionAtVisibleBoundaries(
            _ selection: NSRange,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> NSRange {
            var start = selection.location
            var end = NSMaxRange(selection)
            for (heading, hidden) in concealedRegions(
                upTo: end, in: string, blockStateCache: blockStateCache
            ) {
                if start >= hidden.location && start < NSMaxRange(hidden) {
                    start = heading.lineRange.location
                }
                if end >= hidden.location
                    && (end < NSMaxRange(hidden)
                        || (NSMaxRange(hidden) == string.length && end == NSMaxRange(hidden))) {
                    end = NSMaxRange(heading.headlineRange)
                }
            }
            return NSRange(location: start, length: end - start)
        }

        /// A visible folded headline represents its entire hidden entry when it is
        /// selected. Expand the document range only when acting on the selection;
        /// storing this range in UITextView would hide the trailing selection handle.
        func selectionIncludingCollapsedContent(
            _ selection: NSRange,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> NSRange {
            var start = selection.location
            var end = NSMaxRange(selection)
            for (heading, hidden) in concealedRegions(
                upTo: end, in: string, blockStateCache: blockStateCache
            ) where hidden.length > 0 {
                if start >= hidden.location && start < NSMaxRange(hidden) {
                    start = heading.lineRange.location
                }
                if end > hidden.location && end < NSMaxRange(hidden) {
                    end = NSMaxRange(hidden)
                }
                // Selecting the whole visible headline, with or without its Org
                // prefix, also selects the subtree represented by the fold marker.
                let titleStart = OrgHeading(string.substring(with: heading.headlineRange))
                    .map { heading.headlineRange.location + NSMaxRange($0.prefixRange) }
                    ?? NSMaxRange(heading.markerRange)
                if start <= titleStart,
                   end >= NSMaxRange(heading.headlineRange),
                   start < end {
                    start = min(start, heading.lineRange.location)
                    end = max(end, NSMaxRange(hidden))
                }
            }
            return NSRange(location: start, length: end - start)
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

        /// Navigation exposes only the path to the destination. Unlike an edit,
        /// it must not expand the destination headline or unrelated descendants.
        func revealLinkDestination(
            at location: Int,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) {
            _ = refresh(in: string, blockStateCache: blockStateCache)
            guard isHidden(location),
                  let owner = heading(containing: location, in: string, blockStateCache: blockStateCache)
            else { return }
            hiddenRangesNeedRefresh = true
            revealAncestors(
                of: owner, in: string,
                outline: outline(in: string, blockStateCache: blockStateCache),
                blockStateCache: blockStateCache
            )
            if NSLocationInRange(location, owner.lineRange) {
                // The headline was hidden by an ancestor. Keep its body hidden.
                collapse(owner)
            } else {
                collapsedLocations.remove(owner.lineRange.location)
                sectionCollapsedLocations.remove(owner.lineRange.location)
                childrenLocations.remove(owner.lineRange.location)
                concealedRanges.removeAll { NSLocationInRange(location, $0) }
            }
        }

        private func collapsedSelection(
            containing selectedRange: NSRange,
            in string: NSString,
            blockStateCache: OrgBlockParser.Cache
        ) -> (heading: Heading, adjusted: NSRange)? {
            // Most caret moves stay in visible text. Only resolve fold owners when
            // the selection actually intersects a hidden range.
            guard hiddenRangesNeedRefresh
                || intersectsHiddenContent(selectedRange, documentLength: string.length) else {
                return nil
            }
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
            guard hiddenRangesNeedRefresh else { return nil }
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
            hiddenRangesNeedRefresh = false
            guard hiddenRanges != oldRanges else { return nil }

            let changedRanges = oldRanges + hiddenRanges
            guard let start = changedRanges.map(\.location).min(),
                  let end = changedRanges.map(NSMaxRange).max() else {
                return nil
            }
            return NSRange(location: start, length: end - start)
        }

        private func clearVisibility(in heading: Heading) {
            hiddenRangesNeedRefresh = true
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
                OrgFolding.heading(at: $0, in: outline, string: string)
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

        let contentEnd = NSMaxRange(outline.range(at: index))
        let contentRange = NSRange(
            location: contentStart,
            length: contentEnd - contentStart
        )
        guard contentRange.length > 0 else { return nil }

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
              let heading = OrgHeading(string.substring(with: lineRange)) else {
            return nil
        }
        return OutlineHeading(
            lineRange: lineRange,
            level: heading.markerRange.length,
            hasLineBreak: [10, 13].contains(string.character(at: NSMaxRange(lineRange) - 1))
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
