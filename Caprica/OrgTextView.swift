import UIKit

@MainActor
final class OrgTextView: UITextView {
    var willLayout: (() -> Void)?
    var didLayout: (() -> Void)?
    var preservesExpandedSection = false
    var selectionForAction: ((NSRange) -> NSRange)?
    var deleteSelectionForCut: ((NSRange) -> Void)?
    private(set) var isMovingFloatingCursor = false

    /// The range a copy or cut acts on when it differs from what is visibly selected.
    private var expandedActionRange: NSRange? {
        guard let range = selectionForAction?(selectedRange),
              range != selectedRange, range.length > 0 else { return nil }
        return range
    }

    override func copy(_ sender: Any?) {
        guard let range = expandedActionRange else { return super.copy(sender) }
        UIPasteboard.general.string = textStorage.mutableString.substring(with: range)
    }

    override func cut(_ sender: Any?) {
        guard isEditable, let range = expandedActionRange,
              let deleteSelectionForCut else { return super.cut(sender) }
        UIPasteboard.general.string = textStorage.mutableString.substring(with: range)
        deleteSelectionForCut(range)
    }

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
        super.scrollRectToVisible(rect, animated: animated)
    }

    override func layoutSubviews() {
        willLayout?()
        super.layoutSubviews()
        didLayout?()
    }
}
