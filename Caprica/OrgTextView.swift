import UIKit

@MainActor
final class OrgTextView: UITextView {
    var willLayout: (() -> Void)?
    var didLayout: (() -> Void)?
    var preservesExpandedSection = false
    var revealSourceCaret: (() -> Void)?
    private(set) var isMovingFloatingCursor = false

    override func beginFloatingCursor(at point: CGPoint) {
        isMovingFloatingCursor = true
        super.beginFloatingCursor(at: point)
    }

    override func endFloatingCursor() {
        super.endFloatingCursor()
        isMovingFloatingCursor = false
    }

    var isMovingSelection: Bool {
        isMovingFloatingCursor || (gestureRecognizers ?? []).contains {
            $0.state == .began || $0.state == .changed
        }
    }

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        guard !preservesExpandedSection else { return }
        revealSourceCaret?()
        var verticalRect = rect
        verticalRect.origin.x = 0
        verticalRect.size.width = bounds.width
        super.scrollRectToVisible(verticalRect, animated: animated)
    }

    override var contentOffset: CGPoint {
        get { super.contentOffset }
        set { super.contentOffset = CGPoint(x: 0, y: newValue.y) }
    }

    override var contentSize: CGSize {
        get { super.contentSize }
        set { super.contentSize = CGSize(width: bounds.width, height: newValue.height) }
    }

    override func layoutSubviews() {
        willLayout?()
        super.layoutSubviews()
        didLayout?()
    }
}
