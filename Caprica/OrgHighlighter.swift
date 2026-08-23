//
//  OrgHighlighter.swift
//  Caprica
//

import UIKit

@MainActor
enum OrgHighlighter {
    struct Style {
        let range: NSRange
        let attributes: [NSAttributedString.Key: Any]
    }

    static func styles(in text: String) -> [Style] {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var styles: [Style] = []

        headingExpression.enumerateMatches(in: text, range: fullRange) { match, _, _ in
            guard let match else { return }
            let markerRange = match.range(at: 1)
            let level = markerRange.length
            let headingRange = match.range(at: 0)

            styles.append(Style(
                range: headingRange,
                attributes: [.font: headingFont(for: level)]
            ))
            styles.append(Style(
                range: markerRange,
                attributes: [.foregroundColor: UIColor.secondaryLabel]
            ))
        }

        taskExpression.enumerateMatches(in: text, range: fullRange) { match, _, _ in
            guard let match else { return }
            let keywordRange = match.range(at: 1)
            let keyword = nsText.substring(with: keywordRange)
            styles.append(Style(
                range: keywordRange,
                attributes: [
                    .foregroundColor: keyword == "DONE" ? UIColor.systemGreen : UIColor.systemOrange
                ]
            ))
        }

        return styles
    }

    private static let headingExpression = try! NSRegularExpression(
        pattern: #"(?m)^(\*+)[\t ]+.*$"#
    )

    private static let taskExpression = try! NSRegularExpression(
        pattern: #"(?m)^\*+[\t ]+(TODO|DONE)(?=[\t ]|$)"#
    )

    private static func headingFont(for level: Int) -> UIFont {
        let textStyle: UIFont.TextStyle = switch level {
        case 1: .title2
        case 2: .title3
        default: .headline
        }
        let font = UIFont.preferredFont(forTextStyle: textStyle)
        return UIFont(descriptor: font.fontDescriptor.withSymbolicTraits(.traitBold) ?? font.fontDescriptor,
                      size: font.pointSize)
    }
}
