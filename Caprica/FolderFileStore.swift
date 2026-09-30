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
    nonisolated static let fileExtension = "org"

    nonisolated struct FileItem: Hashable, Sendable {
        let url: URL

        var name: String { url.lastPathComponent }
        var baseName: String { url.deletingPathExtension().lastPathComponent }
    }

    enum State: Equatable {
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
        case couldNotRenameFile

        var errorDescription: String? {
            switch self {
            case .invalidFolder: "Caprica couldn’t access that folder."
            case .invalidName: "Enter a valid filename."
            case .fileAlreadyExists: "A file with this name already exists."
            case .couldNotCreateFile: "The file couldn’t be created."
            case .couldNotDeleteFile: "The file couldn’t be deleted."
            case .couldNotRenameFile: "The file couldn’t be renamed."
            }
        }
    }

    var onStateChange: ((State) -> Void)?
    var onConfigurationError: ((Error) -> Void)?
    private var configurationSource: String?

    private var state: State = .loading {
        didSet {
            if state != oldValue { onStateChange?(state) }
        }
    }

    private static let bookmarkKey = "selectedFolderBookmark"
    private var folderURL: URL?
    private var presenter: DirectoryChangePresenter?
    private var generation = 0
    private var refreshInProgress = false
    private var refreshRequested = false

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
        guard !refreshInProgress else {
            refreshRequested = true
            return
        }

        refreshInProgress = true
        let currentGeneration = generation
        let presenter = presenter
        let previousSource = configurationSource
        if case .available = state {
            // Keep the current list visible while iCloud refreshes it.
        } else {
            state = .loading
        }

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                let files = Self.readFiles(in: folderURL, presenter: presenter)
                let configuration = Result {
                    try Self.readConfigurationSource(in: folderURL, previousSource: previousSource)
                }
                return (files: files, configuration: configuration)
            }.value

            guard let self else { return }
            refreshInProgress = false
            if currentGeneration == generation {
                switch result.files {
                case let .success(files):
                    state = .available(files)
                    do {
                        if let source = try result.configuration.get() {
                            configurationSource = source
                            applyConfiguration(from: source, generation: currentGeneration)
                        }
                    } catch {
                        onConfigurationError?(error)
                    }
                case .failure:
                    state = .folderUnavailable
                }
            }
            if refreshRequested {
                refreshRequested = false
                refresh()
            }
        }
    }

    /// Keeps the files whose name or contents match, in their original order.
    /// Returns early with what it has found if the calling task is cancelled.
    func search(_ query: String, in files: [FileItem]) async -> [FileItem] {
        await Self.search(query, in: files, presenter: presenter)
    }

    @concurrent
    nonisolated private static func search(
        _ query: String, in files: [FileItem], presenter: NSFilePresenter?
    ) async -> [FileItem] {
        var matches: [FileItem] = []
        for file in files {
            if Task.isCancelled { break }
            if FileSearch.firstMatch(of: query, in: file.name) != nil
                || FileSearch.firstMatch(of: query, in: (try? readText(at: file.url, presenter: presenter)) ?? "") != nil {
                matches.append(file)
            }
        }
        return matches
    }

    nonisolated private static func readText(at url: URL, presenter: NSFilePresenter? = nil) throws -> String {
        var coordinationError: NSError?
        var contents: Result<String, Error> = .success("")
        NSFileCoordinator(filePresenter: presenter).coordinate(
            readingItemAt: url, options: [], error: &coordinationError
        ) { url in
            contents = Result { try String(contentsOf: url, encoding: .utf8) }
        }
        if let coordinationError { throw coordinationError }
        return try contents.get()
    }

    /// Runs `init.org` apart from the refresh, so a script that never returns cannot
    /// hold up the file list.
    private func applyConfiguration(from source: String, generation: Int) {
        Task { [weak self] in
            let result = await Self.evaluateConfiguration(source)
            guard let self, generation == self.generation, configurationSource == source else { return }
            do {
                AppConfiguration.shared.apply(try result.get())
            } catch {
                onConfigurationError?(error)
            }
        }
    }

    func validatedBaseName(from input: String) -> String? {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".\(Self.fileExtension)"
        if name.lowercased().hasSuffix(suffix) {
            name.removeLast(suffix.count)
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

        let fileURL = fileURL(forBaseName: baseName, in: folderURL)
        let presenter = presenter
        let result = await Task.detached(priority: .userInitiated) {
            Self.writeEmptyFile(at: fileURL, presenter: presenter)
        }.value

        try result.get()
        refresh()
    }

    func renameFile(_ file: FileItem, to input: String) async throws {
        guard let baseName = validatedBaseName(from: input) else {
            throw StoreError.invalidName
        }

        let destinationURL = fileURL(forBaseName: baseName, in: try folderURL(containing: file))
        guard destinationURL.standardizedFileURL != file.url.standardizedFileURL else { return }

        let presenter = presenter
        let result = await Task.detached(priority: .userInitiated) {
            Self.moveFile(at: file.url, to: destinationURL, presenter: presenter)
        }.value

        try result.get()
        refresh()
    }

    func deleteFile(_ file: FileItem) async throws {
        _ = try folderURL(containing: file)

        let presenter = presenter
        let result = await Task.detached(priority: .userInitiated) {
            Self.removeFile(at: file.url, presenter: presenter)
        }.value

        try result.get()
        refresh()
    }

    private func folderURL(containing file: FileItem) throws -> URL {
        guard let folderURL,
              file.url.deletingLastPathComponent().standardizedFileURL == folderURL.standardizedFileURL else {
            throw StoreError.invalidFolder
        }
        return folderURL
    }

    private func fileURL(forBaseName baseName: String, in folderURL: URL) -> URL {
        folderURL.appending(path: "\(baseName).\(Self.fileExtension)", directoryHint: .notDirectory)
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
        configurationSource = nil
        AppConfiguration.shared.apply(OrgConfiguration())
        refreshRequested = false
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
            self.presenter = nil
        }
        folderURL?.stopAccessingSecurityScopedResource()
        folderURL = nil
    }

    nonisolated private static let configurationTimeLimit: TimeInterval = 2

    /// Resumes its continuation once, for whichever of the script and the timeout
    /// finishes first.
    nonisolated private final class FirstResult: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Result<OrgConfiguration, Error>, Never>?

        init(_ continuation: CheckedContinuation<Result<OrgConfiguration, Error>, Never>) {
            self.continuation = continuation
        }

        func resume(_ result: Result<OrgConfiguration, Error>) {
            lock.lock()
            let continuation = continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(returning: result)
        }
    }

    /// JavaScriptCore cannot be interrupted, so a script that does not finish keeps
    /// its own low-priority thread. The configuration is reported as failed and
    /// nothing else waits for it.
    nonisolated private static func evaluateConfiguration(
        _ source: String
    ) async -> Result<OrgConfiguration, Error> {
        await withCheckedContinuation { continuation in
            let first = FirstResult(continuation)
            let thread = Thread {
                first.resume(Result { try OrgConfiguration.evaluate(source) })
            }
            thread.qualityOfService = .utility
            thread.start()
            DispatchQueue.global().asyncAfter(deadline: .now() + configurationTimeLimit) {
                first.resume(.failure(OrgConfiguration.ConfigurationError(
                    message: "init.org didn’t finish within \(Int(configurationTimeLimit)) seconds, "
                        + "so its settings weren’t applied."
                )))
            }
        }
    }

    /// The text of `init.org`, or nil when it is the same as `previousSource`.
    nonisolated private static func readConfigurationSource(
        in folder: URL, previousSource: String?
    ) throws -> String? {
        let source: String
        do {
            source = try readText(at: folder.appendingPathComponent("init.org"))
        } catch CocoaError.fileReadNoSuchFile {
            source = ""
        }
        return source == previousSource ? nil : source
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
                let keys: [URLResourceKey] = [.isRegularFileKey]
                let urls = try FileManager.default.contentsOfDirectory(
                    at: coordinatedURL,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles]
                )
                let files = urls
                    .compactMap { url -> FileItem? in
                        guard url.pathExtension.caseInsensitiveCompare(fileExtension) == .orderedSame,
                              let values = try? url.resourceValues(forKeys: Set(keys)),
                              values.isRegularFile == true else {
                            return nil
                        }
                        return FileItem(url: url)
                    }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                result = .success(files)
            } catch {
                result = .failure(.invalidFolder)
            }
        }

        return coordinationError == nil ? result : .failure(.invalidFolder)
    }

    nonisolated private static func writeEmptyFile(
        at fileURL: URL,
        presenter: NSFilePresenter?
    ) -> Result<Void, StoreError> {
        var coordinationError: NSError?
        var result: Result<Void, StoreError> = .failure(.couldNotCreateFile)

        NSFileCoordinator(filePresenter: presenter).coordinate(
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

    nonisolated private static func moveFile(
        at sourceURL: URL,
        to destinationURL: URL,
        presenter: NSFilePresenter?
    ) -> Result<Void, StoreError> {
        var coordinationError: NSError?
        var result: Result<Void, StoreError> = .failure(.couldNotRenameFile)
        let coordinator = NSFileCoordinator(filePresenter: presenter)

        coordinator.coordinate(
            writingItemAt: sourceURL,
            options: .forMoving,
            writingItemAt: destinationURL,
            options: .forReplacing,
            error: &coordinationError
        ) { coordinatedSource, coordinatedDestination in
            // The names differ, so matching case-insensitively means only the case changed.
            let changesCaseOnly = coordinatedSource.lastPathComponent
                .caseInsensitiveCompare(coordinatedDestination.lastPathComponent) == .orderedSame
            do {
                do {
                    try FileManager.default.moveItem(at: coordinatedSource, to: coordinatedDestination)
                } catch CocoaError.fileWriteFileExists where changesCaseOnly {
                    // A case-insensitive volume sees the destination as the file itself.
                    let temporaryURL = coordinatedDestination
                        .deletingLastPathComponent()
                        .appending(
                            path: "\(UUID().uuidString).\(fileExtension)",
                            directoryHint: .notDirectory
                        )
                    try FileManager.default.moveItem(at: coordinatedSource, to: temporaryURL)
                    do {
                        try FileManager.default.moveItem(at: temporaryURL, to: coordinatedDestination)
                    } catch {
                        try? FileManager.default.moveItem(at: temporaryURL, to: coordinatedSource)
                        throw error
                    }
                }
                coordinator.item(at: coordinatedSource, didMoveTo: coordinatedDestination)
                result = .success(())
            } catch CocoaError.fileWriteFileExists {
                result = .failure(.fileAlreadyExists)
            } catch {
                result = .failure(.couldNotRenameFile)
            }
        }

        return coordinationError == nil ? result : .failure(.couldNotRenameFile)
    }

    nonisolated private static func removeFile(
        at fileURL: URL,
        presenter: NSFilePresenter?
    ) -> Result<Void, StoreError> {
        var coordinationError: NSError?
        var result: Result<Void, StoreError> = .failure(.couldNotDeleteFile)

        NSFileCoordinator(filePresenter: presenter).coordinate(
            writingItemAt: fileURL,
            options: .forDeleting,
            error: &coordinationError
        ) { coordinatedURL in
            do {
                do {
                    // Recoverable: iCloud Drive keeps it in Recently Deleted.
                    try FileManager.default.trashItem(at: coordinatedURL, resultingItemURL: nil)
                } catch CocoaError.featureUnsupported {
                    // A location with no trash can only delete outright.
                    try FileManager.default.removeItem(at: coordinatedURL)
                }
                result = .success(())
            } catch {
                result = .failure(.couldNotDeleteFile)
            }
        }

        return coordinationError == nil ? result : .failure(.couldNotDeleteFile)
    }

}
