//
//  ViewController.swift
//  Caprica
//
//  Created by Michał Ciebiada on 23/08/2026.
//

import UIKit
import UniformTypeIdentifiers

@MainActor
final class ViewController: UIViewController, UIDocumentPickerDelegate {
    private nonisolated enum Section: Hashable, Sendable { case main }

    private let fileStore = FolderFileStore()
    private var storeState: FolderFileStore.State = .loading

    private lazy var collectionView: UICollectionView = {
        var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
        configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let file = dataSource.itemIdentifier(for: indexPath) else { return nil }

            let deleteAction = UIContextualAction(style: .destructive, title: "Delete") {
                [weak self] _, _, completion in
                guard let self else {
                    completion(false)
                    return
                }
                deleteFile(file, completion: completion)
            }
            deleteAction.image = UIImage(systemName: "trash")

            let renameAction = UIContextualAction(style: .normal, title: "Rename") {
                [weak self] _, _, completion in
                self?.showRenameFileAlert(for: file)
                completion(true)
            }
            renameAction.image = UIImage(systemName: "pencil")

            let swipeActions = UISwipeActionsConfiguration(actions: [deleteAction, renameAction])
            swipeActions.performsFirstActionWithFullSwipe = true
            return swipeActions
        }
        let layout = UICollectionViewCompositionalLayout.list(using: configuration)
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemBackground
        collectionView.delegate = self
        return collectionView
    }()

    private lazy var dataSource = makeDataSource()
    private var hasPrewarmedKeyboard = false
    private var pendingFileViewController: FileViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        configureNavigation()
        configureCollectionView()
        bindFileStore()
        fileStore.start()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        prewarmKeyboard()
    }

    /// Whatever first brings up the keyboard pays to load it, and that cost lands on
    /// the first file the user opens. Paying it here instead — off screen, while the
    /// list is just sitting there — keeps it out of the push transition. The field is
    /// never seen: it has no size, and resigns before the keyboard can animate in.
    private func prewarmKeyboard() {
        guard !hasPrewarmedKeyboard, let window = view.window else { return }

        let field = UITextField(frame: .zero)
        window.addSubview(field)
        // A refusal here means nothing was warmed, so leave the flag alone and let the
        // next appearance try again rather than silently skipping it forever.
        hasPrewarmedKeyboard = field.becomeFirstResponder()
        field.resignFirstResponder()
        field.removeFromSuperview()
    }

    override func updateContentUnavailableConfiguration(
        using state: UIContentUnavailableConfigurationState
    ) {
        switch storeState {
        case .loading:
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
        case .needsFolder:
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.image = UIImage(systemName: "folder.badge.plus")
            configuration.text = "Choose a Folder"
            configuration.secondaryText = "Choose or create a folder in iCloud Drive for your Org files."
            var button = UIButton.Configuration.borderedProminent()
            button.title = "Choose Folder"
            configuration.button = button
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.showFolderPicker()
            }
            contentUnavailableConfiguration = configuration
        case .folderUnavailable:
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.image = UIImage(systemName: "folder.badge.questionmark")
            configuration.text = "Folder Unavailable"
            configuration.secondaryText = "The folder may be temporarily unavailable or need permission again."
            var retryButton = UIButton.Configuration.borderedProminent()
            retryButton.title = "Try Again"
            configuration.button = retryButton
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.fileStore.retry()
            }
            var chooseButton = UIButton.Configuration.borderless()
            chooseButton.title = "Choose Folder"
            configuration.secondaryButton = chooseButton
            configuration.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in
                self?.showFolderPicker()
            }
            contentUnavailableConfiguration = configuration
        case let .available(files) where files.isEmpty:
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.image = UIImage(systemName: "doc.text")
            configuration.text = "No Files"
            configuration.secondaryText = "Tap Add to create an Org file."
            contentUnavailableConfiguration = configuration
        case .available:
            contentUnavailableConfiguration = nil
        }
    }

    private func configureNavigation() {
        title = "Files"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .add,
            primaryAction: UIAction { [weak self] _ in self?.showCreateFileAlert() }
        )
        navigationItem.rightBarButtonItem?.accessibilityLabel = "Add File"
        navigationItem.rightBarButtonItem?.isEnabled = false
    }

    private func configureCollectionView() {
        view.backgroundColor = .systemBackground
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        applySnapshot([])
    }

    private func makeDataSource() -> UICollectionViewDiffableDataSource<Section, FolderFileStore.FileItem> {
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, FolderFileStore.FileItem> {
            cell, _, file in
            var content = cell.defaultContentConfiguration()
            content.image = UIImage(systemName: "doc.text")
            content.text = file.name
            cell.contentConfiguration = content
        }

        return UICollectionViewDiffableDataSource(collectionView: collectionView) {
            collectionView, indexPath, file in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: file)
        }
    }

    private func bindFileStore() {
        fileStore.onStateChange = { [weak self] state in
            guard let self else { return }
            storeState = state
            if case let .available(updatedFiles) = state {
                navigationItem.rightBarButtonItem?.isEnabled = true
                applySnapshot(updatedFiles)
            } else {
                navigationItem.rightBarButtonItem?.isEnabled = false
                applySnapshot([])
            }
            setNeedsUpdateContentUnavailableConfiguration()
        }
    }

    private func applySnapshot(_ files: [FolderFileStore.FileItem]) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, FolderFileStore.FileItem>()
        snapshot.appendSections([.main])
        snapshot.appendItems(files)
        dataSource.apply(snapshot, animatingDifferences: view.window != nil)
    }

    private func showCreateFileAlert() {
        showFileNameAlert(title: "New File", confirmTitle: "Create") { [weak self] name in
            self?.createFile(named: name)
        }
    }

    private func showRenameFileAlert(for file: FolderFileStore.FileItem) {
        showFileNameAlert(
            title: "Rename File",
            confirmTitle: "Rename",
            initialName: file.baseName
        ) { [weak self] name in
            self?.renameFile(file, to: name)
        }
    }

    private func showFileNameAlert(
        title: String,
        confirmTitle: String,
        initialName: String = "",
        confirm: @escaping (String) -> Void
    ) {
        let alert = UIAlertController(
            title: title,
            message: nil,
            preferredStyle: .alert
        )
        let confirmAction = UIAlertAction(title: confirmTitle, style: .default) { [weak alert] _ in
            guard let name = alert?.textFields?.first?.text else { return }
            confirm(name)
        }

        alert.addTextField { [weak self, weak confirmAction] textField in
            textField.placeholder = "Filename"
            textField.text = initialName
            textField.autocapitalizationType = .none
            textField.autocorrectionType = .no
            textField.spellCheckingType = .no
            textField.clearButtonMode = .whileEditing
            textField.returnKeyType = .done

            let extensionLabel = UILabel()
            extensionLabel.text = " .\(FolderFileStore.fileExtension)"
            extensionLabel.font = .preferredFont(forTextStyle: .body)
            extensionLabel.textColor = .secondaryLabel
            extensionLabel.sizeToFit()
            textField.rightView = extensionLabel
            textField.rightViewMode = .always

            let validate = { [weak textField] in
                let text = textField?.text ?? ""
                confirmAction?.isEnabled = self?.fileStore.validatedBaseName(from: text) != nil
            }
            textField.addAction(UIAction { _ in validate() }, for: .editingChanged)
            validate()
        }

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(confirmAction)
        alert.preferredAction = confirmAction
        present(alert, animated: true) {
            alert.textFields?.first?.selectAll(nil)
        }
    }

    private func showFolderPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        guard let url = urls.first else { return }
        do {
            try fileStore.selectFolder(at: url)
        } catch {
            showError(error, title: "Couldn’t Use Folder")
        }
    }

    private func createFile(named name: String) {
        navigationItem.rightBarButtonItem?.isEnabled = false
        Task { [weak self] in
            guard let self else { return }
            defer { navigationItem.rightBarButtonItem?.isEnabled = true }

            do {
                try await fileStore.createFile(named: name)
            } catch {
                showError(error, title: "Couldn’t Create File")
            }
        }
    }

    private func renameFile(_ file: FolderFileStore.FileItem, to name: String) {
        Task { [weak self] in
            guard let self else { return }

            do {
                try await fileStore.renameFile(file, to: name)
            } catch {
                showError(error, title: "Couldn’t Rename File")
            }
        }
    }

    private func deleteFile(
        _ file: FolderFileStore.FileItem,
        completion: ((Bool) -> Void)? = nil
    ) {
        Task { [weak self] in
            guard let self else {
                completion?(false)
                return
            }

            do {
                try await fileStore.deleteFile(file)
                completion?(true)
            } catch {
                completion?(false)
                showError(error, title: "Couldn’t Delete File")
            }
        }
    }

    private func showError(_ error: Error, title: String) {
        let alert = UIAlertController(
            title: title,
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

extension ViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let file = dataSource.itemIdentifier(for: indexPath) else { return }

        // A read already in flight is from a row the user has since changed their mind
        // about: drop it, so the file that opens is the last one tapped rather than
        // whichever happened to read fastest, and so two documents never sit open on
        // the same URL.
        pendingFileViewController?.discardWithoutPresenting()

        let viewController = FileViewController(file: file)
        pendingFileViewController = viewController
        // Push once the read is done, so the file's text is already in place when the
        // screen animates in rather than appearing a beat later.
        viewController.loadThenPresent { [weak self, weak viewController] in
            guard let self, let viewController else { return }
            guard pendingFileViewController === viewController else {
                viewController.discardWithoutPresenting()
                return
            }
            pendingFileViewController = nil

            // The read is asynchronous, so the list may have moved on: an alert or the
            // folder picker may be up, or we may no longer be the top of the stack.
            guard let navigationController,
                  navigationController.topViewController === self,
                  presentedViewController == nil else {
                viewController.discardWithoutPresenting()
                return
            }
            navigationController.pushViewController(viewController, animated: true)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let file = dataSource.itemIdentifier(for: indexPath) else { return nil }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let renameAction = UIAction(
                title: "Rename",
                image: UIImage(systemName: "pencil")
            ) { [weak self] _ in
                self?.showRenameFileAlert(for: file)
            }
            let deleteAction = UIAction(
                title: "Delete",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.deleteFile(file)
            }
            return UIMenu(children: [renameAction, deleteAction])
        }
    }
}
