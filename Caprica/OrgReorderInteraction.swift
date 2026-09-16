import UIKit

/// UIKit owns the long press, lift, drag session and cancellation. Only the
/// document-specific source range, insertion boundary and edit are custom.
@MainActor
final class OrgReorderInteraction: NSObject, UIDragInteractionDelegate, UIDropInteractionDelegate {
    private struct Payload {
        let source: NSRange
        let revision: Int
        let owner: UUID
    }

    private weak var textView: UITextView?
    private let folds: OrgFolding.State
    private let cache: OrgBlockParser.Cache
    var isEnabled: () -> Bool = { true }
    var performMove: ((OrgReordering.Move) -> Void)?
    private var revision = 0
    private let owner = UUID()
    private var suspendedTextDrop: UIDropInteraction?
    private let indicator = UIView()
    private var displayLink: CADisplayLink?
    private var dropSession: UIDropSession?

    init(textView: UITextView, folds: OrgFolding.State, cache: OrgBlockParser.Cache) {
        self.textView = textView
        self.folds = folds
        self.cache = cache
        super.init()
        let drag = UIDragInteraction(delegate: self)
        drag.isEnabled = true // iPhone defaults to disabled for custom views.
        textView.addInteraction(drag)
        textView.addInteraction(UIDropInteraction(delegate: self))
        indicator.backgroundColor = .tintColor
        indicator.isUserInteractionEnabled = false
        indicator.isHidden = true
        indicator.layer.cornerRadius = 1
        textView.addSubview(indicator)
    }

    func textDidChange() {
        revision += 1
        indicator.isHidden = true
    }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        guard let textView, isEnabled(), textView.isEditable,
              textView.markedTextRange == nil else { return [] }
        let point = session.location(in: textView)
        if textView.isFirstResponder, let selection = textView.selectedTextRange {
            if selection.isEmpty {
                // Leave a finger-sized target for the native caret magnifier.
                if textView.caretRect(for: selection.start).insetBy(dx: -22, dy: -12).contains(point) {
                    return []
                }
            } else {
                // Preserve the standard selection handles and selected-text drag.
                return []
            }
        }
        guard let position = textView.closestPosition(to: point) else { return [] }
        let string = textView.textStorage.mutableString
        let location = min(textView.offset(from: textView.beginningOfDocument, to: position), max(0, string.length - 1))
        guard let source = OrgReordering.sourceRange(at: location, in: string, folds: folds, cache: cache),
              let rect = lineRect(at: source.location),
              rect.insetBy(dx: -12, dy: -4).contains(point) else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = Payload(source: source, revision: revision, owner: owner)
        return [item]
    }

    func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: UIDragSession) -> UITargetedDragPreview? {
        guard let textView, let payload = item.localObject as? Payload,
              payload.owner == owner, payload.revision == revision,
              let lineRect = lineRect(at: payload.source.location) else { return nil }
        let string = textView.textStorage.mutableString
        let line = string.lineRange(for: NSRange(location: payload.source.location, length: 0))
        let label = UILabel(frame: CGRect(origin: .zero, size: lineRect.size))
        label.text = string.substring(with: line).trimmingCharacters(in: .newlines)
        label.font = OrgFolding.outlineHeading(at: line, in: string, blockStateCache: cache) != nil
            ? OrgTheme.headingFont() : textView.font
        label.textColor = textView.textColor ?? OrgTheme.textColor
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping

        // Render the text directly so the preview doesn't depend on a snapshot
        // of TextKit's backing views retaining its glyphs throughout the drag.
        // Supplying the lift preview also prevents UIKit lifting the whole editor.
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = textView.backgroundColor ?? .systemBackground
        let target = UIDragPreviewTarget(container: textView, center: CGPoint(x: lineRect.midX, y: lineRect.midY))
        return UITargetedDragPreview(view: label, parameters: parameters, target: target)
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool { true }

    func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: UIDragSession) {
        // The native text drop would insert at a character, bypassing our move.
        if let textView, let nativeDrop = textView.textDropInteraction {
            suspendedTextDrop = nativeDrop
            textView.removeInteraction(nativeDrop)
        }
    }

    func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) {
        finishTracking()
        if let textView, let suspendedTextDrop {
            textView.addInteraction(suspendedTextDrop)
        }
        suspendedTextDrop = nil
    }

    private func payload(in session: UIDropSession) -> Payload? {
        guard isEnabled(), session.localDragSession != nil, session.items.count == 1,
              let payload = session.items.first?.localObject as? Payload,
              payload.owner == owner, payload.revision == revision else { return nil }
        return payload
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        payload(in: session) != nil
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        dropSession = session
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(scrollWhileDragging))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        _ = updateDestination(session)
        // A drop within the source is simply a no-op, without a prohibited badge.
        return UIDropProposal(operation: .move)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        if let textView, let payload = payload(in: session),
           let destination = updateDestination(session),
           let move = OrgReordering.move(in: textView.textStorage.mutableString, source: payload.source, to: destination) {
            performMove?(move)
        }
        finishTracking()
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) { finishTracking() }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) { finishTracking() }

    private func finishTracking() {
        indicator.isHidden = true
        displayLink?.invalidate()
        displayLink = nil
        dropSession = nil
    }

    @objc private func scrollWhileDragging() {
        guard let textView, let session = dropSession else { return }
        let y = session.location(in: textView).y - textView.bounds.minY
        let margin: CGFloat = 48
        let distance = y < margin ? y - margin : max(0, y - textView.bounds.height + margin)
        guard distance != 0 else { return }
        let minimum = -textView.adjustedContentInset.top
        let maximum = max(minimum, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
        let delta = max(-1, min(1, distance / margin)) * 360 * CGFloat(displayLink?.duration ?? 1 / 60)
        textView.contentOffset.y = min(maximum, max(minimum, textView.contentOffset.y + delta))
        _ = updateDestination(session)
    }

    private func updateDestination(_ session: UIDropSession) -> Int? {
        indicator.isHidden = true
        guard let textView, let payload = payload(in: session),
              let position = textView.closestPosition(to: session.location(in: textView)) else { return nil }
        let string = textView.textStorage.mutableString
        let location = textView.offset(from: textView.beginningOfDocument, to: position)
        let adjusted = folds.selectionOutsideCollapsedContent(NSRange(location: location, length: 0), in: string, blockStateCache: cache)
        let line = string.lineRange(for: adjusted)
        guard let rect = lineRect(at: line.location) else { return nil }
        let below = session.location(in: textView).y >= rect.midY
        var destination = below ? NSMaxRange(line) : line.location
        // Dropping below a folded headline means after its concealed contents.
        while destination < string.length, folds.isHidden(destination) {
            destination = NSMaxRange(string.lineRange(for: NSRange(location: destination, length: 0)))
        }
        guard destination < payload.source.location || destination > NSMaxRange(payload.source) else { return nil }
        indicator.frame = CGRect(x: textView.textContainerInset.left, y: (below ? rect.maxY : rect.minY) - 1,
                                 width: textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right, height: 2)
        indicator.isHidden = false
        return destination
    }

    private func lineRect(at location: Int) -> CGRect? {
        guard let textView else { return nil }
        let string = textView.textStorage.mutableString
        let line = string.lineRange(for: NSRange(location: location, length: 0))
        let content = string.substring(with: line).trimmingCharacters(in: .newlines)
        guard let start = textView.position(from: textView.beginningOfDocument, offset: line.location),
              let end = textView.position(from: start, offset: content.utf16.count),
              let range = textView.textRange(from: start, to: end) else { return nil }
        let rects = textView.selectionRects(for: range).map(\.rect).filter { !$0.isEmpty }
        return rects.reduce(nil as CGRect?) { $0?.union($1) ?? $1 } ?? textView.caretRect(for: start)
    }
}
