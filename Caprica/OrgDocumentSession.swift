import UIKit

/// Owns the lifetime of one UIDocument while the editor owns its presentation.
@MainActor
final class OrgDocumentSession: OrgDocumentDelegate {
    let url: URL
    private(set) var document: OrgDocument?
    private var isOpen = false
    private var stateObserver: NSObjectProtocol?
    private var reportedSavingError = false

    var didOpen: ((Bool, OrgDocument) -> Void)?
    var didReload: ((String) -> Void)?
    /// Called once each time saving starts failing. UIKit keeps retrying on its own.
    var didFailSaving: (() -> Void)?

    init(url: URL) { self.url = url }

    func open(undoManager: UndoManager?) {
        close()

        let document = OrgDocument(fileURL: url)
        document.delegate = self
        document.undoManager = undoManager
        self.document = document
        stateObserver = NotificationCenter.default.addObserver(
            forName: UIDocument.stateChangedNotification, object: document, queue: .main
        ) { [weak self, weak document] _ in
            MainActor.assumeIsolated {
                guard let self, let document, self.document === document else { return }
                self.documentStateDidChange(document)
            }
        }
        document.open { [weak self, document] success in
            MainActor.assumeIsolated {
                guard let self, self.document === document else {
                    if success { document.close(completionHandler: nil) }
                    return
                }
                self.isOpen = success
                self.didOpen?(success, document)
            }
        }
    }

    func close() {
        if let stateObserver { NotificationCenter.default.removeObserver(stateObserver) }
        stateObserver = nil
        reportedSavingError = false
        // An in-flight open closes itself when its completion sees a stale document.
        if isOpen {
            // Closing saves pending edits, possibly after the editor is gone.
            document?.detachEditor()
            document?.close(completionHandler: nil)
        }
        isOpen = false
        document = nil
    }

    func orgDocument(_ document: OrgDocument, didReload text: String) {
        guard self.document === document else { return }
        didReload?(text)
    }

    private func documentStateDidChange(_ document: OrgDocument) {
        let state = document.documentState
        if state.contains(.inConflict) { resolveConflicts(for: document) }

        let isFailing = state.contains(.savingError)
        if isFailing, !reportedSavingError { didFailSaving?() }
        reportedSavingError = isFailing
    }

    /// Last writer wins: whichever version iCloud made current stays, and the
    /// competing ones are discarded instead of piling up unresolved.
    private func resolveConflicts(for document: OrgDocument) {
        let url = document.fileURL
        for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
            version.isResolved = true
        }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
    }
}
