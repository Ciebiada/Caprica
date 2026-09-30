//
//  OrgDocument.swift
//  Caprica
//

import UIKit

@MainActor
protocol OrgDocumentDelegate: AnyObject {
    func orgDocument(_ document: OrgDocument, didReload text: String)
}

/// One Org file. The editor owns the live text: a save asks `textProvider` for it
/// instead of the editor pushing a copy of the whole document on every keystroke.
final class OrgDocument: UIDocument, @unchecked Sendable {
    weak var delegate: OrgDocumentDelegate?

    /// The editor's current text, consulted whenever the document is saved.
    var textProvider: (() -> String?)?

    /// The file's contents as of the last load, and what a save writes while no
    /// editor is attached.
    private(set) var loadedText = ""
    private var hasLoaded = false

    /// Hands the editor's text back to the document, for a save that may run after
    /// the editor is gone.
    func detachEditor() {
        if let text = textProvider?() { loadedText = text }
        textProvider = nil
    }

    // UIDocument documents these as main-queue calls. Hop explicitly when they are
    // not, so a wrong assumption costs a blocked thread rather than a crash.
    nonisolated private func onMain<T>(_ work: @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(work) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
    }

    nonisolated override func contents(forType typeName: String) throws -> Any {
        onMain { Data((textProvider?() ?? loadedText).utf8) }
    }

    nonisolated override func load(fromContents contents: Any, ofType typeName: String?) throws {
        guard let data = contents as? Data,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        onMain {
            loadedText = text
            // The first load is the open; later ones are changes that arrived from elsewhere.
            if hasLoaded { delegate?.orgDocument(self, didReload: text) }
            hasLoaded = true
        }
    }
}
