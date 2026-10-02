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

    private let searchController = UISearchController(searchResultsController: nil)
    private var searchQuery = ""
    private var searchTask: Task<Void, Never>?
    /// Content matches are still being searched for, so an empty list isn't final.
    private var isSearchPending = false
    /// The Search key was pressed before content matches finished.
    private var opensTopResultWhenSearchFinishes = false
    private var isFiltering: Bool { FileSearch.isActive(searchQuery) }

    private lazy var addButtonItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            systemItem: .add,
            primaryAction: UIAction { [weak self] _ in self?.showCreateFileAlert() }
        )
        item.accessibilityLabel = "Add File"
        // Keep it a separate button beside the search field, not part of its capsule.
        item.sharesBackground = false
        item.isEnabled = false
        return item
    }()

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
        // Like Messages, the first row has no top separator.
        configuration.itemSeparatorHandler = { indexPath, sectionConfiguration in
            var configuration = sectionConfiguration
            if indexPath.item == 0 {
                configuration.topSeparatorVisibility = .hidden
            }
            return configuration
        }
        let layout = UICollectionViewCompositionalLayout.list(using: configuration)
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemBackground
        collectionView.delegate = self
        return collectionView
    }()

    private lazy var dataSource = makeDataSource()

    override func viewDidLoad() {
        super.viewDidLoad()
        configureNavigation()
        configureCollectionView()
        bindFileStore()
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshFiles),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    @objc private func refreshFiles() {
        fileStore.retry()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(false, animated: animated)
        refreshFiles()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // FileViewController has its own keyboard toolbar.
        navigationController?.setToolbarHidden(true, animated: animated)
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
        case .available where isFiltering && !isSearchPending && dataSource.snapshot().numberOfItems == 0:
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.search()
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
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.searchTextField.addAction(
            UIAction { [weak self] _ in self?.openTopResult() }, for: .primaryActionTriggered
        )
        navigationItem.searchController = searchController
        navigationItem.searchBarPlacementAllowsToolbarIntegration = true
        definesPresentationContext = true
        toolbarItems = [navigationItem.searchBarPlacementBarButtonItem, addButtonItem]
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
        fileStore.onConfigurationError = { [weak self] error in
            guard let self else { return }
            let alert = UIAlertController(
                title: "Couldn’t Load init.org", message: error.localizedDescription,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            let controller = navigationController?.topViewController ?? self
            guard controller.presentedViewController == nil else { return }
            controller.present(alert, animated: true)
        }

        fileStore.onStateChange = { [weak self] state in
            guard let self else { return }
            storeState = state
            if case .available = state {
                addButtonItem.isEnabled = true
            } else {
                addButtonItem.isEnabled = false
            }
            applyFilter()
        }
    }

    /// Shows the store's files narrowed by the search query, once the background
    /// search over names and contents finishes.
    private func applyFilter() {
        searchTask?.cancel()
        isSearchPending = false
        opensTopResultWhenSearchFinishes = false
        guard case let .available(files) = storeState else {
            showFiles([])
            return
        }
        guard isFiltering else {
            showFiles(files)
            return
        }

        // Keep the current list until the full results arrive. Showing name matches first
        // would drop files that match by content only to add them back a moment later.
        let query = searchQuery
        isSearchPending = true
        setNeedsUpdateContentUnavailableConfiguration()
        searchTask = Task { [weak self, fileStore] in
            let matches = await fileStore.search(query, in: files)
            guard !Task.isCancelled, let self else { return }
            isSearchPending = false
            showFiles(matches)
            if opensTopResultWhenSearchFinishes {
                opensTopResultWhenSearchFinishes = false
                openTopResult()
            }
        }
    }

    /// The Search key opens the first match, waiting for content matches if needed.
    private func openTopResult() {
        guard isFiltering else { return }
        if isSearchPending {
            opensTopResultWhenSearchFinishes = true
        } else if let file = dataSource.itemIdentifier(for: IndexPath(item: 0, section: 0)) {
            open(file)
        }
    }

    private func open(_ file: FolderFileStore.FileItem) {
        let viewController = FileViewController(file: file, searchQuery: isFiltering ? searchQuery : nil)
        navigationController?.pushViewController(viewController, animated: true)
    }

    private func showFiles(_ files: [FolderFileStore.FileItem]) {
        applySnapshot(files)
        setNeedsUpdateContentUnavailableConfiguration()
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
        addButtonItem.isEnabled = false
        Task { [weak self] in
            guard let self else { return }
            defer { addButtonItem.isEnabled = true }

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

extension ViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let query = searchController.searchBar.text ?? ""
        guard query != searchQuery else { return }
        searchQuery = query
        applyFilter()
    }
}

extension ViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let file = dataSource.itemIdentifier(for: indexPath) else { return }

        open(file)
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
