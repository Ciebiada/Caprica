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

            let swipeActions = UISwipeActionsConfiguration(actions: [deleteAction])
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

    override func viewDidLoad() {
        super.viewDidLoad()
        configureNavigation()
        configureCollectionView()
        bindFileStore()
        fileStore.start()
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
        let alert = UIAlertController(
            title: "New File",
            message: nil,
            preferredStyle: .alert
        )
        alert.addTextField { textField in
            textField.placeholder = "Filename"
            textField.autocapitalizationType = .none
            textField.autocorrectionType = .no
            textField.spellCheckingType = .no
            textField.clearButtonMode = .whileEditing
            textField.returnKeyType = .done

            let extensionLabel = UILabel()
            extensionLabel.text = " .org"
            extensionLabel.font = .preferredFont(forTextStyle: .body)
            extensionLabel.textColor = .secondaryLabel
            extensionLabel.sizeToFit()
            textField.rightView = extensionLabel
            textField.rightViewMode = .always
        }

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let createAction = UIAlertAction(title: "Create", style: .default) { [weak self, weak alert] _ in
            guard let self, let name = alert?.textFields?.first?.text else { return }
            createFile(named: name)
        }
        createAction.isEnabled = false
        alert.addAction(createAction)
        alert.preferredAction = createAction

        alert.textFields?.first?.addAction(UIAction { [weak self, weak alert, weak createAction] _ in
            let text = alert?.textFields?.first?.text ?? ""
            createAction?.isEnabled = self?.fileStore.validatedBaseName(from: text) != nil
        }, for: .editingChanged)
        present(alert, animated: true)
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

        let viewController = FileViewController(file: file)
        navigationController?.pushViewController(viewController, animated: true)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let file = dataSource.itemIdentifier(for: indexPath) else { return nil }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let deleteAction = UIAction(
                title: "Delete",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.deleteFile(file)
            }
            return UIMenu(children: [deleteAction])
        }
    }
}
