//
//  FileViewController.swift
//  Caprica
//

import UIKit

@MainActor
final class FileViewController: UIViewController, UITextViewDelegate, OrgDocumentDelegate {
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

    private let file: FolderFileStore.FileItem
    private var document: OrgDocument?
    private var state: State = .loading
    private var pendingShortcut: PendingShortcut?
    private var hasStartedLoading = false
    private var pendingPresentation: (@MainActor () -> Void)?

    /// Hidden and empty. It exists purely to give the keyboard layout guide a
    /// constraint to drive: that keeps the guide's frame maintained and gets us one
    /// layout pass per frame of the keyboard animation, inside UIKit's own animation,
    /// without the text view itself ever changing size.
    private let keyboardTracker = UIView()

    private let textView: UITextView = {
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

        keyboardTracker.isHidden = true
        keyboardTracker.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(keyboardTracker)

        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            textView.topAnchor.constraint(equalTo: containerView.topAnchor),
            textView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),

            keyboardTracker.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            keyboardTracker.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            keyboardTracker.topAnchor.constraint(equalTo: containerView.keyboardLayoutGuide.topAnchor),
            keyboardTracker.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
        ])

        view = containerView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = file.name
        navigationItem.largeTitleDisplayMode = .never
        textView.delegate = self
        registerForTraitChanges([
            UITraitPreferredContentSizeCategory.self,
            UITraitUserInterfaceStyle.self
        ]) { (controller: FileViewController, _) in
            controller.refreshStyles()
        }
        if !hasStartedLoading {
            loadFile()
        }
        setNeedsUpdateContentUnavailableConfiguration()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // An empty file is there to be typed into, so bring the keyboard up now:
        // raising it before the push commits lets UIKit run it as part of the
        // transition rather than as a second animation part-way through. A file with
        // contents is there to be read first, so leave it to the reader to tap in.
        // Only on the way in: coming back from a cancelled swipe shouldn't re-raise a
        // keyboard the reader has since dismissed.
        if isMovingToParent, state == .loaded, textView.text.isEmpty {
            textView.becomeFirstResponder()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Inset for the keyboard instead of resizing the text view: a bounds change
        // would make TextKit re-lay-out the document on every frame of the keyboard
        // animation, whereas a content inset doesn't touch layout at all. The safe
        // area is subtracted because the text view's automatic inset adjustment
        // already covers it, and the keyboard sits on top of it.
        let bottomInset = max(0, keyboardTracker.frame.height - view.safeAreaInsets.bottom)
        guard textView.contentInset.bottom != bottomInset else { return }
        let isCoveringMore = bottomInset > textView.contentInset.bottom
        textView.contentInset.bottom = bottomInset
        textView.verticalScrollIndicatorInsets.bottom = bottomInset

        // Shrinking the text view used to bring the caret back into view by itself.
        // An inset doesn't, so as the keyboard covers more of the text, ask for it.
        if isCoveringMore, textView.isFirstResponder {
            textView.scrollRangeToVisible(textView.selectedRange)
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
            document?.close(completionHandler: nil)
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

    /// Reads the file, then calls `present`. Presenting only once the text is in hand
    /// means the pushed screen appears with its contents already laid out, instead of
    /// filling in a beat after it arrives.
    func loadThenPresent(_ present: @escaping @MainActor () -> Void) {
        pendingPresentation = present
        loadFile()
    }

    /// Releases the document for a controller that was loaded but then never
    /// presented, since `didMove(toParent:)` won't run to close it.
    func discardWithoutPresenting() {
        document?.close(completionHandler: nil)
        document = nil
    }

    private func loadFile() {
        hasStartedLoading = true
        state = .loading
        textView.isEditable = false
        textView.text = nil
        setNeedsUpdateContentUnavailableConfiguration()

        let document = OrgDocument(fileURL: file.url)
        document.delegate = self
        self.document = document
        document.open { [weak self, document] success in
            MainActor.assumeIsolated {
                guard let self, self.document === document else { return }
                self.applyLoadResult(success, from: document)

                let present = self.pendingPresentation
                self.pendingPresentation = nil
                present?()
            }
        }
    }

    private func applyLoadResult(_ success: Bool, from document: OrgDocument) {
        guard success else {
            state = .failed
            textView.isEditable = false
            setNeedsUpdateContentUnavailableConfiguration()
            return
        }

        textView.text = document.text
        discardEditHistory()
        textView.isEditable = true
        state = .loaded
        refreshStyles()
        setNeedsUpdateContentUnavailableConfiguration()
    }

    func textViewDidChange(_ textView: UITextView) {
        recordTextChange()
    }

    func textView(
        _ textView: UITextView,
        shouldChangeTextIn range: NSRange,
        replacementText text: String
    ) -> Bool {
        guard textView.markedTextRange == nil else { return true }

        let pendingShortcut = self.pendingShortcut
        self.pendingShortcut = nil

        guard OrgEditing.handlesReplacement(text) else { return true }

        if let edit = OrgEditing.edit(
            in: textView.text,
            selectedRange: range,
            replacementText: text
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
            in: textView.text,
            selectedRange: range,
            replacementText: text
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
        refreshStyles()
    }

    /// Drops undo edits and any armed shortcut after the text has been replaced
    /// wholesale. Their ranges index text that is no longer there, and applying one
    /// would raise an out-of-bounds exception against the new storage.
    private func discardEditHistory() {
        pendingShortcut = nil
        textView.undoManager?.removeAllActions()
    }

    private func refreshStyles() {
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: UIColor.label
        ]
        let fullRange = NSRange(location: 0, length: textView.textStorage.length)
        let undoManager = textView.undoManager

        undoManager?.disableUndoRegistration()
        textView.textStorage.beginEditing()
        textView.textStorage.setAttributes(baseAttributes, range: fullRange)
        for style in OrgHighlighter.styles(in: textView.text) {
            textView.textStorage.addAttributes(style.attributes, range: style.range)
        }
        textView.textStorage.endEditing()
        undoManager?.enableUndoRegistration()

        textView.typingAttributes = baseAttributes
    }

    private func recordTextChange() {
        document?.text = textView.text
        document?.updateChangeCount(.done)
        if textView.markedTextRange == nil {
            refreshStyles()
        }
    }

    @discardableResult
    private func apply(
        _ edit: OrgEditing.Edit,
        additionalUndoEdits: [OrgEditing.Edit] = []
    ) -> EditUndoTransaction {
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

        textView.textStorage.replaceCharacters(in: edit.range, with: edit.replacement)
        textView.selectedRange = edit.selectedRange
        recordTextChange()
        return transaction
    }

    private func inverse(for edit: OrgEditing.Edit) -> OrgEditing.Edit {
        OrgEditing.Edit(
            range: edit.insertedRange,
            replacement: textView.textStorage.mutableString.substring(with: edit.range),
            selectedRange: textView.selectedRange
        )
    }
}

#if DEBUG
extension FileViewController {
    var textViewForTesting: UITextView { textView }
}
#endif
