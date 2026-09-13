//
//  FileViewController.swift
//  Caprica
//

import UIKit

@MainActor
private final class OrgTextView: UITextView {
    var didLayout: (() -> Void)?
    var preservesExpandedSection = false

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        guard !preservesExpandedSection else { return }
        super.scrollRectToVisible(rect, animated: animated)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }
}

@MainActor
final class FileViewController: UIViewController, UITextViewDelegate, OrgDocumentDelegate,
                                @preconcurrency NSTextContentStorageDelegate,
                                UIGestureRecognizerDelegate, NSTextStorageDelegate,
                                NSTextLayoutManagerDelegate {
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
    private struct PendingTextChange {
        let range: NSRange
        let replacement: String
        let impact: OrgBlockParser.EditImpact
        let structureChanged: Bool
    }

    private var pendingTextChange: PendingTextChange?
    private var pendingBlockInvalidationStart: Int?
    private let blockStateCache = OrgBlockParser.Cache()
    private let foldState = OrgFolding.State()
    private var updatingFoldMarkers = false
    private struct ExpandedSectionAnchor {
        let heading: OrgFolding.Heading
        let selection: NSRange
        let minimumY: CGFloat
    }

    private var expandedSectionAnchor: ExpandedSectionAnchor?
    private var updatingExpandedSectionScroll = false
    private var highlightingSelection: NSRange?

    private lazy var checkboxTapGestureRecognizer = UITapGestureRecognizer(
        target: self,
        action: #selector(didTapCheckbox(_:))
    )
    private let foldOverlayView = FoldOverlayView()

    private static let keyboardToolbarHeight: CGFloat = 44
    private static let keyboardToolbarSpacing: CGFloat = 8

    private lazy var foldButton: UIButton = {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.tintColor = .label
        button.addAction(UIAction { [weak self] _ in
            self?.cycleFoldAtSelection()
        }, for: .primaryActionTriggered)
        button.isHidden = true
        return button
    }()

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

        scrollView.addSubview(foldButton)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: bar.contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: bar.contentView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: bar.contentView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bar.contentView.bottomAnchor),
            foldButton.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
            foldButton.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
            foldButton.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            foldButton.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            foldButton.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            foldButton.widthAnchor.constraint(equalToConstant: 44)
        ])
        return bar
    }()

    lazy var textView: UITextView = {
        let textView = OrgTextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.backgroundColor = OrgTheme.backgroundColor
        textView.textColor = OrgTheme.textColor
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.typingAttributes = OrgTheme.bodyAttributes
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        textView.textStorage.delegate = self
        textView.textLayoutManager?.delegate = self
        textView.didLayout = { [weak self] in
            self?.updateExpandedSectionScroll()
            self?.updateFoldMarkers()
        }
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
        containerView.backgroundColor = OrgTheme.backgroundColor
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
        let textTapGestureRecognizers = (textView.gestureRecognizers ?? []).compactMap {
            $0 as? UITapGestureRecognizer
        }
        textView.addGestureRecognizer(checkboxTapGestureRecognizer)
        // Checkbox taps remain direct actions. Every other tap, including one on a
        // heading or fold marker, follows UITextView's normal caret behaviour.
        for textTapGestureRecognizer in textTapGestureRecognizers {
            textTapGestureRecognizer.require(toFail: checkboxTapGestureRecognizer)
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

        setText(document.text)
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
        updateFoldButtonState()
        updateAutocapitalization()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        releaseExpandedSectionAnchor()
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
        if let anchor = expandedSectionAnchor, anchor.selection != textView.selectedRange {
            releaseExpandedSectionAnchor()
        }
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
        updateFoldButtonState()
        updateAutocapitalization()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        releaseExpandedSectionAnchor()
        let point = touch.location(in: textView)
        if gestureRecognizer === checkboxTapGestureRecognizer {
            return checkboxMarkerRange(at: point) != nil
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

    @discardableResult
    private func toggleFold(_ heading: OrgFolding.Heading) -> OrgFolding.Visibility {
        releaseExpandedSectionAnchor()
        let originalOffset = textView.contentOffset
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
        updateFoldButtonState()
        if visibility != .folded {
            expandedSectionAnchor = ExpandedSectionAnchor(
                heading: heading,
                selection: textView.selectedRange,
                minimumY: originalOffset.y
            )
            (textView as? OrgTextView)?.preservesExpandedSection = true
            updateExpandedSectionScroll()
        } else {
            // Moving the caret out of concealed text can trigger UIKit scrolling.
            // Keep the viewport in place, except when the shorter document no
            // longer has enough content to support the previous offset.
            textView.layoutIfNeeded()
            let maximumY = max(-textView.adjustedContentInset.top,
                               textView.contentSize.height - textView.bounds.height
                               + textView.adjustedContentInset.bottom)
            textView.setContentOffset(
                CGPoint(x: originalOffset.x, y: min(originalOffset.y, maximumY)),
                animated: false
            )
        }
        // Collapsing a large subtree can invalidate the viewport that supplied
        // the markers during layoutIfNeeded(), and restoring the offset above
        // can move it again. Resolve the final viewport before querying heading
        // rects instead of waiting for a scroll to trigger another layout.
        textView.layoutIfNeeded()
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        updateFoldMarkers()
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

    /// Cycles the deepest heading containing the caret. A folded headline therefore
    /// offers expansion, while its revealed body continues to offer folding.
    @discardableResult
    internal func cycleFoldAtSelection() -> OrgFolding.Visibility? {
        guard let heading = headingAtSelection() else { return nil }
        return toggleFold(heading)
    }

    private func headingAtSelection() -> OrgFolding.Heading? {
        let string = textView.textStorage.mutableString
        let location = textView.selectedRange.location
        guard location <= string.length, !foldState.isHidden(location) else { return nil }
        return foldState.heading(
            containing: location,
            in: string,
            blockStateCache: blockStateCache
        )
    }

    private func updateFoldButtonState() {
        guard isViewLoaded else { return }
        guard let heading = headingAtSelection() else {
            foldButton.isHidden = true
            return
        }
        let expands = foldState.visibility(of: heading) != .subtree
        foldButton.setImage(
            UIImage(systemName: expands ? "rectangle.expand.vertical" : "rectangle.compress.vertical"),
            for: .normal
        )
        foldButton.accessibilityLabel = expands ? "Expand Heading" : "Fold Heading"
        foldButton.isHidden = false
    }

    private func releaseExpandedSectionAnchor() {
        expandedSectionAnchor = nil
        (textView as? OrgTextView)?.preservesExpandedSection = false
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        releaseExpandedSectionAnchor()
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        releaseExpandedSectionAnchor()
        return true
    }

    private func updateExpandedSectionScroll() {
        // Layout and caret reveal requests can arrive after the initial expansion.
        // Keep the section's bottom authoritative until the next user interaction.
        guard !updatingExpandedSectionScroll, let anchor = expandedSectionAnchor else { return }
        updatingExpandedSectionScroll = true
        defer { updatingExpandedSectionScroll = false }
        guard let location = foldState.lastVisibleLocation(in: anchor.heading.contentRange),
              location < textView.textStorage.length,
              let position = textView.position(from: textView.beginningOfDocument, offset: location) else {
            return
        }
        // A viewport layout can leave distant line positions estimated. Resolve
        // the whole prefix through the target so its vertical position is exact.
        if let layoutManager = textView.textLayoutManager,
           let contentManager = layoutManager.textContentManager,
           let end = contentManager.location(contentManager.documentRange.location,
                                             offsetBy: location + 1),
           let range = NSTextRange(location: contentManager.documentRange.location,
                                   end: end) {
            layoutManager.ensureLayout(for: range)
        }
        textView.layoutIfNeeded()
        // Measure the final visible line directly. UIKit's scrollRangeToVisible
        // adds its own clearance; here we only move by the actual overflow.
        let bottom = textView.caretRect(for: position).maxY
        let maximumY = max(-textView.adjustedContentInset.top,
                           textView.contentSize.height - textView.bounds.height
                           + textView.adjustedContentInset.bottom)
        let targetY = min(maximumY, max(anchor.minimumY,
            bottom - textView.bounds.height + textView.adjustedContentInset.bottom))
        guard abs(targetY - textView.contentOffset.y) > 0.5 else { return }
        textView.setContentOffset(
            CGPoint(x: textView.contentOffset.x, y: targetY),
            animated: false
        )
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

    private func headlineRects(for heading: OrgFolding.Heading) -> [CGRect] {
        guard let textRange = textRange(for: heading.headlineRange) else {
            return []
        }
        return textView.selectionRects(for: textRange)
            .map(\.rect)
            .filter { !$0.isEmpty && $0.width > 0 }
    }

    private func foldMarkerOrigin(
        for heading: OrgFolding.Heading
    ) -> CGPoint? {
        let size = ("..." as NSString).size(withAttributes: [
            .font: OrgTheme.headingFont()
        ])
        guard let origin = Self.foldMarkerOrigin(
            after: headlineRects(for: heading),
            markerSize: size
        ) else { return nil }
        return textView.convert(origin, to: foldOverlayView)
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
        updateFoldButtonState()
        textView.setNeedsLayout()
    }

    /// Runs after UITextView lays out its viewport, including body wrapping,
    /// scrolling and marker visibility changes. Only on-screen headings need rects.
    private func updateFoldMarkers() {
        guard isViewLoaded, textView.bounds.height > 0, !updatingFoldMarkers else { return }
        updatingFoldMarkers = true
        defer { updatingFoldMarkers = false }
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
               let origin = foldMarkerOrigin(for: heading) {
                markerOrigins.append(origin)
            }
        }
        foldOverlayView.markerOrigins = markerOrigins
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
        setText(text)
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

    /// Whole-document replacement does not consistently preserve a text view's
    /// paragraph attributes, so reapply the editor's base typography explicitly.
    private func setText(_ text: String) {
        textView.text = text
        textView.typingAttributes = OrgTheme.bodyAttributes
        guard textView.textStorage.length > 0 else { return }
        textView.textStorage.addAttributes(
            OrgTheme.bodyAttributes,
            range: NSRange(location: 0, length: textView.textStorage.length)
        )
    }

    private func resetPresentationState() {
        pendingTextChange = nil
        releaseExpandedSectionAnchor()
        blockStateCache.reset()
        foldState.reset()
        highlightingSelection = nil
        foldOverlayView.markerOrigins = []
        updateFoldButtonState()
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

    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        guard let contentManager = textLayoutManager.textContentManager else {
            return NSTextLayoutFragment(textElement: textElement, range: nil)
        }
        let offset = contentManager.offset(
            from: contentManager.documentRange.location,
            to: location
        )
        if foldState.isHidden(offset) {
            return FoldedTextLayoutFragment(textElement: textElement, range: nil)
        }
        return TaskTextLayoutFragment(textElement: textElement, range: nil)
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
        releaseExpandedSectionAnchor()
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
        // UIKit may query layout and selection again before applying this edit.
        // Keep all cached offsets tied to the current storage until it changes.
        pendingTextChange = PendingTextChange(
            range: range,
            replacement: replacement,
            impact: impact,
            structureChanged: structureChanged
        )
    }

    func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: NSTextStorage.EditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        releaseExpandedSectionAnchor()
        let pending = pendingTextChange
        pendingTextChange = nil
        guard let pending,
              delta == pending.replacement.utf16.count - pending.range.length else {
            // Reloads and edits that bypass shouldChangeTextIn have no old-text
            // analysis. Rebuild instead of reusing offsets from another string.
            foldState.reset()
            blockStateCache.reset()
            pendingBlockInvalidationStart = 0
            return
        }
        // UIKit can widen or transform its storage notification with typing,
        // correction, or spelling work. The delegate callback still describes the
        // original edit against the old string, so it is the reliable source for
        // shifting folds and invalidating parsed blocks.
        foldState.prepareForEdit(
            replacing: pending.range,
            with: pending.replacement,
            structureChanged: pending.structureChanged
        )
        pendingBlockInvalidationStart = pending.impact.delimitersChanged
            ? pending.impact.paragraphStart
            : pendingBlockInvalidationStart
        blockStateCache.invalidate(from: pending.impact.paragraphStart)
    }

    private func inverse(for edit: OrgEditing.Edit) -> OrgEditing.Edit {
        OrgEditing.Edit(
            range: edit.insertedRange,
            replacement: textView.textStorage.mutableString.substring(with: edit.range),
            selectedRange: textView.selectedRange
        )
    }
}
