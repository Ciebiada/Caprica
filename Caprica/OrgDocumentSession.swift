import UIKit

/// Owns the lifetime of one UIDocument while the editor owns its presentation.
@MainActor
final class OrgDocumentSession: OrgDocumentDelegate {
    let url: URL
    private(set) var document: OrgDocument?
    private var isOpen = false

    var didOpen: ((Bool, OrgDocument) -> Void)?
    var didReload: ((String) -> Void)?

    init(url: URL) { self.url = url }

    func open(undoManager: UndoManager?) {
        close()

        let document = OrgDocument(fileURL: url)
        document.delegate = self
        document.undoManager = undoManager
        self.document = document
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
        // An in-flight open closes itself when its completion sees a stale document.
        if isOpen { document?.close(completionHandler: nil) }
        isOpen = false
        document = nil
    }

    func orgDocument(_ document: OrgDocument, didReload text: String) {
        guard self.document === document else { return }
        didReload?(text)
    }
}
