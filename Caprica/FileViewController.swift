//
//  FileViewController.swift
//  Caprica
//

import UIKit

@MainActor
final class FileViewController: UIViewController, UITextViewDelegate, OrgDocumentDelegate {
    private enum State {
        case loading
        case loaded
        case failed
    }

    private let file: FolderFileStore.FileItem
    private var document: OrgDocument?
    private var state: State = .loading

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
        registerForTraitChanges([
            UITraitPreferredContentSizeCategory.self,
            UITraitUserInterfaceStyle.self
        ]) { (self: FileViewController, _) in
            self.refreshStyles()
        }
        loadFile()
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

    private func loadFile() {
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
                guard success else {
                    self.state = .failed
                    self.setNeedsUpdateContentUnavailableConfiguration()
                    return
                }

                self.textView.text = document.text
                self.textView.isEditable = true
                self.state = .loaded
                self.refreshStyles()
                self.setNeedsUpdateContentUnavailableConfiguration()
            }
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        document?.text = textView.text
        document?.updateChangeCount(.done)
        if textView.markedTextRange == nil {
            refreshStyles()
        }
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
        refreshStyles()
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
}
