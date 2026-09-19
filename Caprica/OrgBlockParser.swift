//
//  OrgBlockParser.swift
//  Caprica
//

import Foundation

/// Recognises the supported multiline Org blocks and tracks their state as TextKit
/// requests paragraphs. Presentation remains the highlighter's responsibility.
enum OrgBlockParser {
    enum Paragraph {
        case ordinary
        case delimiter(prefixRange: NSRange)
        case sourceBody
        case quoteBody
    }

    struct EditImpact {
        let paragraphStart: Int
        let delimitersChanged: Bool
        let structureChanged: Bool
        var todoKeywordsChanged: Bool = false
    }

    /// Checkpoints the state entering paragraphs already visited by TextKit. Scrolling
    /// forward parses each paragraph once; out-of-order requests resume from the
    /// nearest checkpoint found with a binary search.
    final class Cache {
        private struct Checkpoint {
            let location: Int
            let state: Kind?
        }

        private var checkpoints = [Checkpoint(location: 0, state: nil)]
        private(set) var scannedParagraphs = 0
        private var cachedTodoKeywords: OrgTodoKeywords?

        func todoKeywords(in string: NSString) -> OrgTodoKeywords {
            if let cachedTodoKeywords { return cachedTodoKeywords }
            let keywords = OrgTodoKeywords.parse(in: string, blockStateCache: self)
            cachedTodoKeywords = keywords
            return keywords
        }

        func reset() {
            cachedTodoKeywords = nil
            checkpoints = [Checkpoint(location: 0, state: nil)]
            scannedParagraphs = 0
        }

        /// Checkpoint offsets and states at or after an edited paragraph are no longer
        /// reliable. Earlier checkpoints remain valid and avoid a full rescan.
        func invalidate(from location: Int) {
            cachedTodoKeywords = nil
            let firstInvalid = lowerBound(for: max(0, location))
            checkpoints.removeSubrange(firstInvalid...)
            if checkpoints.isEmpty {
                checkpoints.append(Checkpoint(location: 0, state: nil))
            }
        }

        fileprivate func state(before location: Int, in string: NSString) -> Kind? {
            let requestedLocation = min(max(0, location), string.length)
            let insertionPoint = lowerBound(for: requestedLocation + 1)
            var checkpointIndex = max(0, insertionPoint - 1)
            var scanLocation = checkpoints[checkpointIndex].location
            var state = checkpoints[checkpointIndex].state

            while scanLocation < requestedLocation {
                let lineRange = string.lineRange(
                    for: NSRange(location: scanLocation, length: 0)
                )
                let scannedRange = NSIntersectionRange(
                    lineRange,
                    NSRange(
                        location: scanLocation,
                        length: requestedLocation - scanLocation
                    )
                )
                guard scannedRange.length > 0 else { break }

                state = transition(
                    state,
                    across: delimiter(inLine: string.substring(with: scannedRange))
                )
                scannedParagraphs += 1

                scanLocation = NSMaxRange(scannedRange)
                checkpointIndex += 1
                checkpoints.insert(
                    Checkpoint(location: scanLocation, state: state),
                    at: checkpointIndex
                )
            }
            return state
        }

        private func lowerBound(for location: Int) -> Int {
            var lower = 0
            var upper = checkpoints.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if checkpoints[middle].location < location {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return lower
        }
    }

    static func paragraph(
        for range: NSRange,
        in string: NSString,
        cache: Cache
    ) -> Paragraph {
        let state = cache.state(before: range.location, in: string)
        let lineDelimiter = delimiter(inLine: string.substring(with: range))

        if let state {
            if let lineDelimiter,
               lineDelimiter.action == .end,
               lineDelimiter.kind == state {
                return .delimiter(prefixRange: lineDelimiter.prefixRange)
            }
            return state == .source ? .sourceBody : .quoteBody
        }

        if let lineDelimiter, lineDelimiter.action == .begin {
            return .delimiter(prefixRange: lineDelimiter.prefixRange)
        }
        return .ordinary
    }

    /// Analyses only the edited paragraphs. If their delimiter sequence changes, the
    /// controller conservatively rebuilds following presentation; those edits are rare
    /// enough that proving whether their net state changed is needless complexity.
    static func editImpact(
        in string: NSString,
        replacing range: NSRange,
        with replacement: String
    ) -> EditImpact {
        guard range.location <= string.length, NSMaxRange(range) <= string.length else {
            return EditImpact(paragraphStart: 0, delimitersChanged: true, structureChanged: true)
        }

        let probeStart = range.location > 0 ? range.location - 1 : 0
        let probeEnd = min(string.length, NSMaxRange(range) + 1)
        let affectedRange = string.lineRange(
            for: NSRange(location: probeStart, length: probeEnd - probeStart)
        )
        let oldSlice = string.substring(with: affectedRange) as NSString
        let newSlice = NSMutableString(string: oldSlice)
        newSlice.replaceCharacters(
            in: NSRange(
                location: range.location - affectedRange.location,
                length: range.length
            ),
            with: replacement
        )

        // The delimiter probe can include the preceding line. Compare the heading
        // on the edited line, especially when inserting or deleting its first star.
        let lineStart = string.lineRange(for: NSRange(location: range.location, length: 0)).location
            - affectedRange.location
        let oldHeading = OrgHeading(oldSlice.substring(from: lineStart))
        let newHeading = OrgHeading(newSlice.substring(from: lineStart))
        let delimitersChanged = delimiterSequence(in: oldSlice) != delimiterSequence(in: newSlice)
        let editedText = string.substring(with: range)
        let structureChanged = delimitersChanged || editedText.contains("\n") || editedText.contains("\r")
            || replacement.contains("\n") || replacement.contains("\r")
            || oldHeading?.markerRange != newHeading?.markerRange
        return EditImpact(
            paragraphStart: affectedRange.location,
            delimitersChanged: delimitersChanged,
            structureChanged: structureChanged,
            todoKeywordsChanged: OrgTodoKeywords.directives(in: oldSlice)
                != OrgTodoKeywords.directives(in: newSlice)
        )
    }

    fileprivate enum Kind: Equatable {
        case source
        case quote
    }

    private enum Action {
        case begin
        case end
    }

    private struct Delimiter {
        let action: Action
        let kind: Kind
        let prefixRange: NSRange
    }

    private struct DelimiterIdentity: Equatable {
        let action: Action
        let kind: Kind
    }

    private static func delimiter(inLine line: String) -> Delimiter? {
        let nsLine = line as NSString
        guard let match = delimiterExpression.firstMatch(
            in: line,
            range: NSRange(location: 0, length: nsLine.length)
        ) else { return nil }

        return Delimiter(
            action: nsLine.substring(with: match.range(at: 3)).lowercased() == "begin"
                ? .begin : .end,
            kind: nsLine.substring(with: match.range(at: 4)).lowercased() == "src"
                ? .source : .quote,
            prefixRange: match.range(at: 2)
        )
    }

    private static func transition(_ state: Kind?, across delimiter: Delimiter?) -> Kind? {
        guard let delimiter else { return state }
        if state == nil, delimiter.action == .begin {
            return delimiter.kind
        }
        if state == delimiter.kind, delimiter.action == .end {
            return nil
        }
        return state
    }

    private static func delimiterSequence(in string: NSString) -> [DelimiterIdentity] {
        var result: [DelimiterIdentity] = []
        var location = 0
        while location < string.length {
            let lineRange = string.lineRange(for: NSRange(location: location, length: 0))
            if let delimiter = delimiter(inLine: string.substring(with: lineRange)) {
                result.append(DelimiterIdentity(action: delimiter.action, kind: delimiter.kind))
            }
            location = NSMaxRange(lineRange)
        }
        return result
    }

    private static let delimiterExpression = try! NSRegularExpression(
        pattern: #"^([\t ]*)(#\+(begin|end)_)(src|quote)(?=[\t \r\n]|$)"#,
        options: [.caseInsensitive]
    )
}
