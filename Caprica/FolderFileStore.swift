//
//  FolderFileStore.swift
//  Caprica
//

import Foundation

nonisolated private final class DirectoryChangePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    var presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Caprica directory changes"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private let onChange: @Sendable (URL?) -> Void

    init(url: URL, onChange: @escaping @Sendable (URL?) -> Void) {
        presentedItemURL = url
        self.onChange = onChange
    }

    func presentedItemDidChange() {
        onChange(nil)
    }

    func presentedSubitemDidAppear(at url: URL) {
        onChange(nil)
    }

    func presentedSubitemDidChange(at url: URL) {
        onChange(nil)
    }

    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) {
        onChange(nil)
    }

    func presentedItemDidMove(to newURL: URL) {
        presentedItemURL = newURL
        onChange(newURL)
    }

    func accommodatePresentedItemDeletion(
        completionHandler: @escaping @Sendable (Error?) -> Void
    ) {
        onChange(nil)
        completionHandler(nil)
    }

    func accommodatePresentedSubitemDeletion(
        at url: URL,
        completionHandler: @escaping @Sendable (Error?) -> Void
    ) {
        onChange(nil)
        completionHandler(nil)
    }
}

@MainActor
final class FolderFileStore {
    nonisolated struct FileItem: Hashable, Sendable {
        let url: URL

        var name: String { url.lastPathComponent }
    }

    enum State {
        case loading
        case needsFolder
        case folderUnavailable
        case available([FileItem])
    }

    nonisolated enum StoreError: LocalizedError, Sendable {
        case invalidFolder
        case invalidName
        case fileAlreadyExists
        case couldNotCreateFile
        case couldNotDeleteFile

        var errorDescription: String? {
            switch self {
            case .invalidFolder: "Caprica couldn’t access that folder."
            case .invalidName: "Enter a valid filename."
            case .fileAlreadyExists: "A file with this name already exists."
            case .couldNotCreateFile: "The file couldn’t be created."
            case .couldNotDeleteFile: "The file couldn’t be deleted."
            }
        }
    }

    var onStateChange: ((State) -> Void)?

    private var state: State = .loading {
        didSet { onStateChange?(state) }
    }

    private static let bookmarkKey = "selectedFolderBookmark"
    private var folderURL: URL?
    private var presenter: DirectoryChangePresenter?
    private var generation = 0

    deinit {
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
        }
        folderURL?.stopAccessingSecurityScopedResource()
    }

    func start() {
        guard let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) else {
            state = .needsFolder
            return
        }

        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmark,
                options: [.withoutImplicitStartAccessing],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            try activateFolder(at: url, saveBookmark: isStale)
        } catch {
            state = .folderUnavailable
        }
    }

    func retry() {
        folderURL == nil ? start() : refresh()
    }

    func selectFolder(at url: URL) throws {
        try activateFolder(at: url, saveBookmark: true)
    }

    func refresh() {
        guard let folderURL else {
            state = .needsFolder
            return
        }

        generation += 1
        let currentGeneration = generation
        let presenter = presenter
        if case .available = state {
            // Keep the current list visible while iCloud refreshes it.
        } else {
            state = .loading
        }

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.readFiles(in: folderURL, presenter: presenter)
            }.value

            guard let self, currentGeneration == generation else { return }
            switch result {
            case let .success(files):
                state = .available(files)
            case .failure:
                state = .folderUnavailable
            }
        }
    }

    func validatedBaseName(from input: String) -> String? {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".org") {
            name.removeLast(4)
            name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let forbiddenCharacters = CharacterSet(charactersIn: "/:\0")
        guard !name.isEmpty,
              name != ".",
              name != "..",
              name.rangeOfCharacter(from: forbiddenCharacters) == nil else {
            return nil
        }
        return name
    }

    func createFile(named input: String) async throws {
        guard let baseName = validatedBaseName(from: input) else {
            throw StoreError.invalidName
        }
        guard let folderURL else {
            throw StoreError.invalidFolder
        }

        let fileURL = folderURL.appending(path: "\(baseName).org", directoryHint: .notDirectory)
        let result = await Task.detached(priority: .userInitiated) {
            Self.writeEmptyFile(at: fileURL)
        }.value

        try result.get()
        refresh()
    }

    func deleteFile(_ file: FileItem) async throws {
        guard let folderURL,
              file.url.deletingLastPathComponent().standardizedFileURL == folderURL.standardizedFileURL else {
            throw StoreError.invalidFolder
        }

        let result = await Task.detached(priority: .userInitiated) {
            Self.removeFile(at: file.url)
        }.value

        try result.get()
        refresh()
    }

    private func activateFolder(at url: URL, saveBookmark: Bool) throws {
        guard url.startAccessingSecurityScopedResource() else {
            throw StoreError.invalidFolder
        }

        do {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else {
                throw StoreError.invalidFolder
            }

            if saveBookmark {
                let bookmark = try url.bookmarkData(
                    options: .minimalBookmark,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
            }
        } catch {
            url.stopAccessingSecurityScopedResource()
            throw error
        }

        releaseCurrentFolder()
        folderURL = url
        let presenter = DirectoryChangePresenter(url: url) { [weak self] movedURL in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let movedURL {
                    do {
                        try activateFolder(at: movedURL, saveBookmark: true)
                    } catch {
                        state = .folderUnavailable
                    }
                } else {
                    refresh()
                }
            }
        }
        self.presenter = presenter
        NSFileCoordinator.addFilePresenter(presenter)
        refresh()
    }

    private func releaseCurrentFolder() {
        generation += 1
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
            self.presenter = nil
        }
        folderURL?.stopAccessingSecurityScopedResource()
        folderURL = nil
    }

    nonisolated private static func readFiles(
        in folderURL: URL,
        presenter: NSFilePresenter?
    ) -> Result<[FileItem], StoreError> {
        var coordinationError: NSError?
        var result: Result<[FileItem], StoreError> = .failure(.invalidFolder)
        let coordinator = NSFileCoordinator(filePresenter: presenter)

        coordinator.coordinate(
            readingItemAt: folderURL,
            options: .withoutChanges,
            error: &coordinationError
        ) { coordinatedURL in
            do {
                let urls = try FileManager.default.contentsOfDirectory(
                    at: coordinatedURL,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
                let files = urls
                    .filter {
                        $0.pathExtension.caseInsensitiveCompare("org") == .orderedSame
                            && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    }
                    .map(FileItem.init)
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                result = .success(files)
            } catch {
                result = .failure(.invalidFolder)
            }
        }

        return coordinationError == nil ? result : .failure(.invalidFolder)
    }

    nonisolated private static func writeEmptyFile(at fileURL: URL) -> Result<Void, StoreError> {
        var coordinationError: NSError?
        var result: Result<Void, StoreError> = .failure(.couldNotCreateFile)

        NSFileCoordinator().coordinate(
            writingItemAt: fileURL,
            options: [],
            error: &coordinationError
        ) { coordinatedURL in
            do {
                try Data().write(to: coordinatedURL, options: .withoutOverwriting)
                result = .success(())
            } catch CocoaError.fileWriteFileExists {
                result = .failure(.fileAlreadyExists)
            } catch {
                result = .failure(.couldNotCreateFile)
            }
        }

        return coordinationError == nil ? result : .failure(.couldNotCreateFile)
    }

    nonisolated private static func removeFile(at fileURL: URL) -> Result<Void, StoreError> {
        var coordinationError: NSError?
        var result: Result<Void, StoreError> = .failure(.couldNotDeleteFile)

        NSFileCoordinator().coordinate(
            writingItemAt: fileURL,
            options: .forDeleting,
            error: &coordinationError
        ) { coordinatedURL in
            do {
                try FileManager.default.removeItem(at: coordinatedURL)
                result = .success(())
            } catch {
                result = .failure(.couldNotDeleteFile)
            }
        }

        return coordinationError == nil ? result : .failure(.couldNotDeleteFile)
    }

}
