//
//  FileViewController.swift
//  Caprica
//

import UIKit

@MainActor
private final class OrgTextView: UITextView {
    var didLayout: (() -> Void)?
    var foldActions: (() -> [UIAccessibilityCustomAction])?

    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { foldActions?() ?? super.accessibilityCustomActions }
        set { super.accessibilityCustomActions = newValue }
    }
}

@MainActor
final class FileViewController: UIViewController, UITextViewDelegate, OrgDocumentDelegate,
                                @preconcurrency NSTextContentStorageDelegate,
                                UIGestureRecognizerDelegate {
    /// The edits that undo one applied edit, newest first. A reference type so it can
    /// serve as the undo manager's target.
    private final class EditUndoTransaction {
        let edits: [OrgEditing.Edit]

        init(edits: [OrgEditing.Edit]) {
            self.edits = edits
        }
    }

    private struct PendingShortcut {
        let insertedRange: NSRange
        let transaction: EditUndoTransaction

        var expectedSelection: NSRange {
            NSRange(location: NSMaxRange(insertedRange), length: 0)
        }
    }

    private enum State {
        case loading
        case loaded
        case failed
    }

    /// What `init.org` will eventually configure. Presentation and keyboard settings
    /// take effect immediately; editing behaviours apply on the next keystroke.
    var features: OrgFeatures = .default {
        didSet {
            guard features != oldValue else { return }
            updateAutocapitalization()
            if features.hideEmphasisMarkers != oldValue.hideEmphasisMarkers {
                invalidateHighlighting()
                textView.setNeedsLayout()
            }
        }
    }

    private let file: FolderFileStore.FileItem
    private(set) var document: OrgDocument?
    private var state: State = .loading
    private var pendingShortcut: PendingShortcut?
    private var pendingBlockInvalidationStart: Int?
    private let blockStateCache = OrgBlockParser.Cache()
    private let foldState = OrgFolding.State()
    private var updatingFoldMarkers = false
    private var visibleFoldMarkers: [(heading: OrgFolding.Heading, hitRect: CGRect)] = []
    private var highlightingSelection: NSRange?

    private lazy var checkboxTapGestureRecognizer = UITapGestureRecognizer(
        target: self,
        action: #selector(didTapCheckbox(_:))
    )
    private lazy var foldTapGestureRecognizer = UITapGestureRecognizer(
        target: self,
        action: #selector(didTapFold(_:))
    )
    private let foldOverlayView = FoldOverlayView()

    private static let keyboardToolbarHeight: CGFloat = 44
    private static let keyboardToolbarSpacing: CGFloat = 8

    private lazy var keyboardToolbar: UIVisualEffectView = {
        let glass = UIGlassEffect(style: .regular)
        glass.isInteractive = true
        let bar = UIVisualEffectView(effect: glass)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.layer.cornerRadius = 22
        bar.clipsToBounds = true
        bar.isHidden = true

        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.isDirectionalLockEnabled = true
        bar.contentView.addSubview(scrollView)

        let placeholder = UIButton(type: .system)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.setImage(UIImage(systemName: "list.bullet"), for: .normal)
        placeholder.tintColor = .label
        placeholder.accessibilityLabel = "List"
        placeholder.addAction(UIAction { _ in }, for: .primaryActionTriggered)
        scrollView.addSubview(placeholder)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: bar.contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: bar.contentView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: bar.contentView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bar.contentView.bottomAnchor),
            placeholder.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
            placeholder.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
            placeholder.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            placeholder.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            placeholder.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            placeholder.widthAnchor.constraint(equalToConstant: 44)
        ])
        return bar
    }()

    lazy var textView: UITextView = {
        let textView = OrgTextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        textView.didLayout = { [weak self] in self?.updateFoldMarkers() }
        textView.foldActions = { [weak self] in self?.foldAccessibilityActions() ?? [] }
        return textView
    }()

    init(file: FolderFileStore.FileItem) {
        self.file = file
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let containerView = UIView()
        containerView.backgroundColor = .systemBackground
        textView.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(textView)
        containerView.addSubview(keyboardToolbar)
        // Keep fold markers in the scroll view's content coordinates. A sibling
        // constrained to the keyboard guide gets its own animated resize and can
        // visibly drift away from the text during keyboard transitions.
        textView.addSubview(foldOverlayView)

        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            textView.topAnchor.constraint(equalTo: containerView.topAnchor),
            textView.bottomAnchor.constraint(equalTo: containerView.keyboardLayoutGuide.topAnchor),
            keyboardToolbar.leadingAnchor.constraint(
                equalTo: containerView.safeAreaLayoutGuide.leadingAnchor,
                constant: 8
            ),
            keyboardToolbar.trailingAnchor.constraint(
                equalTo: containerView.safeAreaLayoutGuide.trailingAnchor,
                constant: -8
            ),
            keyboardToolbar.bottomAnchor.constraint(
                equalTo: containerView.keyboardLayoutGuide.topAnchor,
                constant: -Self.keyboardToolbarSpacing
            ),
            keyboardToolbar.heightAnchor.constraint(equalToConstant: Self.keyboardToolbarHeight)
        ])

        view = containerView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = file.name
        navigationItem.largeTitleDisplayMode = .never
        textView.delegate = self
        checkboxTapGestureRecognizer.delegate = self
        foldTapGestureRecognizer.delegate = self
        let textTapGestureRecognizers = (textView.gestureRecognizers ?? []).compactMap {
            $0 as? UITapGestureRecognizer
        }
        textView.addGestureRecognizer(checkboxTapGestureRecognizer)
        textView.addGestureRecognizer(foldTapGestureRecognizer)
        // Checkbox and fold taps are actions, not requests to place the insertion
        // point. Give them first refusal; everywhere else their delegates reject the
        // touch immediately and the text view's normal tap handling is unchanged.
        for textTapGestureRecognizer in textTapGestureRecognizers {
            textTapGestureRecognizer.require(toFail: checkboxTapGestureRecognizer)
            textTapGestureRecognizer.require(toFail: foldTapGestureRecognizer)
        }
        registerForTraitChanges([
            UITraitPreferredContentSizeCategory.self,
            UITraitUserInterfaceStyle.self
        ]) { (controller: FileViewController, _) in
            controller.invalidateHighlighting()
            controller.textView.setNeedsLayout()
        }
        // TextKit 2 asks its content storage delegate to build a paragraph only when
        // it is about to lay that paragraph out, so styling costs what is on screen
        // rather than what is in the document, and typing needs no styling pass.
        contentStorage?.delegate = self
        loadFile()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Empty files open ready to type. Only do this on the way in so returning
        // from a cancelled swipe does not reopen a keyboard the reader dismissed.
        if isMovingToParent, state == .loaded, file.isEmpty, textView.text.isEmpty {
            textView.becomeFirstResponder()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || navigationController?.isBeingDismissed == true {
            textView.endEditing(true)
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil {
            releaseDocument()
        }
    }

    override func updateContentUnavailableConfiguration(
        using configurationState: UIContentUnavailableConfigurationState
    ) {
        switch state {
        case .loading:
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
        case .loaded:
            contentUnavailableConfiguration = nil
        case .failed:
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.image = UIImage(systemName: "doc.badge.exclamationmark")
            configuration.text = "Couldn’t Open File"
            var button = UIButton.Configuration.borderedProminent()
            button.title = "Try Again"
            configuration.button = button
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.loadFile()
            }
            contentUnavailableConfiguration = configuration
        }
    }

    private func loadFile() {
        state = .loading
        textView.isEditable = false
        resetPresentationState()
        textView.text = nil
        setNeedsUpdateContentUnavailableConfiguration()

        let document = OrgDocument(fileURL: file.url)
        document.delegate = self
        document.undoManager = textView.undoManager
        self.document = document
        document.open { [weak self, document] success in
            MainActor.assumeIsolated {
                guard let self, self.document === document else {
                    // `close` is not cancellation for an open already in flight.
                    // If this controller went away or started another load, close
                    // the document after the open has actually finished instead.
                    if success {
                        document.close(completionHandler: nil)
                    }
                    return
                }
                self.applyLoadResult(success, from: document)
            }
        }
    }

    private func releaseDocument() {
        // An opening document is still in its closed state, so closing it here would
        // not cancel the read. Its completion above performs the eventual close.
        if state == .loaded {
            document?.close(completionHandler: nil)
        }
        document = nil
    }

    private func applyLoadResult(_ success: Bool, from document: OrgDocument) {
        guard success else {
            state = .failed
            textView.isEditable = false
            textView.resignFirstResponder()
            setNeedsUpdateContentUnavailableConfiguration()
            return
        }

        textView.text = document.text
        discardEditHistory()
        applyInitialFoldVisibility()
        textView.isEditable = true
        state = .loaded
        if file.isEmpty, document.text.isEmpty, view.window != nil {
            textView.becomeFirstResponder()
        }
        setNeedsUpdateContentUnavailableConfiguration()
    }

    func textViewDidChange(_ textView: UITextView) {
        refreshFoldingAfterTextChange()
        recordTextChange()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        keyboardToolbar.isHidden = false
        // Use the scroll inset for caret clearance throughout the document;
        // text-container padding would add extra space only after the last line.
        textView.textContainerInset.bottom = 0
        let toolbarInset = Self.keyboardToolbarHeight + 2 * Self.keyboardToolbarSpacing
        textView.contentInset.bottom = toolbarInset
        textView.verticalScrollIndicatorInsets.bottom = toolbarInset
        textView.scrollRangeToVisible(textView.selectedRange)
        updateMarkerVisibility(for: textView.selectedRange)
        updateAutocapitalization()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        keyboardToolbar.isHidden = true
        textView.textContainerInset.bottom = 16
        textView.contentInset.bottom = 0
        textView.verticalScrollIndicatorInsets.bottom = 0
        updateMarkerVisibility(for: nil)
    }

    /// Every caret move lands here, including hardware-keyboard navigation and the
    /// ones `apply(_:)` makes. Keep it out of invisible folds and keep the keyboard's
    /// shift state honest.
    func textViewDidChangeSelection(_ textView: UITextView) {
        let adjustedSelection = foldState.selectionOutsideCollapsedContent(
            textView.selectedRange,
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        if adjustedSelection != textView.selectedRange {
            textView.selectedRange = adjustedSelection
            return
        }
        updateMarkerVisibility(
            for: textView.isFirstResponder ? textView.selectedRange : nil
        )
        updateAutocapitalization()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        let point = touch.location(in: textView)
        if gestureRecognizer === checkboxTapGestureRecognizer {
            return checkboxMarkerRange(at: point) != nil
        }
        if gestureRecognizer === foldTapGestureRecognizer {
            return headingLocation(at: point) != nil
        }
        return true
    }

    @objc private func didTapCheckbox(_ gestureRecognizer: UITapGestureRecognizer) {
        guard let markerRange = checkboxMarkerRange(at: gestureRecognizer.location(in: textView)) else {
            return
        }
        pendingShortcut = nil
        apply(OrgEditing.checkboxToggleEdit(
            in: textView.textStorage.mutableString,
            markerRange: markerRange,
            selectedRange: textView.selectedRange
        ))
    }

    @objc private func didTapFold(_ gestureRecognizer: UITapGestureRecognizer) {
        guard let location = headingLocation(
            at: gestureRecognizer.location(in: textView)
        ) else {
            return
        }
        _ = toggleFold(at: location)
    }

    @discardableResult
    private func toggleFold(_ heading: OrgFolding.Heading) -> OrgFolding.Visibility {
        let visibility = foldState.cycle(
            heading,
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        if visibility == .folded {
            let adjustedSelection = OrgFolding.selectionAfterFolding(
                textView.selectedRange,
                heading: heading
            )
            if adjustedSelection != textView.selectedRange {
                textView.selectedRange = adjustedSelection
            }
        }
        _ = foldState.refresh(
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        invalidateHighlighting(in: heading.contentRange)
        textView.setNeedsLayout()
        return visibility
    }

    internal func toggleFold(at location: Int) -> OrgFolding.Visibility? {
        guard !foldState.isHidden(location),
              let heading = foldState.heading(
                  at: location,
                  in: textView.textStorage.mutableString,
                  blockStateCache: blockStateCache
              ) else {
            return nil
        }
        return toggleFold(heading)
    }

    /// Maps a visible marker's rendered rectangle back to its plain-text range. The
    /// closest character alone is not enough: TextKit also returns one for taps in
    /// the empty space after a short line.
    private func checkboxMarkerRange(at point: CGPoint) -> NSRange? {
        guard let position = textView.closestPosition(to: point) else { return nil }
        let offset = textView.offset(from: textView.beginningOfDocument, to: position)
        let string = textView.textStorage.mutableString

        for candidate in [offset, offset - 1] where candidate >= 0 {
            guard let markerRange = OrgEditing.checkboxMarkerRange(
                in: string,
                containing: candidate
            ), let textRange = textRange(for: markerRange) else {
                continue
            }
            if textView.firstRect(for: textRange).contains(point) {
                return markerRange
            }
        }
        return nil
    }

    /// Reading mode makes each foldable headline act like a disclosure control.
    /// Once editing begins, the text view owns every tap so it can place the caret.
    /// Use rendered rectangles so blank space beside a short headline remains an
    /// ordinary request to focus the editor and place the caret there.
    private func headingLocation(at point: CGPoint) -> Int? {
        guard !textView.isFirstResponder else { return nil }

        let string = textView.textStorage.mutableString
        textView.layoutIfNeeded()
        for marker in visibleFoldMarkers {
            if marker.hitRect.contains(point)
                || headlineRects(for: marker.heading).contains(where: { $0.contains(point) }) {
                return marker.heading.lineRange.location
            }
        }

        guard let position = textView.closestPosition(to: point) else { return nil }
        let offset = textView.offset(from: textView.beginningOfDocument, to: position)
        guard offset >= 0, offset < string.length else { return nil }

        let lineRange = string.lineRange(
            for: NSRange(location: offset, length: 0)
        )
        guard !foldState.isHidden(lineRange.location),
              let heading = foldState.heading(
                  at: lineRange,
                  in: string,
                  blockStateCache: blockStateCache
              ),
              headlineRects(for: heading).contains(where: { $0.contains(point) }) else {
            return nil
        }
        return heading.lineRange.location
    }

    private func headlineRects(for heading: OrgFolding.Heading) -> [CGRect] {
        guard let textRange = textRange(for: heading.headlineRange) else {
            return []
        }
        return textView.selectionRects(for: textRange)
            .map(\.rect)
            .filter { !$0.isEmpty && $0.width > 0 }
    }

    private func foldAccessibilityLabel(
        for heading: OrgFolding.Heading,
        in string: NSString
    ) -> String {
        let titleStart = NSMaxRange(heading.markerRange)
        let title = string.substring(with: NSRange(
            location: titleStart,
            length: NSMaxRange(heading.headlineRange) - titleStart
        )).trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Heading" : title
    }

    private func foldAccessibilityAction(
        for heading: OrgFolding.Heading,
        in string: NSString,
        visibility: OrgFolding.Visibility
    ) -> UIAccessibilityCustomAction {
        let label = foldAccessibilityLabel(for: heading, in: string)
        let actionName = switch visibility {
        case .folded: "Expand \(label), collapsed"
        case .children: "Expand \(label), children visible"
        case .content: "Expand \(label), outline visible"
        case .subtree: "Collapse \(label), expanded"
        }
        return UIAccessibilityCustomAction(name: actionName) { [weak self] _ in
            guard let newVisibility = self?.toggleFold(
                at: heading.lineRange.location
            ) else {
                return false
            }
            let announcement = switch newVisibility {
            case .folded: "Collapsed"
            case .children: "Children visible"
            case .content: "Outline visible"
            case .subtree: "Expanded"
            }
            UIAccessibility.post(
                notification: .announcement,
                argument: announcement
            )
            return true
        }
    }

    private func foldMarkerGeometry(
        for heading: OrgFolding.Heading
    ) -> (origin: CGPoint, hitRect: CGRect)? {
        let size = ("..." as NSString).size(withAttributes: [
            .font: OrgTheme.headingFont
        ])
        guard let origin = Self.foldMarkerOrigin(
            after: headlineRects(for: heading),
            markerSize: size
        ) else { return nil }
        let markerRect = CGRect(origin: origin, size: size)
        return (
            origin: textView.convert(origin, to: foldOverlayView),
            hitRect: markerRect
        )
    }

    /// TextKit can associate a caret at the end of a headline with the following
    /// hidden paragraph. Anchor the ellipsis to the last visual line of the visible
    /// headline instead, including when a long headline wraps.
    static func foldMarkerOrigin(
        after headlineRects: [CGRect],
        markerSize: CGSize
    ) -> CGPoint? {
        guard let lastRect = headlineRects.max(by: { lhs, rhs in
            if abs(lhs.minY - rhs.minY) > 0.5 {
                return lhs.minY < rhs.minY
            }
            return lhs.maxX < rhs.maxX
        }) else { return nil }
        return CGPoint(
            x: lastRect.maxX,
            y: lastRect.midY - markerSize.height / 2
        )
    }

    private func refreshFoldingAfterTextChange() {
        let changedRange = foldState.refresh(
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        if let changedRange {
            invalidateHighlighting(in: changedRange)
        }
        textView.setNeedsLayout()
    }

    /// Runs after UITextView lays out its viewport, including body wrapping,
    /// scrolling and marker visibility changes. Only on-screen headings need rects.
    private func updateFoldMarkers() {
        guard isViewLoaded, textView.bounds.height > 0, !updatingFoldMarkers else { return }
        updatingFoldMarkers = true
        defer { updatingFoldMarkers = false }
        visibleFoldMarkers = []
        guard foldState.hasFoldMarkers,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange else {
            foldOverlayView.markerOrigins = []
            return
        }
        let viewportRange = NSRange(
            location: contentManager.offset(from: contentManager.documentRange.location, to: viewport.location),
            length: contentManager.offset(from: viewport.location, to: viewport.endLocation)
        )
        let overlaySize = CGSize(
            width: max(textView.bounds.width, textView.contentSize.width),
            height: max(textView.bounds.height, textView.contentSize.height)
        )
        if foldOverlayView.frame != CGRect(origin: .zero, size: overlaySize) {
            UIView.performWithoutAnimation {
                foldOverlayView.frame = CGRect(origin: .zero, size: overlaySize)
            }
        }

        let string = textView.textStorage.mutableString
        var markerOrigins: [CGPoint] = []
        for heading in foldState.visibleFoldableHeadings(
            in: string,
            blockStateCache: blockStateCache,
            intersecting: viewportRange
        ) {
            let visibility = foldState.visibility(of: heading)
            if visibility.showsFoldMarker,
               let geometry = foldMarkerGeometry(for: heading) {
                markerOrigins.append(geometry.origin)
                visibleFoldMarkers.append((heading, geometry.hitRect))
            }
        }
        foldOverlayView.markerOrigins = markerOrigins
    }

    /// UIKit asks for actions when needed. Build them from current offsets so body
    /// edits cannot leave actions pointing at the old location of a heading.
    private func foldAccessibilityActions() -> [UIAccessibilityCustomAction] {
        let string = textView.textStorage.mutableString
        return foldState.visibleFoldableHeadings(in: string, blockStateCache: blockStateCache).map {
            foldAccessibilityAction(for: $0, in: string, visibility: foldState.visibility(of: $0))
        }
    }

    private func textRange(for range: NSRange) -> UITextRange? {
        guard let start = textView.position(
            from: textView.beginningOfDocument,
            offset: range.location
        ), let end = textView.position(from: start, offset: range.length) else {
            return nil
        }
        return textView.textRange(from: start, to: end)
    }

    /// The keyboard reads the characters before the caret to decide whether to shift,
    /// and an Org prefix like `* ` or `- [ ] ` looks mid-sentence to it. Borrow
    /// `.words` for the keystroke that starts such a line, so it capitalizes the way
    /// the start of a line does. Each crossing costs an input view reload, so only
    /// change the trait when it actually differs.
    private func updateAutocapitalization() {
        guard textView.isFirstResponder else { return }

        let capitalization: UITextAutocapitalizationType
        if features.autocapitalization {
            let followsPrefix = OrgEditing.caretFollowsPrefix(
                in: textView.textStorage.mutableString,
                selectedRange: textView.selectedRange
            )
            capitalization = followsPrefix ? .words : .sentences
        } else {
            capitalization = .none
        }
        guard textView.autocapitalizationType != capitalization else { return }
        textView.autocapitalizationType = capitalization
        textView.reloadInputViews()
    }

    private func updateMarkerVisibility(for selection: NSRange?) {
        let previousSelection = highlightingSelection
        highlightingSelection = selection
        guard features.hideEmphasisMarkers, previousSelection != selection else { return }

        invalidateHighlighting(
            inParagraphsContaining: [previousSelection, selection].compactMap { $0 }
        )
        textView.setNeedsLayout()
    }

    func textView(
        _ textView: UITextView,
        shouldChangeTextIn range: NSRange,
        replacementText text: String
    ) -> Bool {
        let adjustedRange = foldState.selectionOutsideCollapsedContent(
            range,
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        guard adjustedRange == range else {
            textView.selectedRange = adjustedRange
            return false
        }

        guard textView.markedTextRange == nil else {
            prepareTextChange(replacing: range, with: text)
            return true
        }

        let pendingShortcut = self.pendingShortcut
        self.pendingShortcut = nil

        guard OrgEditing.handlesReplacement(
            text,
            replacementRange: range,
            selectedRange: textView.selectedRange,
            features: features
        ) else {
            prepareTextChange(replacing: range, with: text)
            return true
        }

        // The storage's own string, so looking for an edit costs no copy of the
        // document.
        let string = textView.textStorage.mutableString
        if var edit = OrgEditing.edit(
            in: string,
            selectedRange: range,
            replacementText: text,
            features: features
        ) {
            if text == "\n", let heading = foldState.collapsedHeadingEnding(
                at: range.location,
                in: string,
                blockStateCache: blockStateCache
            ) {
                edit = newlineEdit(edit, after: heading, in: string)
            }
            if text.isEmpty, let heading = foldedHeadingBeforeEmptySibling(
                at: range.location,
                in: string
            ) {
                edit = OrgEditing.Edit(
                    range: edit.range,
                    replacement: edit.replacement,
                    selectedRange: NSRange(
                        location: NSMaxRange(heading.headlineRange),
                        length: 0
                    )
                )
            }
            if text == " ", let pendingShortcut, pendingShortcut.expectedSelection == range {
                // Fold the shortcut character's own undo into this edit's, so one undo
                // takes the reader back to the literal text they typed.
                textView.undoManager?.removeAllActions(withTarget: pendingShortcut.transaction)
                apply(
                    edit,
                    additionalUndoEdits: pendingShortcut.transaction.edits
                )
            } else {
                apply(edit)
            }
            return false
        }

        if let edit = OrgEditing.pendingShortcutEdit(
            in: string,
            selectedRange: range,
            replacementText: text,
            features: features
        ) {
            self.pendingShortcut = PendingShortcut(
                insertedRange: edit.insertedRange,
                transaction: apply(edit)
            )
            return false
        }

        prepareTextChange(replacing: range, with: text)
        return true
    }

    /// Backspace on the empty sibling made after a folded heading physically joins
    /// the last concealed line. Keep the fold intact and put the caret back at the
    /// visible headline from which Return created that sibling.
    private func foldedHeadingBeforeEmptySibling(
        at location: Int,
        in string: NSString
    ) -> OrgFolding.Heading? {
        guard location >= 0, location < string.length else { return nil }
        let lineRange = string.lineRange(
            for: NSRange(location: location, length: 0)
        )
        guard let sibling = OrgFolding.outlineHeading(
            at: lineRange,
            in: string,
            blockStateCache: blockStateCache
        ) else { return nil }

        let remainderRange = NSRange(
            location: NSMaxRange(sibling.markerRange),
            length: NSMaxRange(lineRange) - NSMaxRange(sibling.markerRange)
        )
        guard string.substring(with: remainderRange).allSatisfy(\.isWhitespace) else {
            return nil
        }
        return foldState.collapsedHeadingBeforeSibling(
            at: lineRange.location,
            level: sibling.markerRange.length,
            in: string,
            blockStateCache: blockStateCache
        )
    }

    /// Moves a continued heading from the visible edge of a fold to the subtree's
    /// true end. At a following peer the existing line break belongs before the new
    /// heading, so the break from Return moves to the other side of its prefix.
    private func newlineEdit(
        _ edit: OrgEditing.Edit,
        after heading: OrgFolding.Heading,
        in string: NSString
    ) -> OrgEditing.Edit {
        let location = NSMaxRange(heading.contentRange)
        let continuation = String(edit.replacement.dropFirst())
        let startsLine = location == 0
            || [10, 13].contains(string.character(at: location - 1))
        let leadingBreak = startsLine ? "" : "\n"
        let trailingBreak = location < string.length ? "\n" : ""
        return OrgEditing.Edit(
            range: NSRange(location: location, length: 0),
            replacement: leadingBreak + continuation + trailingBreak,
            selectedRange: NSRange(
                location: location + leadingBreak.utf16.count + continuation.utf16.count,
                length: 0
            )
        )
    }

    func orgDocument(_ document: OrgDocument, didReload text: String) {
        guard self.document === document, state == .loaded else { return }

        let selectedRange = textView.selectedRange
        // Selection callbacks can run synchronously while the storage is replaced.
        // Do not let fold ranges from the previous document inspect the new string.
        resetPresentationState()
        document.text = text
        textView.text = text
        applyInitialFoldVisibility()
        let textLength = textView.textStorage.length
        let selectionLocation = min(selectedRange.location, textLength)
        textView.selectedRange = NSRange(
            location: selectionLocation,
            length: min(selectedRange.length, textLength - selectionLocation)
        )
        discardEditHistory()
    }

    /// Drops undo edits and any armed shortcut after the text has been replaced
    /// wholesale. Their ranges index text that is no longer there, and applying one
    /// would raise an out-of-bounds exception against the new storage.
    private func discardEditHistory() {
        pendingShortcut = nil
        pendingBlockInvalidationStart = nil
        textView.undoManager?.removeAllActions()
        textView.setNeedsLayout()
    }

    private func resetPresentationState() {
        blockStateCache.reset()
        foldState.reset()
        highlightingSelection = nil
        foldOverlayView.markerOrigins = []
        visibleFoldMarkers = []
    }

    private func applyInitialFoldVisibility() {
        foldState.applyInitialVisibility(
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        invalidateHighlighting()
        textView.setNeedsLayout()
    }

    func textContentStorage(
        _ textContentStorage: NSTextContentStorage,
        textParagraphWith range: NSRange
    ) -> NSTextParagraph? {
        guard let textStorage = textContentStorage.textStorage else { return nil }
        return OrgHighlighter.styledParagraph(
            for: range,
            in: textStorage,
            blockStateCache: blockStateCache,
            isFoldedContent: foldState.isHidden(range.location),
            features: features,
            selectedRange: highlightingSelection
        )
    }

    /// Discards paragraphs built under different traits, so they are rebuilt with the
    /// current heading and source fonts and colours.
    private func invalidateHighlighting() {
        invalidateHighlighting(from: 0)
    }

    private func invalidateHighlighting(from location: Int) {
        guard let contentStorage else { return }
        let textStorage = textView.textStorage
        let start = min(location, textStorage.length)
        contentStorage.performEditingTransaction {
            textStorage.edited(
                .editedAttributes,
                range: NSRange(location: start, length: textStorage.length - start),
                changeInLength: 0
            )
        }
    }

    private func invalidateHighlighting(in range: NSRange) {
        guard let contentStorage, range.length > 0 else { return }
        let textStorage = textView.textStorage
        let validRange = NSIntersectionRange(
            range,
            NSRange(location: 0, length: textStorage.length)
        )
        guard validRange.length > 0 else { return }
        contentStorage.performEditingTransaction {
            textStorage.edited(
                .editedAttributes,
                range: validRange,
                changeInLength: 0
            )
        }
    }

    private func invalidateHighlighting(inParagraphsContaining ranges: [NSRange]) {
        let string = textView.textStorage.mutableString
        let documentRange = NSRange(location: 0, length: string.length)
        var paragraphRanges: [NSRange] = []
        for range in ranges {
            let location = min(range.location, string.length)
            let length = min(range.length, string.length - location)
            let paragraphRange = string.paragraphRange(
                for: NSRange(location: location, length: length)
            )
            let validRange = NSIntersectionRange(paragraphRange, documentRange)
            if validRange.length > 0,
               string.rangeOfCharacter(
                    from: CharacterSet(charactersIn: "*/_+=~#"),
                    options: [],
                    range: validRange
               ).location != NSNotFound,
               !paragraphRanges.contains(where: { NSEqualRanges($0, validRange) }) {
                paragraphRanges.append(validRange)
            }
        }
        for range in paragraphRanges {
            invalidateHighlighting(in: range)
        }
    }

    private var contentStorage: NSTextContentStorage? {
        textView.textLayoutManager?.textContentManager as? NSTextContentStorage
    }

    private func recordTextChange() {
        if let pendingBlockInvalidationStart {
            self.pendingBlockInvalidationStart = nil
            invalidateHighlighting(from: pendingBlockInvalidationStart)
        }
        document?.text = textView.text
    }

    @discardableResult
    private func apply(
        _ edit: OrgEditing.Edit,
        additionalUndoEdits: [OrgEditing.Edit] = []
    ) -> EditUndoTransaction {
        prepareTextChange(replacing: edit.range, with: edit.replacement)
        let transaction = EditUndoTransaction(
            edits: [inverse(for: edit)] + additionalUndoEdits
        )

        textView.undoManager?.registerUndo(withTarget: transaction) { [weak self, transaction] _ in
            guard let self else { return }
            if pendingShortcut?.transaction === transaction {
                pendingShortcut = nil
            }
            for undoEdit in transaction.edits {
                apply(undoEdit)
            }
        }
        textView.undoManager?.setActionName("Typing")

        // Typed with the attributes UIKit would have used, rather than as bare
        // characters: an insertion into empty storage has no neighbouring run to
        // inherit from, and would otherwise render in the system default font.
        textView.textStorage.replaceCharacters(
            in: edit.range,
            with: NSAttributedString(
                string: edit.replacement,
                attributes: textView.typingAttributes
            )
        )
        foldState.revealCollapsedContent(
            containing: edit.selectedRange,
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        textView.selectedRange = edit.selectedRange
        refreshFoldingAfterTextChange()
        recordTextChange()
        return transaction
    }

    private func prepareTextChange(replacing range: NSRange, with replacement: String) {
        let string = textView.textStorage.mutableString
        let impact = OrgBlockParser.editImpact(
            in: string,
            replacing: range,
            with: replacement
        )
        let structureChanged = impact.delimitersChanged || OrgFolding.editChangesStructure(
            in: string,
            replacing: range,
            with: replacement
        )
        foldState.prepareForEdit(
            replacing: range,
            with: replacement,
            structureChanged: structureChanged
        )
        pendingBlockInvalidationStart = impact.delimitersChanged
            ? impact.paragraphStart
            : nil
        blockStateCache.invalidate(from: impact.paragraphStart)
    }

    private func inverse(for edit: OrgEditing.Edit) -> OrgEditing.Edit {
        OrgEditing.Edit(
            range: edit.insertedRange,
            replacement: textView.textStorage.mutableString.substring(with: edit.range),
            selectedRange: textView.selectedRange
        )
    }
}
