import UIKit

/// Give each paragraph its own available width. UITextView updates its container
/// geometry during layout, so a one-time assignment to `size` is not sufficient.
@MainActor
final class OrgTextContainer: NSTextContainer {
    static let sourceWidth: CGFloat = 1_000_000
    var viewportWidth: CGFloat = 320
    /// Nil keeps normal wrapping; a value lays out a source line at that offset.
    var sourceOffset: ((Int) -> CGFloat?)?

    override var size: CGSize {
        get { super.size }
        set { super.size = CGSize(width: Self.sourceWidth, height: newValue.height) }
    }

    override func lineFragmentRect(
        forProposedRect proposedRect: CGRect,
        at characterIndex: Int,
        writingDirection baseWritingDirection: NSWritingDirection,
        remaining remainingRect: UnsafeMutablePointer<CGRect>?
    ) -> CGRect {
        var proposed = proposedRect
        if let offset = sourceOffset?(characterIndex) {
            // Moving the actual line origin keeps UIKit caret/selection hit testing
            // aligned with the rendered text, including keyboard cursor dragging.
            remainingRect?.pointee = .zero
            proposed.origin.x = -offset
            proposed.size.width = Self.sourceWidth
            return proposed
        }
        proposed.size.width = max(0, viewportWidth - proposed.minX)
        return super.lineFragmentRect(
            forProposedRect: proposed,
            at: characterIndex,
            writingDirection: baseWritingDirection,
            remaining: remainingRect
        )
    }
}
