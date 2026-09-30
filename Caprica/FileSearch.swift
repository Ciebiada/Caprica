//
//  FileSearch.swift
//  Caprica
//

import Foundation

nonisolated enum FileSearch {
    static func isActive(_ query: String) -> Bool {
        term(query) != nil
    }

    /// Case- and diacritic-insensitive; used for both file names and contents.
    /// The range is UTF-16, matching the text view's coordinate space.
    static func firstMatch(of query: String, in text: String) -> NSRange? {
        guard let term = term(query) else { return nil }
        let range = (text as NSString).range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
        return range.location == NSNotFound ? nil : range
    }

    private static func term(_ query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
