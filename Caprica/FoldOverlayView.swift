//
//  FoldOverlayView.swift
//  Caprica
//

import UIKit

/// Shows Emacs-style fold markers without changing the Org text or intercepting
/// touches. The text view's fold gesture handles taps on the rendered marker.
@MainActor
final class FoldOverlayView: UIView {
    var markerOrigins: [CGPoint] = [] {
        didSet {
            guard markerOrigins != oldValue else { return }
            synchronizeLabels()
        }
    }

    private var labels: [UILabel] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func synchronizeLabels() {
        while labels.count < markerOrigins.count {
            let label = UILabel()
            label.text = "..."
            label.textColor = .secondaryLabel
            // Keyboard layout occurs inside an animation transaction. Prevent that
            // transaction from implicitly animating marker layer changes.
            label.layer.actions = [
                "bounds": NSNull(),
                "contents": NSNull(),
                "opacity": NSNull(),
                "position": NSNull()
            ]
            addSubview(label)
            labels.append(label)
        }

        for (index, label) in labels.enumerated() {
            guard index < markerOrigins.count else {
                label.isHidden = true
                continue
            }
            label.isHidden = false
            label.font = OrgTheme.headingFont
            label.sizeToFit()
            label.frame.origin = markerOrigins[index]
        }
    }
}
