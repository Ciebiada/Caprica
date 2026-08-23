//
//  OrgDocument.swift
//  Caprica
//

import UIKit

@MainActor
protocol OrgDocumentDelegate: AnyObject {
    func orgDocument(_ document: OrgDocument, didReload text: String)
}

nonisolated final class OrgDocument: UIDocument, @unchecked Sendable {
    private let lock = NSLock()
    private var storedText = ""
    private var hasLoadedContents = false
    private var loadRevision = 0

    @MainActor weak var delegate: OrgDocumentDelegate?

    var text: String {
        get { lock.withLock { storedText } }
        set { lock.withLock { storedText = newValue } }
    }

    override func contents(forType typeName: String) throws -> Any {
        Data(text.utf8)
    }

    override func load(fromContents contents: Any, ofType typeName: String?) throws {
        guard let data = contents as? Data,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let (isReload, revision) = lock.withLock {
            let isReload = hasLoadedContents
            storedText = text
            hasLoadedContents = true
            loadRevision += 1
            return (isReload, loadRevision)
        }

        guard isReload else { return }
        Task { @MainActor [weak self, text, revision] in
            guard let self, isCurrentLoad(revision) else { return }
            delegate?.orgDocument(self, didReload: text)
        }
    }

    private func isCurrentLoad(_ revision: Int) -> Bool {
        lock.withLock { loadRevision == revision }
    }
}
