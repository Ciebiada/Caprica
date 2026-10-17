//
//  OrgFeatures.swift
//  Caprica
//

import Foundation

/// Editing and presentation settings configurable through `init.org`.
///
/// Every feature is enabled by default and can be changed by init.org.
nonisolated struct OrgFeatures: Equatable, Sendable, Codable {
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

    /// Play folding, task states and checkboxes as short transitions rather than
    /// switching at once. Reduce Motion replaces their movement with a cross-fade.
    var animations = true

    /// Render Org checkbox markers with native SF Symbols, preserving the source text.
    var nativeCheckboxes = true

    /// Draw heading stars as one of Org Modern's ◉ ○ ◈ ◇ ✳ bullets, hiding the leading
    /// stars. The stars remain in the plain-text document.
    var headingBullets = true

    enum CheckboxStyle: String, CaseIterable, Sendable, Codable {
        case squareFilled = "square-filled"
        case square
        case circleFilled = "circle-filled"
        case circle

        func symbol(for marker: String) -> String {
            let shape = self == .circle || self == .circleFilled ? "circle" : "square"
            if marker == "[ ]" { return shape }
            if marker == "[-]" { return "minus.\(shape)" }
            let filled = self == .squareFilled || self == .circleFilled
            return "checkmark.\(shape)" + (filled ? ".fill" : "")
        }
    }

    var checkboxStyle: CheckboxStyle = .squareFilled

    /// Everything on, as it is until a config says otherwise.
    static let `default` = OrgFeatures()
}
