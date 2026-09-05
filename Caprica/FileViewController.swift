//
//  FileViewController.swift
//  Caprica
//

import UIKit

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
                refreshFoldPresentationAfterEmphasisChange()
            }
        }
    }

    private let file: FolderFileStore.FileItem
    private(set) var document: OrgDocument?
    private var state: State = .loading
    private var pendingShortcut: PendingShortcut?
    private var pendingBlockInvalidationStart: Int?
    private let blockStateCache = OrgBlockParser.Cache()
    private var textChangedWhileLoading = false
    private let foldState = OrgFolding.State()
    private var lastFoldPresentationWidth: CGFloat?
    private var highlightingSelection: NSRange?

    private static let minimumExpandedFoldHitWidth: CGFloat = 44
    private static let expandedFoldHitSlop: CGFloat = 12

    private lazy var checkboxTapGestureRecognizer = UITapGestureRecognizer(
        target: self,
        action: #selector(didTapCheckbox(_:))
    )
    private lazy var foldTapGestureRecognizer = UITapGestureRecognizer(
        target: self,
        action: #selector(didTapFold(_:))
    )
    private let foldOverlayView = FoldOverlayView()

    let textView: UITextView = {
        let textView = UITextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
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
        // Keep fold markers in the scroll view's content coordinates. A sibling
        // constrained to the keyboard guide gets its own animated resize and can
        // visibly drift away from the text during keyboard transitions.
        textView.addSubview(foldOverlayView)

        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            textView.topAnchor.constraint(equalTo: containerView.topAnchor),
            textView.bottomAnchor.constraint(equalTo: containerView.keyboardLayoutGuide.topAnchor)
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
            controller.lastFoldPresentationWidth = nil
            controller.view.setNeedsLayout()
        }
        // TextKit 2 asks its content storage delegate to build a paragraph only when
        // it is about to lay that paragraph out, so styling costs what is on screen
        // rather than what is in the document, and typing needs no styling pass.
        contentStorage?.delegate = self
        loadFile()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Keyboard transitions change only the viewport height and run this method
        // on every animation frame. Text geometry changes only with width, so do not
        // rebuild the overlay for those height-only layout passes.
        guard lastFoldPresentationWidth != textView.bounds.width else { return }
        lastFoldPresentationWidth = textView.bounds.width
        updateFoldPresentation()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // An empty file is there to be typed into, so bring the keyboard up now:
        // raising it before the push commits lets UIKit run it as part of the
        // transition rather than as a second animation part-way through. A file with
        // contents is there to be read first, so leave it to the reader to tap in.
        // Only on the way in: coming back from a cancelled swipe shouldn't re-raise a
        // keyboard the reader has since dismissed.
        if isMovingToParent, file.isEmpty, textView.text.isEmpty {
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
            // A known-empty file is already usable while UIDocument finishes opening.
            // Covering it with a loading view would flash a spinner through the push.
            contentUnavailableConfiguration = file.isEmpty
                ? nil
                : UIContentUnavailableConfiguration.loading()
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
        textChangedWhileLoading = false
        // The directory scan has already established that a zero-byte file is empty.
        // Let it participate in first-responder setup before the push starts instead
        // of waiting for UIDocument's asynchronous open completion.
        textView.isEditable = file.isEmpty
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

        let openedWithUnexpectedContents = file.isEmpty && !document.text.isEmpty
        if textChangedWhileLoading, document.text.isEmpty {
            // Opening a local empty file normally completes long before a key can be
            // pressed. Still, never discard input if the user beats that completion.
            document.text = textView.text
            document.updateChangeCount(.done)
        } else {
            textView.text = document.text
            discardEditHistory()
        }
        applyInitialFoldVisibility()
        textChangedWhileLoading = false
        textView.isEditable = true
        state = .loaded
        if openedWithUnexpectedContents {
            textView.resignFirstResponder()
        }
        setNeedsUpdateContentUnavailableConfiguration()
    }

    func textViewDidChange(_ textView: UITextView) {
        refreshFoldingAfterTextChange()
        recordTextChange()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        updateEmphasisMarkerVisibility(for: textView.selectedRange)
        updateAutocapitalization()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        updateEmphasisMarkerVisibility(for: nil)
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
        updateEmphasisMarkerVisibility(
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
        textView.textLayoutManager?.ensureLayout(for: textView.bounds)
        updateFoldPresentation()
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

    /// Every heading owns the same left-side target, including leaves where tapping
    /// it intentionally does nothing. A folded heading additionally gets first
    /// refusal across its visible headline and ellipsis, so the first tap reveals
    /// its subtree instead of moving the insertion point.
    private func headingLocation(at point: CGPoint) -> Int? {
        let string = textView.textStorage.mutableString
        for heading in foldState.visibleCollapsedHeadings(
            in: string,
            blockStateCache: blockStateCache
        ) where foldedHeading(heading, contains: point) {
            return heading.lineRange.location
        }

        guard let position = textView.closestPosition(to: point) else { return nil }
        let offset = textView.offset(from: textView.beginningOfDocument, to: position)
        guard offset >= 0, offset < string.length else { return nil }

        let lineRange = string.lineRange(
            for: NSRange(location: offset, length: 0)
        )
        guard !foldState.isHidden(lineRange.location),
              let outlineHeading = OrgFolding.outlineHeading(
                  at: lineRange,
                  in: string,
                  blockStateCache: blockStateCache
              ),
              let markerTextRange = textRange(for: outlineHeading.markerRange) else {
            return nil
        }

        let markerRect = textView.firstRect(for: markerTextRange)
        // Treat the marker as a control in the leading gutter. The extra room
        // covers the separating whitespace and normal finger imprecision without
        // claiming the rest of the headline from cursor placement.
        let hitMaxX = max(
            Self.minimumExpandedFoldHitWidth,
            markerRect.maxX + Self.expandedFoldHitSlop
        )
        guard markerRect.minY <= point.y,
              point.y <= markerRect.maxY,
              point.x <= hitMaxX else {
            return nil
        }
        return outlineHeading.lineRange.location
    }

    private func foldedHeading(
        _ heading: OrgFolding.Heading,
        contains point: CGPoint
    ) -> Bool {
        if let markerTextRange = textRange(for: heading.markerRange) {
            let markerRect = textView.firstRect(for: markerTextRange)
            if markerRect.minY <= point.y,
               point.y <= markerRect.maxY,
               point.x <= markerRect.maxX {
                return true
            }
        }

        if headlineRects(for: heading).contains(where: { $0.contains(point) }) {
            return true
        }
        return foldMarkerGeometry(for: heading)?.hitRect.contains(point) == true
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
        if let changedRange = foldState.refresh(
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        ) {
            invalidateHighlighting(in: changedRange)
        }
        updateFoldPresentation()
    }

    private func updateFoldPresentation() {
        guard isViewLoaded, textView.bounds.height > 0 else { return }
        // Attribute invalidation and viewport layout are lazy in TextKit 2. Resolve
        // the visible paragraphs before asking for headline rectangles, otherwise
        // markers can retain geometry from the pre-folded document.
        textView.textLayoutManager?.ensureLayout(for: textView.bounds)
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
        var accessibilityActions: [UIAccessibilityCustomAction] = []
        for heading in foldState.visibleFoldableHeadings(
            in: string,
            blockStateCache: blockStateCache
        ) {
            let visibility = foldState.visibility(of: heading)
            if visibility.showsFoldMarker,
               let geometry = foldMarkerGeometry(for: heading) {
                markerOrigins.append(geometry.origin)
            }
            accessibilityActions.append(
                foldAccessibilityAction(
                    for: heading,
                    in: string,
                    visibility: visibility
                )
            )
        }
        foldOverlayView.markerOrigins = markerOrigins
        textView.accessibilityCustomActions = accessibilityActions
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

    private func updateEmphasisMarkerVisibility(for selection: NSRange?) {
        let previousSelection = highlightingSelection
        highlightingSelection = selection
        guard features.hideEmphasisMarkers, previousSelection != selection else { return }

        invalidateHighlighting(
            inParagraphsContaining: [previousSelection, selection].compactMap { $0 }
        )
        refreshFoldPresentationAfterEmphasisChange()
    }

    private func refreshFoldPresentationAfterEmphasisChange() {
        guard isViewLoaded, !foldOverlayView.markerOrigins.isEmpty else { return }
        textView.textLayoutManager?.ensureLayout(for: textView.bounds)
        updateFoldPresentation()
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
        lastFoldPresentationWidth = nil
        view.setNeedsLayout()
    }

    private func resetPresentationState() {
        blockStateCache.reset()
        foldState.reset()
        highlightingSelection = nil
        foldOverlayView.markerOrigins = []
        textView.accessibilityCustomActions = []
    }

    private func applyInitialFoldVisibility() {
        foldState.applyInitialVisibility(
            in: textView.textStorage.mutableString,
            blockStateCache: blockStateCache
        )
        invalidateHighlighting()
        lastFoldPresentationWidth = nil
        view.setNeedsLayout()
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
        if state == .loading {
            textChangedWhileLoading = true
            return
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
        foldState.prepareForEdit(replacing: range, with: replacement)
        let string = textView.textStorage.mutableString
        let impact = OrgBlockParser.editImpact(
            in: string,
            replacing: range,
            with: replacement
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
