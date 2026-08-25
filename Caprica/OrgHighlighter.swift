//
//  OrgHighlighter.swift
//  Caprica
//

import UIKit

/// Turns a single line of Org text into the attributes that line should render with.
///
/// Every rule here is decided by the line alone, which is what lets the text view
/// style one paragraph at a time instead of rescanning the document on each keypress.
/// Constructs that span lines — `#+BEGIN_SRC` blocks, drawers — will need the state
/// entering the line threaded in as a second parameter.
@MainActor
enum OrgHighlighter {
    struct Style {
        let range: NSRange
        let attributes: [NSAttributedString.Key: Any]
    }

    /// Builds the paragraph TextKit should lay out for `range`, or nil to let it use
    /// the text storage's own attributes when the line needs no styling.
    ///
    /// Styling is delivered here rather than written into the text storage, so it
    /// stays out of undo and out of anything the reader copies. It has to be here
    /// rather than in `NSTextLayoutManager`'s rendering attributes, which reach
    /// drawing but not layout metrics: text styled that way is measured in the
    /// document's own font and lays out at the wrong size.
    static func styledParagraph(for range: NSRange, in textStorage: NSTextStorage) -> NSTextParagraph? {
        // Read the line as plain characters first. Most paragraphs style nothing, and
        // this way they never pay for a copy of their attribute runs.
        let styles = styles(inLine: textStorage.mutableString.substring(with: range))
        guard !styles.isEmpty else { return nil }

        let styled = NSMutableAttributedString(
            attributedString: textStorage.attributedSubstring(from: range)
        )
        for style in styles {
            styled.addAttributes(style.attributes, range: style.range)
        }
        return NSTextParagraph(attributedString: styled)
    }

    static func styles(inLine line: String) -> [Style] {
        let nsLine = line as NSString
        guard let match = headingExpression.firstMatch(
            in: line,
            range: NSRange(location: 0, length: nsLine.length)
        ) else {
            return []
        }

        // Org colours the whole headline, stars included, by depth.
        var styles = [
            Style(
                range: match.range,
                attributes: [
                    .font: OrgTheme.headingFont,
                    .foregroundColor: OrgTheme.color(forHeadingLevel: match.range(at: 1).length)
                ]
            )
        ]

        let keywordRange = match.range(at: 2)
        if keywordRange.location != NSNotFound {
            let isDone = nsLine.substring(with: keywordRange) == "DONE"
            styles.append(Style(
                range: keywordRange,
                attributes: [.foregroundColor: isDone ? OrgTheme.doneColor : OrgTheme.todoColor]
            ))
        }

        return styles
    }

    /// A headline: leading stars, then whitespace or the end of the line, optionally
    /// followed by a task keyword. The lookahead is what stops `*bold*` and a headline
    /// titled `TODOs` from matching. `.` never matches a line terminator, so the match
    /// stops short of the paragraph's line break rather than having to trim it.
    private static let headingExpression = try! NSRegularExpression(
        pattern: #"(?m)^(\*+)(?=[\t ]|$)(?:[\t ]+(TODO|DONE)(?=[\t ]|$))?.*"#
    )
}
