import UIKit

/// Owns the lifetime of one UIDocument while the editor owns its presentation.
@MainActor
final class OrgDocumentSession: OrgDocumentDelegate {
    let url: URL
    private(set) var document: OrgDocument?
    private var isOpen = false
    private var generation = 0

    var didOpen: ((Bool, OrgDocument) -> Void)?
    var didReload: ((String) -> Void)?

    init(url: URL) { self.url = url }

    func open(undoManager: UndoManager?) {
        generation += 1
        let currentGeneration = generation
        let wasOpen = isOpen
        isOpen = false
        // An opening UIDocument cannot be cancelled reliably. Its completion will
        // close it when the generation no longer matches.
        if wasOpen, let document { document.close(completionHandler: nil) }

        let document = OrgDocument(fileURL: url)
        document.delegate = self
        document.undoManager = undoManager
        self.document = document
        document.open { [weak self, document] success in
            MainActor.assumeIsolated {
                guard let self,
                      self.generation == currentGeneration,
                      self.document === document else {
                    if success { document.close(completionHandler: nil) }
                    return
                }
                self.isOpen = success
                self.didOpen?(success, document)
            }
        }
    }

    func close() {
        generation += 1
        if isOpen { document?.close(completionHandler: nil) }
        isOpen = false
        document = nil
    }

    func orgDocument(_ document: OrgDocument, didReload text: String) {
        guard self.document === document else { return }
        didReload?(text)
    }
}
