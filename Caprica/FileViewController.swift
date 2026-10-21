//
//  FileViewController.swift
//  Caprica
//

import UIKit

@MainActor
final class FileViewController: UIViewController, UITextViewDelegate,
                                @preconcurrency NSTextContentStorageDelegate,
                                UIGestureRecognizerDelegate, NSTextStorageDelegate,
                                NSTextLayoutManagerDelegate {
    /// The edits that undo one applied edit, newest first. A reference type so it can
    /// serve as the undo manager's target.
    private final class EditUndoTransaction {
        let edits: [OrgEditing.Edit]
        let folds: OrgFolding.State.Snapshot?

        init(edits: [OrgEditing.Edit], folds: OrgFolding.State.Snapshot? = nil) {
            self.edits = edits
            self.folds = folds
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

    /// Configured by `init.org`. Presentation and keyboard settings
    /// take effect immediately; editing behaviours apply on the next keystroke.
    var features: OrgFeatures = .default {
        didSet {
            guard features != oldValue else { return }
            updateAutocapitalization()
            if features.hideEmphasisMarkers != oldValue.hideEmphasisMarkers
                || features.nativeCheckboxes != oldValue.nativeCheckboxes
                || features.headingBullets != oldValue.headingBullets
                || features.checkboxStyle != oldValue.checkboxStyle {
                invalidateHighlighting()
                textView.setNeedsLayout()
            }
        }
    }

    private let file: FolderFileStore.FileItem
    private lazy var documentSession: OrgDocumentSession = {
        let session = OrgDocumentSession(url: file.url)
        session.didOpen = { [weak self] success, document in
            self?.applyLoadResult(success, from: document)
        }
        session.didReload = { [weak self] text in
            self?.documentDidReload(text)
        }
        session.didFailSaving = { [weak self] in
            self?.showSavingError()
        }
        return session
    }()
    var document: OrgDocument? { documentSession.document }
    private var state: State = .loading
    private var pendingShortcut: PendingShortcut?
    private struct PendingTextChange {
        let range: NSRange
        let replacement: String
        let impact: OrgBlockParser.EditImpact
    }

    private var pendingTextChange: PendingTextChange?
    private var pendingBlockInvalidationStart: Int?
    private let blockStateCache = OrgBlockParser.Cache()
    private let foldState = OrgFolding.State()
    private var reorderInteraction: OrgReorderInteraction?
    private(set) var layoutTransition: OrgLayoutTransition?
    private struct ExpandedSectionAnchor {
        let heading: OrgFolding.Heading
        let selection: NSRange
        let minimumY: CGFloat
    }

    private var expandedSectionAnchor: ExpandedSectionAnchor?
    private var updatingExpandedSectionScroll = false
    private var highlightingSelection: NSRange?
    private var appliedConfiguration: OrgConfiguration?
    private var documentMarksChangesThroughUndo = true
    private var laidOutViewportWidth: CGFloat = 0

    private lazy var markerTapGestureRecognizer = UITapGestureRecognizer(
        target: self,
        action: #selector(didTapMarker(_:))
    )

    private static let keyboardToolbarHeight: CGFloat = 44
    private static let keyboardToolbarSpacing: CGFloat = 8
    private var markerVisibilityUpdate: DispatchWorkItem?

    private lazy var foldButton: UIButton = {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.tintColor = .label
        button.addAction(UIAction { [weak self] _ in
            self?.cycleFoldAtSelection(animated: true)
        }, for: .primaryActionTriggered)
        button.isHidden = true
        return button
    }()

    private lazy var todoButton: UIButton = {
        let button = UIButton(type: .system)
        button.tintColor = .label
        button.setImage(UIImage(systemName: "checkmark.circle"), for: .normal)
        button.accessibilityLabel = "Cycle TODO state"
        button.addAction(UIAction { [weak self] _ in
            guard let self, let edit = todoEditAtSelection() else { return }
            pendingShortcut = nil
            applyAnimated(edit)
        }, for: .primaryActionTriggered)
        button.isHidden = true
        return button
    }()

    private func todoEditAtSelection() -> OrgEditing.Edit? {
        OrgEditing.todoCycleEdit(
            in: textView.textStorage.mutableString,
            selectedRange: textView.selectedRange,
            blockStateCache: blockStateCache,
            features: features
        )
    }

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

        let buttons = UIStackView(arrangedSubviews: [foldButton, todoButton])
        buttons.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(buttons)
        for button in [foldButton, todoButton] {
            let width = button.widthAnchor.constraint(equalToConstant: 44)
            width.priority = .defaultHigh
            width.isActive = true
        }

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: bar.contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: bar.contentView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: bar.contentView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bar.contentView.bottomAnchor),
            buttons.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
            buttons.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
            buttons.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            buttons.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            buttons.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])
        return bar
    }()

    private(set) lazy var textView: OrgTextView = {
        let textView = OrgTextView(frame: .zero)
        textView.selectionForAction = { [weak self] selection in
            guard let self else { return selection }
            return self.foldState.selectionIncludingCollapsedContent(
                selection,
                in: self.textView.textStorage.mutableString,
                blockStateCache: self.blockStateCache
            )
        }
        textView.deleteSelectionForCut = { [weak self] range in
            self?.replaceSelection(range, with: "")
        }
        textView.isEditable = false
        textView.backgroundColor = OrgTheme.backgroundColor
        textView.textColor = OrgTheme.textColor
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.font = OrgTheme.bodyFont
        textView.adjustsFontForContentSizeCategory = true
        textView.typingAttributes = OrgTheme.bodyAttributes
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        textView.textStorage.delegate = self
        textView.textLayoutManager?.delegate = self
        textView.willLayout = { [weak self] in
            self?.invalidateHighlightingIfViewportWidthChanged()
        }
        textView.didLayout = { [weak self] in
            self?.updateExpandedSectionScroll()
        }
        return textView
    }()

    private var pendingSearchQuery: String?
    private var hasAppeared = false
    private var searchHighlightRange: NSRange?
    private var pendingSearchScroll: NSRange?

    init(file: FolderFileStore.FileItem, searchQuery: String? = nil) {
        self.file = file
        pendingSearchQuery = searchQuery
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
        appliedConfiguration = AppConfiguration.shared.current
        features = AppConfiguration.shared.current.features
        title = file.name
        navigationItem.largeTitleDisplayMode = .never
        textView.delegate = self
        let reorder = OrgReorderInteraction(textView: textView, folds: foldState, cache: blockStateCache)
        reorder.isEnabled = { [weak self] in self?.features.dragToReorder == true }
        reorder.performMove = { [weak self] move in
            guard let self else { return }
            pendingShortcut = nil
            textView.undoManager?.beginUndoGrouping()
            apply(move.edit, restoringFolds: foldState.snapshot().moving(move))
            textView.undoManager?.endUndoGrouping()
        }
        reorderInteraction = reorder
        layoutTransition = OrgLayoutTransition(textView: textView)
        markerTapGestureRecognizer.delegate = self
        let textTapGestureRecognizers = (textView.gestureRecognizers ?? []).compactMap {
            $0 as? UITapGestureRecognizer
        }
        textView.addGestureRecognizer(markerTapGestureRecognizer)
        // Rendered markers are direct actions; heading text keeps normal caret behaviour.
        for textTapGestureRecognizer in textTapGestureRecognizers {
            textTapGestureRecognizer.require(toFail: markerTapGestureRecognizer)
        }
        registerForTraitChanges([
            UITraitPreferredContentSizeCategory.self,
            UITraitUserInterfaceStyle.self
        ]) { (controller: FileViewController, _) in
            controller.refreshTheme()
        }
        // TextKit 2 asks its content storage delegate to build a paragraph only when
        // it is about to lay that paragraph out, so styling costs what is on screen
        // rather than what is in the document, and typing needs no styling pass.
        contentStorage?.delegate = self
        loadFile()
    }

    /// Reads the configuration, so UIKit runs this again whenever `init.org` changes it.
    override func updateProperties() {
        super.updateProperties()
        let configuration = AppConfiguration.shared.current
        guard configuration != appliedConfiguration else { return }
        appliedConfiguration = configuration
        features = configuration.features
        refreshTheme()
    }

    private func refreshTheme() {
        layoutTransition?.cancel()
        let selection = textView.selectedRange
        view.backgroundColor = OrgTheme.backgroundColor
        textView.backgroundColor = OrgTheme.backgroundColor
        textView.font = OrgTheme.bodyFont
        textView.textStorage.addAttributes(
            OrgTheme.bodyAttributes,
            range: NSRange(location: 0, length: textView.textStorage.length)
        )
        textView.selectedRange = selection
        textView.typingAttributes = OrgTheme.bodyAttributes
        invalidateHighlighting()
        textView.setNeedsLayout()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        scrollToSearchMatch()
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
            documentSession.close()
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
        documentSession.close()
        state = .loading
        textView.isEditable = false
        resetPresentationState()
        textView.text = nil
        setNeedsUpdateContentUnavailableConfiguration()

        let undoManager = textView.undoManager
        documentMarksChangesThroughUndo = undoManager != nil
        documentSession.open(undoManager: undoManager)
    }

    private func applyLoadResult(_ success: Bool, from document: OrgDocument) {
        guard success else {
            state = .failed
            textView.isEditable = false
            textView.resignFirstResponder()
            setNeedsUpdateContentUnavailableConfiguration()
            return
        }

        setText(document.loadedText)
        discardEditHistory()
        applyInitialFoldVisibility()
        document.textProvider = { [weak self] in self?.textView.text }
        textView.isEditable = true
        state = .loaded
        // Empty files open ready to type.
        if document.loadedText.isEmpty, view.window != nil {
            textView.becomeFirstResponder()
        }
        prepareSearchMatch()
        scrollToSearchMatch()
        setNeedsUpdateContentUnavailableConfiguration()
    }

    func textViewDidChange(_ textView: UITextView) {
        refreshFoldingAfterTextChange()
        recordTextChange()
        scheduleAutocapitalizationUpdate()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        clearSearchHighlight()
        keyboardToolbar.isHidden = false
        // Use the scroll inset for caret clearance throughout the document;
        // text-container padding would add extra space only after the last line.
        let toolbarInset = Self.keyboardToolbarHeight + 2 * Self.keyboardToolbarSpacing
        textView.contentInset.bottom = toolbarInset
        textView.verticalScrollIndicatorInsets.bottom = toolbarInset
        // UITextView reveals the caret as the keyboard changes its available
        // space. A separate reveal here races that scroll with the old viewport.
        updateMarkerVisibility()
        updateFoldButtonState()
        updateAutocapitalization()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        releaseExpandedSectionAnchor()
        keyboardToolbar.isHidden = true
        textView.contentInset.bottom = 0
        textView.verticalScrollIndicatorInsets.bottom = 0
        updateMarkerVisibility()
    }

    /// Every caret move lands here, including hardware-keyboard navigation and the
    /// ones `apply(_:)` makes. Keep it out of invisible folds and native checkbox
    /// syntax, and keep the keyboard's shift state honest.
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
        let selection = textView.selectedRange
        let string = textView.textStorage.mutableString
        if features.nativeCheckboxes, selection.length == 0, selection.location < string.length {
            let lineRange = string.lineRange(for: selection)
            let line = string.substring(with: lineRange)
            if let marker = OrgEditing.checkboxMarkerRange(inLine: line, includingTrailingWhitespace: true),
               let bullet = OrgEditing.listBulletRange(inLine: line),
               case .ordinary = OrgBlockParser.paragraph(
                   for: lineRange, in: string, cache: blockStateCache
               ) {
                let contentStart = lineRange.location + NSMaxRange(marker)
                if selection.location >= lineRange.location + bullet.location,
                   selection.location < contentStart {
                    textView.selectedRange = NSRange(location: contentStart, length: 0)
                    return
                }
            }
        }
        updateMarkerVisibility()
        updateFoldButtonState()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        releaseExpandedSectionAnchor()
        let point = touch.location(in: textView)
        if gestureRecognizer === markerTapGestureRecognizer {
            return foldMarkerHeading(at: point) != nil || checkboxMarkerRange(at: point) != nil
                || link(at: point) != nil
        }
        return true
    }

    @objc private func didTapMarker(_ gestureRecognizer: UITapGestureRecognizer) {
        let point = gestureRecognizer.location(in: textView)
        if let heading = foldMarkerHeading(at: point) {
            pendingShortcut = nil
            toggleFold(heading, animated: true)
        } else if let link = link(at: point) {
            followLink(link.destination)
        } else if let markerRange = checkboxMarkerRange(at: point) {
            pendingShortcut = nil
            let edit = OrgEditing.checkboxToggleEdit(
                in: textView.textStorage.mutableString,
                markerRange: markerRange,
                selectedRange: textView.selectedRange
            )
            let checks = edit.replacement == "X"
            // UIKit scrolls the caret into view after an edit, but the caret may be
            // off screen and ticking a box shouldn't jump to it.
            let originalOffset = textView.contentOffset
            applyAnimated(edit, emphasizing: checks ? markerRange : nil)
            restoreContentOffset(originalOffset)
            if checks {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    /// Undoes any scrolling UIKit did while laying out a change, except where the
    /// document no longer has enough content to support `offset`.
    private func restoreContentOffset(_ offset: CGPoint) {
        textView.layoutIfNeeded()
        textView.setContentOffset(
            CGPoint(x: offset.x, y: min(offset.y, maximumContentOffsetY)),
            animated: false
        )
    }

    private var maximumContentOffsetY: CGFloat {
        max(-textView.adjustedContentInset.top,
            textView.contentSize.height - textView.bounds.height
            + textView.adjustedContentInset.bottom)
    }

    /// Whether a change the reader asked for by tapping should be played rather
    /// than applied at once.
    private var animatesChanges: Bool {
        features.animations && viewIfLoaded?.window != nil && UIView.areAnimationsEnabled
    }

    @discardableResult
    func toggleFold(_ heading: OrgFolding.Heading, animated: Bool = false) -> OrgFolding.Visibility {
        releaseExpandedSectionAnchor()
        let animated = animated && animatesChanges
        let subtree = NSUnionRange(heading.lineRange, heading.contentRange)
        let snapshot = animated ? layoutTransition?.snapshot(of: subtree) : nil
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
        invalidateHighlighting(in: NSUnionRange(heading.lineRange, heading.contentRange))
        textView.setNeedsLayout()
        updateFoldButtonState()
        if visibility != .folded {
            expandedSectionAnchor = ExpandedSectionAnchor(
                heading: heading,
                selection: textView.selectedRange,
                minimumY: originalOffset.y
            )
            textView.preservesExpandedSection = true
            updateExpandedSectionScroll()
        } else {
            // Moving the caret out of concealed text can trigger UIKit scrolling.
            restoreContentOffset(originalOffset)
        }
        if animated {
            textView.layoutIfNeeded()
            layoutTransition?.animate(from: snapshot, to: subtree)
        }
        return visibility
    }

    /// Cycles the deepest heading containing the caret. A folded headline therefore
    /// offers expansion, while its revealed body continues to offer folding.
    @discardableResult
    internal func cycleFoldAtSelection(animated: Bool = false) -> OrgFolding.Visibility? {
        guard let heading = headingAtSelection() else { return nil }
        return toggleFold(heading, animated: animated)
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
        todoButton.isHidden = OrgEditing.taskHeading(
            in: textView.textStorage.mutableString,
            selectedRange: textView.selectedRange, blockStateCache: blockStateCache
        ) == nil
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
        textView.preservesExpandedSection = false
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
        let targetY = min(maximumContentOffsetY, max(anchor.minimumY,
            bottom - textView.bounds.height + textView.adjustedContentInset.bottom))
        guard abs(targetY - textView.contentOffset.y) > 0.5 else { return }
        textView.setContentOffset(
            CGPoint(x: textView.contentOffset.x, y: targetY),
            animated: false
        )
    }

    private func foldMarkerHeading(at point: CGPoint) -> OrgFolding.Heading? {
        guard foldState.hasFoldMarkers,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let viewportRange = layoutManager.textViewportLayoutController.viewportRange else {
            return nil
        }
        let containerPoint = CGPoint(
            x: point.x - textView.textContainerInset.left,
            y: point.y - textView.textContainerInset.top
        )
        // As wide as a checkbox's target, reaching into the empty space after the
        // title rather than over its end.
        let outset = OrgTheme.markerHitOutset
        let width = OrgTheme.markerHitLeading + OrgTheme.markerTextOffset
        var heading: OrgFolding.Heading?
        layoutManager.enumerateTextLayoutFragments(from: viewportRange.location, options: []) { fragment in
            guard fragment.layoutFragmentFrame.minY <= containerPoint.y + outset else { return false }
            guard let fragment = fragment as? TaskTextLayoutFragment,
                  let marker = fragment.foldMarkerRect,
                  CGRect(x: marker.minX - outset, y: marker.minY - outset,
                         width: width, height: marker.height + 2 * outset)
                    .offsetBy(dx: fragment.layoutFragmentFrame.minX,
                              dy: fragment.layoutFragmentFrame.minY).contains(containerPoint) else {
                return true
            }
            let offset = contentManager.offset(
                from: contentManager.documentRange.location,
                to: fragment.rangeInElement.location
            )
            heading = self.foldState.heading(
                at: offset,
                in: self.textView.textStorage.mutableString,
                blockStateCache: self.blockStateCache
            )
            return false
        }
        return heading
    }

    /// Maps a marker and its trailing spacing back to its plain-text range. The
    /// closest character alone is not enough: TextKit also returns one for taps in
    /// the empty space after a short line.
    private func checkboxMarkerRange(at point: CGPoint) -> NSRange? {
        guard let position = textView.closestPosition(to: point) else { return nil }
        let offset = textView.offset(from: textView.beginningOfDocument, to: position)
        let string = textView.textStorage.mutableString

        let lineRange = string.lineRange(for: NSRange(location: offset, length: 0))
        // Checkboxes are only drawn in ordinary text, so only there do they respond.
        guard case .ordinary = OrgBlockParser.paragraph(
            for: lineRange, in: string, cache: blockStateCache
        ), let marker = OrgEditing.checkboxMarkerRange(
            inLine: string.substring(with: lineRange), includingTrailingWhitespace: true
        ) else { return nil }
        let hitRange = NSRange(location: lineRange.location + marker.location, length: marker.length)
        // The box is wider than the marker column and overhangs the margin. The
        // target reaches a little further, but stops where the item's text starts.
        let outset = OrgTheme.markerHitOutset
        guard let textRange = textRange(for: hitRange),
              textView.firstRect(for: textRange)
                .inset(by: UIEdgeInsets(top: -outset, left: -OrgTheme.markerHitLeading,
                                        bottom: -outset, right: 0))
                .contains(point) else { return nil }
        return NSRange(location: hitRange.location, length: 3)
    }

    private func link(at point: CGPoint) -> OrgLinks.Link? {
        guard let position = textView.closestPosition(to: point) else { return nil }
        let offset = textView.offset(from: textView.beginningOfDocument, to: position)
        let string = textView.textStorage.mutableString
        let paragraph = string.lineRange(for: NSRange(location: offset, length: 0))
        guard !foldState.isHidden(offset),
              OrgLinks.supportsLinks(in: paragraph, text: string, cache: blockStateCache) else { return nil }
        for link in OrgLinks.links(in: string.substring(with: paragraph)) {
            let range = NSRange(location: paragraph.location + link.range.location, length: link.range.length)
            guard let textRange = textRange(for: range) else { continue }
            // Check every visual line of a wrapped label, excluding trailing whitespace.
            if textView.selectionRects(for: textRange).contains(where: { $0.rect.contains(point) }) {
                return link
            }
        }
        return nil
    }

    @discardableResult
    internal func followLink(_ name: String) -> Bool {
        let string = textView.textStorage.mutableString
        guard let location = OrgLinks.destination(for: name, in: string, cache: blockStateCache) else {
            return false
        }
        pendingShortcut = nil
        reveal(location)
        let selection = NSRange(location: location, length: 0)
        textView.selectedRange = selection
        textView.becomeFirstResponder()
        textView.scrollRangeToVisible(selection)
        return true
    }

    /// Unfolds whatever hides the first match of the query the file was opened from
    /// and marks it, before the text is first laid out so the highlight is there as
    /// soon as the file is. Searches the loaded text, which may differ from what the
    /// list searched. The highlight is soft, like Notes: no caret and no keyboard,
    /// and it goes away as soon as the user taps into the text.
    private func prepareSearchMatch() {
        guard let query = pendingSearchQuery else { return }
        pendingSearchQuery = nil
        guard let range = FileSearch.firstMatch(of: query, in: textView.text) else { return }
        reveal(range.location)
        searchHighlightRange = range
        pendingSearchScroll = range
    }

    /// Unfolds whatever hides `location`.
    private func reveal(_ location: Int) {
        releaseExpandedSectionAnchor()
        foldState.revealLinkDestination(
            at: location, in: textView.textStorage.mutableString, blockStateCache: blockStateCache
        )
        refreshFoldingAfterTextChange()
    }

    /// Scrolling waits for the push to finish; laying out mid-transition makes it stutter.
    private func scrollToSearchMatch() {
        guard hasAppeared, state == .loaded, let range = pendingSearchScroll else { return }
        pendingSearchScroll = nil
        textView.scrollRangeToVisible(range)
    }

    private func clearSearchHighlight() {
        pendingSearchScroll = nil
        guard let range = searchHighlightRange else { return }
        searchHighlightRange = nil
        invalidateHighlighting(inParagraphsContaining: [range])
    }

    private func refreshFoldingAfterTextChange() {
        let changedRange = foldState.refresh(
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        if let changedRange {
            // The preceding headline owns the marker for the changed body.
            let start = textView.textStorage.mutableString.paragraphRange(for: NSRange(
                location: max(0, changedRange.location - 1), length: 0
            )).location
            invalidateHighlighting(in: NSRange(
                location: start, length: NSMaxRange(changedRange) - start
            ))
        }
        updateFoldButtonState()
        textView.setNeedsLayout()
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
    private var isAutocapitalizationUpdatePending = false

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

    private func replaceSelection(_ range: NSRange, with text: String) {
        pendingShortcut = nil
        apply(OrgEditing.Edit(
            range: range,
            replacement: text,
            selectedRange: NSRange(location: range.location + text.utf16.count, length: 0)
        ))
    }

    /// Keep the subtree's final line break when replacement text would otherwise
    /// run into the following sibling. Deletion still removes it.
    private func replacementRange(for actionRange: NSRange, replacementText text: String) -> NSRange {
        let string = textView.textStorage.mutableString
        guard let last = text.last, !last.isNewline,
              actionRange.length > 0, NSMaxRange(actionRange) < string.length
        else { return actionRange }
        var contentsEnd = 0
        string.getLineStart(
            nil, end: nil, contentsEnd: &contentsEnd,
            for: NSRange(location: NSMaxRange(actionRange) - 1, length: 0)
        )
        var range = actionRange
        range.length = min(range.length, max(0, contentsEnd - range.location))
        return range
    }

    /// Typing doesn't wait for the caret to settle: `.words` must end with the first
    /// character after a prefix, or every word typed in one burst is capitalized, and
    /// it must start as soon as a shortcut like `- ` creates one. Defer past the
    /// keyboard's current insertion so the reload doesn't interrupt it.
    private func scheduleAutocapitalizationUpdate() {
        guard !isAutocapitalizationUpdatePending else { return }
        isAutocapitalizationUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            self?.isAutocapitalizationUpdatePending = false
            self?.updateAutocapitalization()
        }
    }

    private func updateMarkerVisibility() {
        // Caret scrubbing generates a stream of selection callbacks. Rebuilding
        // paragraphs (or reloading the keyboard) during that stream changes the
        // geometry UIKit is using to position the caret. Wait until it settles.
        markerVisibilityUpdate?.cancel()
        let update = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if textView.isMovingSelection {
                updateMarkerVisibility()
                return
            }
            updateAutocapitalization()
            let selection = textView.isFirstResponder ? textView.selectedRange : nil
            let previousSelection = highlightingSelection
            highlightingSelection = selection
            guard features.hideEmphasisMarkers, previousSelection != selection else { return }

            invalidateHighlighting(
                inParagraphsContaining: [previousSelection, selection].compactMap { $0 }
            )
            textView.setNeedsLayout()
        }
        markerVisibilityUpdate = update
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: update)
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
        if range.length == 0, adjustedRange != range {
            textView.selectedRange = adjustedRange
            return false
        }

        if range.length > 0, textView.markedTextRange == nil {
            let actionRange = foldState.selectionIncludingCollapsedContent(
                adjustedRange,
                in: textView.textStorage.mutableString,
                blockStateCache: blockStateCache
            )
            if actionRange != range {
                replaceSelection(
                    replacementRange(for: actionRange, replacementText: text),
                    with: text
                )
                return false
            }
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
            features: features,
            blockStateCache: blockStateCache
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
            features: features,
            blockStateCache: blockStateCache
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

    private func documentDidReload(_ text: String) {
        // Our own saves can echo back; replacing identical text would only clear undo.
        guard state == .loaded, text != textView.text else { return }

        let selectedRange = textView.selectedRange
        // Selection callbacks can run synchronously while the storage is replaced.
        // Do not let fold ranges from the previous document inspect the new string.
        resetPresentationState()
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
        clearSearchHighlight()
        textView.text = text
        textView.typingAttributes = OrgTheme.bodyAttributes
        guard textView.textStorage.length > 0 else { return }
        textView.textStorage.addAttributes(
            OrgTheme.bodyAttributes,
            range: NSRange(location: 0, length: textView.textStorage.length)
        )
    }

    private var textViewportWidth: CGFloat {
        max(0, textView.bounds.width
            - textView.textContainerInset.left - textView.textContainerInset.right)
    }

    /// Source blocks paint their background across the viewport when their fragment
    /// is made, so a new width needs new fragments.
    private func invalidateHighlightingIfViewportWidthChanged() {
        let width = textViewportWidth
        guard abs(width - laidOutViewportWidth) > 0.5 else { return }
        laidOutViewportWidth = width
        layoutTransition?.cancel()
        invalidateHighlighting()
    }

    private func resetPresentationState() {
        layoutTransition?.cancel()
        pendingTextChange = nil
        releaseExpandedSectionAnchor()
        blockStateCache.reset()
        foldState.reset()
        highlightingSelection = nil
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
            selectedRange: highlightingSelection,
            searchHighlight: searchHighlightRange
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
        let fragment = TaskTextLayoutFragment(textElement: textElement, range: nil)
        if let paragraph = textElement as? NSTextParagraph,
           paragraph.attributedString.length > 0,
           let color = paragraph.attributedString.attribute(
               .orgSourceBlockBackground,
               at: 0,
               effectiveRange: nil
           ) as? UIColor {
            fragment.sourceBlockBackground = color
            fragment.sourceBlockWidth = textViewportWidth
        }
        if foldState.hasFoldMarkers, let heading = foldState.heading(
            at: offset,
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        ), foldState.visibility(of: heading).showsFoldMarker {
            fragment.foldMarker = NSAttributedString(string: "...", attributes: [
                .font: OrgTheme.headingFont(),
                .foregroundColor: OrgTheme.blockDelimiterColor
            ])
        }
        return fragment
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
        guard let contentStorage else { return }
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
        // The document's undo manager normally marks it dirty, and keeps it honest
        // through undo and redo. Without one, nothing would, and the edit would
        // never be saved.
        if !documentMarksChangesThroughUndo {
            document?.updateChangeCount(.done)
        }
    }

    private func showSavingError() {
        guard view.window != nil, presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: "Couldn’t Save Changes",
            message: "Your edits are still here. Caprica will keep trying to save them.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    @discardableResult
    private func apply(
        _ edit: OrgEditing.Edit,
        additionalUndoEdits: [OrgEditing.Edit] = [],
        restoringFolds: OrgFolding.State.Snapshot? = nil
    ) -> EditUndoTransaction {
        prepareTextChange(replacing: edit.range, with: edit.replacement)
        let transaction = EditUndoTransaction(
            edits: [inverse(for: edit)] + additionalUndoEdits,
            folds: restoringFolds == nil ? nil : foldState.snapshot()
        )

        textView.undoManager?.registerUndo(withTarget: transaction) { [weak self, transaction] _ in
            guard let self else { return }
            if pendingShortcut?.transaction === transaction {
                pendingShortcut = nil
            }
            for undoEdit in transaction.edits {
                apply(undoEdit, restoringFolds: transaction.folds)
            }
        }
        textView.undoManager?.setActionName(restoringFolds == nil ? "Typing" : "Move Line or Heading")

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
        if let restoringFolds {
            foldState.restore(restoringFolds)
            _ = foldState.refresh(in: textView.textStorage.mutableString, blockStateCache: blockStateCache)
            invalidateHighlighting()
        }
        foldState.revealCollapsedContent(
            containing: edit.selectedRange,
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        textView.selectedRange = edit.selectedRange
        refreshFoldingAfterTextChange()
        recordTextChange()
        scheduleAutocapitalizationUpdate()
        return transaction
    }

    /// Applies an edit made by tapping rather than typing, playing the change in the
    /// lines it touches. `marker` is a range within them that pops as it changes.
    private func applyAnimated(_ edit: OrgEditing.Edit, emphasizing marker: NSRange? = nil) {
        guard animatesChanges else {
            apply(edit)
            return
        }
        let string = textView.textStorage.mutableString
        let snapshot = layoutTransition?.snapshot(of: string.lineRange(for: edit.range))
        apply(edit)
        textView.layoutIfNeeded()
        layoutTransition?.animate(
            from: snapshot,
            to: string.lineRange(for: edit.insertedRange),
            emphasizing: marker.flatMap(textRange(for:)).map(textView.firstRect(for:)).map { rect in
                // The box is drawn centred on the marker column and is wider than
                // its marker's text, overhanging the margin.
                let side = rect.height
                return CGRect(
                    x: rect.minX + OrgTheme.markerCellWidth / 2 - side / 2,
                    y: rect.midY - side / 2, width: side, height: side
                )
            }
        )
    }

    private func prepareTextChange(replacing range: NSRange, with replacement: String) {
        releaseExpandedSectionAnchor()
        let string = textView.textStorage.mutableString
        let impact = OrgBlockParser.editImpact(
            in: string,
            replacing: range,
            with: replacement
        )
        // UIKit may query layout and selection again before applying this edit.
        // Keep all cached offsets tied to the current storage until it changes.
        pendingTextChange = PendingTextChange(
            range: range,
            replacement: replacement,
            impact: impact
        )
    }

    func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: NSTextStorage.EditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        layoutTransition?.cancel()
        reorderInteraction?.textDidChange()
        releaseExpandedSectionAnchor()
        let pending = pendingTextChange
        pendingTextChange = nil
        guard let pending,
              delta == pending.replacement.utf16.count - pending.range.length else {
            // Edits that bypass shouldChangeTextIn, like the keyboard's double-space
            // period, have no old-text analysis. The storage still reports the span
            // it replaced, so shift folds past it rather than discarding them all.
            // Whole-document reloads replace every fold location this way too.
            let replacedRange = NSRange(
                location: editedRange.location,
                length: editedRange.length - delta
            )
            if replacedRange.length >= 0,
               NSMaxRange(replacedRange) <= textStorage.length - delta {
                let replacement = textStorage.mutableString.substring(with: editedRange)
                foldState.prepareForEdit(replacing: replacedRange, with: replacement)
            } else {
                foldState.reset()
            }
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
            structureChanged: pending.impact.structureChanged
        )
        if pending.impact.todoKeywordsChanged || pending.impact.delimitersChanged {
            // A directive anywhere in the file can change earlier headlines too.
            pendingBlockInvalidationStart = 0
        }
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
