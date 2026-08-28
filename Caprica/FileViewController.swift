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

    /// What `init.org` will eventually configure. Setting it takes effect on the next
    /// keystroke; the keyboard trait is brought back in line straight away, since
    /// nothing else would revisit it until the caret next moves.
    var features: OrgFeatures = .default {
        didSet {
            guard features != oldValue else { return }
            updateAutocapitalization()
        }
    }

    private let file: FolderFileStore.FileItem
    private(set) var document: OrgDocument?
    private var state: State = .loading
    private var pendingShortcut: PendingShortcut?
    private var pendingBlockInvalidationStart: Int?
    private let blockStateCache = OrgBlockParser.Cache()
    private var textChangedWhileLoading = false

    private lazy var checkboxTapGestureRecognizer = UITapGestureRecognizer(
        target: self,
        action: #selector(didTapCheckbox(_:))
    )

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
        let textTapGestureRecognizers = (textView.gestureRecognizers ?? []).compactMap {
            $0 as? UITapGestureRecognizer
        }
        textView.addGestureRecognizer(checkboxTapGestureRecognizer)
        // A checkbox tap is an edit of its state, not a request to place the insertion
        // point. Give it first refusal; on every other point the delegate rejects it
        // immediately and the text view's normal tap handling proceeds unchanged.
        for textTapGestureRecognizer in textTapGestureRecognizers {
            textTapGestureRecognizer.require(toFail: checkboxTapGestureRecognizer)
        }
        registerForTraitChanges([
            UITraitPreferredContentSizeCategory.self,
            UITraitUserInterfaceStyle.self
        ]) { (controller: FileViewController, _) in
            controller.invalidateHighlighting()
        }
        // TextKit 2 asks its content storage delegate to build a paragraph only when
        // it is about to lay that paragraph out, so styling costs what is on screen
        // rather than what is in the document, and typing needs no styling pass.
        contentStorage?.delegate = self
        loadFile()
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
        textView.text = nil
        blockStateCache.reset()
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
        textChangedWhileLoading = false
        textView.isEditable = true
        state = .loaded
        if openedWithUnexpectedContents {
            textView.resignFirstResponder()
        }
        setNeedsUpdateContentUnavailableConfiguration()
    }

    func textViewDidChange(_ textView: UITextView) {
        recordTextChange()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        updateAutocapitalization()
    }

    /// Every caret move lands here, including the ones `apply(_:)` makes, so this is
    /// where the keyboard's shift state is kept honest.
    func textViewDidChangeSelection(_ textView: UITextView) {
        updateAutocapitalization()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        checkboxMarkerRange(at: touch.location(in: textView)) != nil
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

    func textView(
        _ textView: UITextView,
        shouldChangeTextIn range: NSRange,
        replacementText text: String
    ) -> Bool {
        prepareBlockInvalidation(replacing: range, with: text)

        guard textView.markedTextRange == nil else { return true }

        let pendingShortcut = self.pendingShortcut
        self.pendingShortcut = nil

        guard OrgEditing.handlesReplacement(
            text,
            replacementRange: range,
            selectedRange: textView.selectedRange,
            features: features
        ) else { return true }

        // The storage's own string, so looking for an edit costs no copy of the
        // document.
        let string = textView.textStorage.mutableString
        if let edit = OrgEditing.edit(
            in: string,
            selectedRange: range,
            replacementText: text,
            features: features
        ) {
            if text == " ", let pendingShortcut, pendingShortcut.expectedSelection == range {
                // Fold the shortcut character's own undo into this edit's, so one undo
                // takes the reader back to the literal text they typed.
                textView.undoManager?.removeAllActions(withTarget: pendingShortcut.transaction)
                apply(edit, additionalUndoEdits: pendingShortcut.transaction.edits)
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

        return true
    }

    func orgDocument(_ document: OrgDocument, didReload text: String) {
        guard self.document === document, state == .loaded else { return }

        let selectedRange = textView.selectedRange
        document.text = text
        textView.text = text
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
        blockStateCache.reset()
        textView.undoManager?.removeAllActions()
    }

    func textContentStorage(
        _ textContentStorage: NSTextContentStorage,
        textParagraphWith range: NSRange
    ) -> NSTextParagraph? {
        guard let textStorage = textContentStorage.textStorage else { return nil }
        return OrgHighlighter.styledParagraph(
            for: range,
            in: textStorage,
            blockStateCache: blockStateCache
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
        prepareBlockInvalidation(replacing: edit.range, with: edit.replacement)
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
        textView.selectedRange = edit.selectedRange
        recordTextChange()
        return transaction
    }

    private func prepareBlockInvalidation(replacing range: NSRange, with replacement: String) {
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
