//
//  OrgFeatures.swift
//  Caprica
//

import Foundation

/// The editing behaviours a document's `init.org` will be able to turn off.
///
/// Nothing reads a config file yet, so every feature stands enabled; the flags exist
/// so that wiring one up is a matter of building a different `OrgFeatures` rather
/// than finding the behaviour it belongs to.
nonisolated struct OrgFeatures: Equatable {
    /// Return continuing or outdenting a prefix, Backspace taking a whole one, and a
    /// typed marker nesting or replacing the one already there.
    var prefixShortcuts = true

    /// `x` before a space opening a checkbox, whether on a bare line or in place of a
    /// bullet already standing there.
    var checkboxShortcut = true

    /// The keyboard's automatic capitalization, including the adjustment that makes
    /// the text after a list or heading prefix behave like the start of a sentence.
    var autocapitalization = true

    /// Remove emphasis delimiters and Org keyword sigils from presentation until the
    /// selection touches their markup. The markers remain in the plain-text document.
    var hideEmphasisMarkers = true

    /// Record an inactive CLOSED timestamp when a task enters a completed state.
    var logDone = true

    /// Long-press a line or heading to move it within the document.
    var dragToReorder = true

    /// Everything on, as it is until a config says otherwise.
    static let `default` = OrgFeatures()
}
