import UIKit

/// Horizontal positions belong to source blocks, never to the document scroll view.
@MainActor
final class OrgSourceScrolling {
    private var ranges: [NSRange]?
    private var offsets: [Int: CGFloat] = [:]
    private var widths: [Int: CGFloat] = [:]
    private var measuredFont: UIFont?

    func reset() {
        ranges = nil
        offsets.removeAll()
        widths.removeAll()
    }

    func prepareEdit(_ range: NSRange, replacementLength: Int) {
        let delta = replacementLength - range.length
        var shifted: [Int: CGFloat] = [:]
        for (start, offset) in offsets {
            if start <= range.location {
                shifted[start] = offset
            } else if start >= NSMaxRange(range) {
                shifted[start + delta] = offset
            }
        }
        offsets = shifted
        ranges = nil
        widths.removeAll()
    }

    func block(at location: Int, in string: NSString, cache: OrgBlockParser.Cache) -> NSRange? {
        guard location >= 0, location < string.length else { return nil }
        if ranges == nil {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            guard case .sourceBody = OrgBlockParser.paragraph(
                for: paragraph, in: string, cache: cache
            ) else { return nil }
            var blocks: [NSRange] = []
            var position = 0
            while position < string.length {
                let paragraph = string.paragraphRange(for: NSRange(location: position, length: 0))
                if case .sourceBody = OrgBlockParser.paragraph(for: paragraph, in: string, cache: cache) {
                    if let last = blocks.last, NSMaxRange(last) == paragraph.location {
                        blocks[blocks.count - 1].length += paragraph.length
                    } else {
                        blocks.append(paragraph)
                    }
                }
                position = NSMaxRange(paragraph)
            }
            ranges = blocks
        }
        return ranges?.first { NSLocationInRange(location, $0) }
    }

    func offset(for block: NSRange) -> CGFloat { offsets[block.location] ?? 0 }

    @discardableResult
    func setOffset(_ value: CGFloat, for block: NSRange, maximum: CGFloat) -> Bool {
        let value = min(maximum, max(0, value))
        guard abs(value - offset(for: block)) > 0.1 else { return false }
        offsets[block.location] = value
        return true
    }

    func maximumOffset(for block: NSRange, in string: NSString, viewportWidth: CGFloat) -> CGFloat {
        let font = OrgTheme.sourceBlockFont
        if measuredFont != font {
            measuredFont = font
            widths.removeAll()
        }
        if let width = widths[block.location] { return max(0, width - viewportWidth) }
        let text = NSAttributedString(string: string.substring(with: block), attributes: [
            .font: font,
            .paragraphStyle: OrgTheme.bodyParagraphStyle
        ])
        let width = ceil(text.size().width) + 3 // room for the insertion caret
        widths[block.location] = width
        return max(0, width - viewportWidth)
    }
}
