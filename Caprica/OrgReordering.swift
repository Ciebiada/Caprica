import Foundation

/// A move is a rotation of two adjacent spans, represented as one undoable edit.
enum OrgReordering {
    struct Move {
        let edit: OrgEditing.Edit
        let first: NSRange
        let second: NSRange
        let transferredBreakLength: Int

        func location(afterMoving location: Int) -> Int {
            if NSLocationInRange(location, first) {
                let offset = location - first.location
                let contentLength = first.length - transferredBreakLength
                if offset >= contentLength {
                    return first.location + second.length + offset - contentLength
                }
                return first.location + second.length + transferredBreakLength
                    + offset
            }
            if NSLocationInRange(location, second) {
                return first.location + location - second.location
            }
            return location
        }

        func ranges(afterMoving range: NSRange) -> [NSRange] {
            let boundaries = [range.location, first.location,
                              NSMaxRange(first) - transferredBreakLength, second.location,
                              NSMaxRange(second), NSMaxRange(range)]
                .filter { $0 >= range.location && $0 <= NSMaxRange(range) }
                .sorted()
            return zip(boundaries, boundaries.dropFirst()).compactMap { start, end in
                guard end > start else { return nil }
                let mappedStart = location(afterMoving: start)
                let mappedEnd = location(afterMoving: end - 1) + 1
                return mappedEnd > mappedStart
                    ? NSRange(location: mappedStart, length: mappedEnd - mappedStart) : nil
            }
        }
    }

    static func sourceRange(
        at location: Int, in string: NSString, folds: OrgFolding.State,
        cache: OrgBlockParser.Cache
    ) -> NSRange? {
        guard location >= 0, location < string.length, !folds.isHidden(location) else { return nil }
        let line = string.lineRange(for: NSRange(location: location, length: 0))
        if let heading = folds.heading(at: line, in: string, blockStateCache: cache) {
            return NSUnionRange(heading.lineRange, heading.contentRange)
        }
        return line
    }

    static func move(in string: NSString, source: NSRange, to destination: Int) -> Move? {
        guard source.length > 0, source.location >= 0, NSMaxRange(source) <= string.length,
              destination >= 0, destination <= string.length,
              destination < source.location || destination > NSMaxRange(source),
              string.lineRange(for: NSRange(location: source.location, length: 0)).location == source.location,
              NSMaxRange(source) == string.length || string.lineRange(for: NSRange(location: NSMaxRange(source), length: 0)).location == NSMaxRange(source),
              destination == string.length || string.lineRange(for: NSRange(location: destination, length: 0)).location == destination
        else { return nil }

        let first = destination < source.location
            ? NSRange(location: destination, length: source.location - destination) : source
        let second = destination < source.location ? source
            : NSRange(location: NSMaxRange(source), length: destination - NSMaxRange(source))
        var left = string.substring(with: first)
        var right = string.substring(with: second)
        var breakLength = 0
        // Keep the document's missing final newline, without joining two lines.
        if let last = right.utf16.last, ![10, 13, 0x2028, 0x2029].contains(last) {
            let separator = left.hasSuffix("\r\n") ? "\r\n" : String(left.suffix(1))
            guard separator.unicodeScalars.allSatisfy({ CharacterSet.newlines.contains($0) }) else { return nil }
            breakLength = separator.utf16.count
            left.removeLast()
            right += separator
        }
        let movedStart = destination < source.location ? destination
            : first.location + second.length + breakLength
        return Move(
            edit: OrgEditing.Edit(range: NSUnionRange(first, second), replacement: right + left,
                                  selectedRange: NSRange(location: movedStart, length: 0)),
            first: first, second: second, transferredBreakLength: breakLength
        )
    }
}
