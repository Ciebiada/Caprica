//
//  OrgEditing.swift
//  Caprica
//

import Foundation

enum OrgEditing {
    struct Edit: Equatable {
        let range: NSRange
        let replacement: String
        let selectedRange: NSRange

        /// The range the replacement occupies once this edit has been applied.
        var insertedRange: NSRange {
            NSRange(location: range.location, length: replacement.utf16.count)
        }
    }

    private static let bulletShortcutMarkers: Set<String> = ["-", "+"]
    private static let checkboxShortcutMarkers: Set<String> = ["x", "X"]
    private static let headingShortcutMarker = "*"
    private static let listShortcutMarkers = bulletShortcutMarkers
        .union(checkboxShortcutMarkers)
    private static let bulletCharacters: Set<Character> = ["-", "+"]
    private static let checkboxStates: Set<Character> = [" ", "x", "X", "-"]

    /// The characters that build a prefix when typed before a space. Withholding one
    /// here is all it takes to retire it: every path that treats a character as a
    /// marker passes through this set first.
    private static func shortcutMarkers(with features: OrgFeatures) -> Set<String> {
        var markers: Set<String> = []
        if features.prefixShortcuts {
            markers.formUnion(bulletShortcutMarkers)
            markers.insert(headingShortcutMarker)
        }
        if features.checkboxShortcut {
            markers.formUnion(checkboxShortcutMarkers)
        }
        return markers
    }

    /// Whether a replacement can produce a mechanical edit at all, so callers can skip
    /// the work of looking for one on every other keystroke.
    ///
    /// Every deletion reaches the caller as an empty replacement, so it takes the
    /// selection standing before the change to tell them apart: a backspace leaves the
    /// caret collapsed right after the one character it removes, where forward delete
    /// leaves it before that character, deleting a selection leaves a selection, and
    /// deleting a word back spans more than a character. Only a backspace is a
    /// candidate; whether it lands anywhere interesting is `edit`'s to say.
    static func handlesReplacement(
        _ text: String,
        replacementRange: NSRange,
        selectedRange: NSRange,
        features: OrgFeatures = .default
    ) -> Bool {
        let markers = shortcutMarkers(with: features)
        guard !text.isEmpty else {
            return features.prefixShortcuts
                && replacementRange.length == 1
                && selectedRange == NSRange(location: NSMaxRange(replacementRange), length: 0)
        }
        if text == "\n" { return features.prefixShortcuts }
        if text == " " { return !markers.isEmpty }
        return markers.contains(text)
    }

    /// Whether the caret sits right after a complete line prefix, at the point where
    /// the line's own text begins.
    static func caretFollowsPrefix(in text: NSString, selectedRange: NSRange) -> Bool {
        selectedRange.length == 0
            && prefixEndingAtCaret(in: text, caret: selectedRange.location) != nil
    }

    /// A letter typed where a line's own text begins after a list or heading prefix,
    /// capitalized the way the keyboard capitalizes the start of a line. The keyboard
    /// reads a prefix like `* ` or `- [ ] ` as mid-sentence, so it won't.
    ///
    /// Switching the keyboard's capitalization trait for that keystroke would light
    /// the shift key instead, but third-party keyboards don't reliably follow a trait
    /// that changes around the editor's own edits, and keep capitalizing every word.
    static func capitalizedReplacement(
        for text: String,
        in string: NSString,
        selectedRange: NSRange,
        features: OrgFeatures = .default,
        blockStateCache: OrgBlockParser.Cache = OrgBlockParser.Cache()
    ) -> String? {
        guard features.autocapitalization,
              text.count == 1, text.first?.isLetter == true,
              case let capitalized = text.uppercased(),
              capitalized != text, capitalized.count == 1,
              caretFollowsPrefix(in: string, selectedRange: selectedRange),
              allowsShortcuts(at: selectedRange.location, in: string, blockStateCache: blockStateCache)
        else { return nil }
        return capitalized
    }

    /// A list item's leading marker: a bullet, or a checkbox and its bullet. Once
    /// drawn as a symbol it stands apart from the text: the caret does not enter it,
    /// and a tap on a checkbox toggles it instead of placing the caret.
    struct ListMarker: Equatable {
        /// From the marker's first character to where the line's own text begins.
        /// Indentation stays outside it.
        let range: NSRange
        /// A checkbox's three-character `[ ]` cell, excluding its bullet and
        /// whitespace. `nil` for a plain bullet.
        let box: NSRange?

        /// Whether the editor draws this marker in place of its characters.
        func isRendered(with features: OrgFeatures) -> Bool {
            box == nil || features.nativeCheckboxes
        }
    }

    static func listMarker(inLine line: String) -> ListMarker? {
        let contentEnd = line.firstIndex(where: \.isNewline) ?? line.endIndex
        guard let prefix = prefix(in: String(line[..<contentEnd])) else { return nil }
        let start = prefix.indentation.utf16.count
        let range = NSRange(location: start, length: prefix.marker.utf16.count)
        switch prefix.kind {
        case .heading:
            return nil
        case .bullet:
            return ListMarker(range: range, box: nil)
        case .checkbox:
            let bracket = prefix.marker.prefix { $0 != "[" }.utf16.count
            return ListMarker(range: range, box: NSRange(location: start + bracket, length: 3))
        }
    }

    /// Produces the single-character edit for tapping an empty or non-empty checkbox.
    static func checkboxToggleEdit(
        in string: NSString,
        markerRange: NSRange,
        selectedRange: NSRange
    ) -> Edit {
        let stateRange = NSRange(location: markerRange.location + 1, length: 1)
        let replacement = string.substring(with: stateRange) == " " ? "X" : " "
        return Edit(range: stateRange, replacement: replacement, selectedRange: selectedRange)
    }

    static func taskHeading(
        in string: NSString, selectedRange: NSRange, blockStateCache: OrgBlockParser.Cache
    ) -> (range: NSRange, prefix: String)? {
        guard selectedRange.location >= 0,
              NSMaxRange(selectedRange) <= string.length,
              let line = LineContext(in: string, selectedRange: selectedRange),
              NSMaxRange(selectedRange) <= line.contentEnd,
              let prefix = headingPrefix(in: line.text),
              case .ordinary = OrgBlockParser.paragraph(
                for: line.range, in: string, cache: blockStateCache
              ) else { return nil }
        return (line.range, prefix)
    }

    /// Cycles a headline through its file's states, then back to no state.
    static func todoCycleEdit(
        in string: NSString,
        selectedRange: NSRange,
        blockStateCache: OrgBlockParser.Cache,
        features: OrgFeatures = .default,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Edit? {
        guard let line = taskHeading(
            in: string, selectedRange: selectedRange, blockStateCache: blockStateCache
        ) else { return nil }
        let todoKeywords = blockStateCache.todoKeywords(in: string)
        let keywords = todoKeywords.ordered
        guard let first = keywords.first else { return nil }
        let start = line.range.location + line.prefix.utf16.count
        let content = String(string.substring(with: line.range).dropFirst(line.prefix.count))
        let token = String(content.prefix { !isHorizontalWhitespace($0) })
        let range: NSRange
        let replacement: String
        if let index = keywords.firstIndex(of: token) {
            if index + 1 < keywords.count {
                range = NSRange(location: start, length: token.utf16.count)
                replacement = keywords[index + 1] + (content == token ? " " : "")
            } else {
                let trailingSpace = content.dropFirst(token.count).prefix { isHorizontalWhitespace($0) }
                range = NSRange(location: start, length: token.utf16.count + trailingSpace.utf16.count)
                replacement = ""
            }
        } else {
            range = NSRange(location: start, length: 0)
            replacement = first + " "
        }
        func shifted(_ offset: Int) -> Int {
            if offset < range.location { return offset }
            if offset >= NSMaxRange(range) {
                return offset + replacement.utf16.count - range.length
            }
            return range.location + min(offset - range.location, replacement.utf16.count)
        }
        let selectionStart = shifted(selectedRange.location)
        let stateEdit = Edit(
            range: range, replacement: replacement,
            selectedRange: NSRange(location: selectionStart, length: shifted(NSMaxRange(selectedRange)) - selectionStart)
        )
        let nextState = replacement.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
        guard let closedEdit = closedTimestampEdit(
            in: string, headline: line.range,
            wasDone: todoKeywords.completed.contains(token),
            isDone: todoKeywords.completed.contains(nextState),
            logDone: features.logDone, now: now, timeZone: timeZone
        ) else { return stateEdit }
        // A single transaction keeps the state, planning line and caret together on undo.
        let combinedRange = NSUnionRange(range, closedEdit.range)
        let combined = NSMutableString(string: string.substring(with: combinedRange))
        combined.replaceCharacters(
            in: NSRange(location: closedEdit.range.location - combinedRange.location, length: closedEdit.range.length),
            with: closedEdit.replacement
        )
        combined.replaceCharacters(
            in: NSRange(location: range.location - combinedRange.location, length: range.length),
            with: replacement
        )
        return Edit(range: combinedRange, replacement: combined as String, selectedRange: stateEdit.selectedRange)
    }

    private static func closedTimestampEdit(
        in string: NSString, headline: NSRange,
        wasDone: Bool, isDone: Bool, logDone: Bool,
        now: Date, timeZone: TimeZone
    ) -> (range: NSRange, replacement: String)? {
        guard !isDone || (!wasDone && logDone) else { return nil }
        let fullHeadline = string.lineRange(for: headline)
        let nextStart = NSMaxRange(fullHeadline)
        let hasNewline = nextStart > NSMaxRange(headline)
        let newline = hasNewline
            ? string.substring(with: NSRange(location: NSMaxRange(headline), length: nextStart - NSMaxRange(headline)))
            : (string.contains("\r\n") ? "\r\n" : "\n")
        let nextLine = lineRange(in: string, containing: nextStart)
        let nextText = string.substring(with: nextLine)
        let planning = planningLineExpression.firstMatch(
            in: nextText, range: NSRange(location: 0, length: (nextText as NSString).length)
        ) != nil
        let closed = planning ? closedFieldExpression.firstMatch(
            in: nextText, range: NSRange(location: 0, length: (nextText as NSString).length)
        ) : nil
        let timestamp: String
        if isDone {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd EEE HH:mm"
            timestamp = "CLOSED: [" + formatter.string(from: now) + "]"
        } else {
            timestamp = ""
        }
        if let closed {
            let remainder = (nextText as NSString).replacingCharacters(in: closed.range, with: "")
            if !isDone && remainder.trimmingCharacters(in: .whitespaces).isEmpty {
                var removal = string.lineRange(for: nextLine)
                // At EOF remove the preceding newline too, as Org does.
                if NSMaxRange(removal) == string.length && NSMaxRange(nextLine) == string.length {
                    removal = NSRange(location: NSMaxRange(headline), length: string.length - NSMaxRange(headline))
                }
                return (removal, "")
            }
            if isDone {
                let indentation = String(nextText.prefix { $0 == " " || $0 == "\t" })
                let fields = remainder.trimmingCharacters(in: .whitespaces)
                return (nextLine, indentation + timestamp + (fields.isEmpty ? "" : " " + fields))
            }
            var removal = closed.range
            let ns = nextText as NSString
            while NSMaxRange(removal) < ns.length,
                  [32, 9].contains(ns.character(at: NSMaxRange(removal))) {
                removal.length += 1
            }
            if NSMaxRange(removal) == ns.length {
                while removal.location > 0, [32, 9].contains(ns.character(at: removal.location - 1)) {
                    removal.location -= 1
                    removal.length += 1
                }
            }
            return (NSRange(location: nextStart + removal.location, length: removal.length), timestamp)
        }
        guard isDone else { return nil }
        if planning {
            let indentation = nextText.prefix { $0 == " " || $0 == "\t" }.utf16.count
            return (NSRange(location: nextStart + indentation, length: 0), timestamp + " ")
        }
        return (NSRange(location: nextStart, length: 0),
                hasNewline ? timestamp + newline : newline + timestamp)
    }

    private static let planningLineExpression = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:CLOSED:|SCHEDULED:|DEADLINE:)[ \t]*[\[<]"#
    )
    private static let closedFieldExpression = try! NSRegularExpression(
        pattern: #"\bCLOSED:[ \t]*\[[^\]\r\n]+\]"#
    )

    /// The line and prefix at `caret`, when the caret sits at the point where the
    /// line's own text begins.
    private static func prefixEndingAtCaret(
        in string: NSString,
        caret: Int
    ) -> (line: LineContext, prefix: Prefix)? {
        guard let line = LineContext(
                  in: string,
                  selectedRange: NSRange(location: caret, length: 0)
              ),
              let prefix = prefix(in: line.text),
              caret == line.contentStart(after: prefix) else {
            return nil
        }
        return (line, prefix)
    }

    /// Shortcuts serve prose. Source code and block delimiters keep exactly what is
    /// typed, so a `- ` inside a code block is not a list to continue.
    private static func allowsShortcuts(
        at location: Int, in string: NSString, blockStateCache: OrgBlockParser.Cache
    ) -> Bool {
        guard location >= 0, location <= string.length else { return false }
        switch OrgBlockParser.paragraph(
            for: lineRange(in: string, containing: location), in: string, cache: blockStateCache
        ) {
        case .ordinary, .quoteBody: return true
        case .sourceBody, .delimiter: return false
        }
    }

    static func edit(
        in string: NSString,
        selectedRange: NSRange,
        replacementText: String,
        features: OrgFeatures = .default,
        blockStateCache: OrgBlockParser.Cache = OrgBlockParser.Cache()
    ) -> Edit? {
        guard allowsShortcuts(
            at: selectedRange.location, in: string, blockStateCache: blockStateCache
        ) else { return nil }
        return switch replacementText {
        case "\n": newlineEdit(in: string, selectedRange: selectedRange, features: features)
        case "": backspaceEdit(in: string, selectedRange: selectedRange, features: features)
        case " ": spaceEdit(in: string, selectedRange: selectedRange, features: features)
        default: nil
        }
    }

    static func pendingShortcutEdit(
        in string: NSString,
        selectedRange: NSRange,
        replacementText: String,
        features: OrgFeatures = .default,
        blockStateCache: OrgBlockParser.Cache = OrgBlockParser.Cache()
    ) -> Edit? {
        guard selectedRange.length == 0,
              shortcutMarkers(with: features).contains(replacementText),
              allowsShortcuts(at: selectedRange.location, in: string, blockStateCache: blockStateCache),
              let line = LineContext(in: string, selectedRange: selectedRange) else {
            return nil
        }

        let startsCheckboxShortcut = line.contentBeforeCursor.isEmpty
            && isCheckboxTrigger(replacementText)
        let existingPrefix = prefix(in: line.textBeforeCursor)
        let followsEmptyMarker = existingPrefix.map {
            line.textBeforeCursor == $0.matchedText
                && $0.shortcutReplacement(for: replacementText) != nil
        } ?? false

        guard startsCheckboxShortcut || followsEmptyMarker else { return nil }

        return Edit(
            range: selectedRange,
            replacement: replacementText,
            selectedRange: NSRange(location: selectedRange.location + 1, length: 0)
        )
    }

    private static func newlineEdit(
        in string: NSString,
        selectedRange: NSRange,
        features: OrgFeatures
    ) -> Edit? {
        guard features.prefixShortcuts,
              selectedRange.length == 0,
              let line = LineContext(in: string, selectedRange: selectedRange),
              let prefix = prefix(in: line.text) else {
            return nil
        }
        guard selectedRange.location >= line.contentStart(after: prefix) else { return nil }

        if line.text == prefix.matchedText, selectedRange.location == line.contentEnd {
            if let movedPrefix = prefix.outdented(
                in: string,
                before: line.range.location
            ) {
                return Edit(
                    range: line.range,
                    replacement: movedPrefix,
                    selectedRange: NSRange(
                        location: line.range.location + movedPrefix.utf16.count,
                        length: 0
                    )
                )
            }

            let indentationLength = prefix.indentation.utf16.count
            return Edit(
                range: NSRange(
                    location: line.range.location + indentationLength,
                    length: line.range.length - indentationLength
                ),
                replacement: "",
                selectedRange: NSRange(
                    location: line.range.location + indentationLength,
                    length: 0
                )
            )
        }

        return Edit(
            range: selectedRange,
            replacement: "\n" + prefix.continuationText,
            selectedRange: NSRange(
                location: selectedRange.location + prefix.continuationText.utf16.count + 1,
                length: 0
            )
        )
    }

    /// Backspace at the point where a line's own text begins takes the whole prefix
    /// with it, instead of nibbling the marker into something malformed: the text
    /// joins the end of the item above, or — with nothing above to join — stays on
    /// its line and loses just its marker.
    private static func backspaceEdit(
        in string: NSString,
        selectedRange: NSRange,
        features: OrgFeatures
    ) -> Edit? {
        let caret = NSMaxRange(selectedRange)
        guard features.prefixShortcuts,
              selectedRange.length == 1,
              let (line, prefix) = prefixEndingAtCaret(in: string, caret: caret) else {
            return nil
        }

        // One deletion with two possible left edges: the marker on its own, or the
        // line break as well when there is an item above for the text to land on.
        let start = previousItemEnd(in: string, before: line.range.location, matching: prefix)
            ?? line.range.location + prefix.indentation.utf16.count
        return Edit(
            range: NSRange(location: start, length: caret - start),
            replacement: "",
            selectedRange: NSRange(location: start, length: 0)
        )
    }

    /// Where the line above `lineStart` ends, when that line carries a prefix from the
    /// same family as `prefix`. A plain paragraph, a blank line, the top of the
    /// document, or an item built from a different marker is nothing to join, so the
    /// caller keeps the text on its own line.
    private static func previousItemEnd(
        in string: NSString,
        before lineStart: Int,
        matching prefix: Prefix
    ) -> Int? {
        guard lineStart > 0 else { return nil }

        let previousLine = lineRange(in: string, containing: lineStart - 1)
        guard let previous = OrgEditing.prefix(in: string.substring(with: previousLine)),
              previous.markerCharacter == prefix.markerCharacter else {
            return nil
        }
        return NSMaxRange(previousLine)
    }

    private static func spaceEdit(
        in string: NSString,
        selectedRange: NSRange,
        features: OrgFeatures
    ) -> Edit? {
        guard selectedRange.length == 0,
              let line = LineContext(in: string, selectedRange: selectedRange) else {
            return nil
        }

        if features.checkboxShortcut, isCheckboxTrigger(line.contentBeforeCursor) {
            let checkbox = checkboxMarker(bullet: "-")
            return Edit(
                range: NSRange(location: selectedRange.location - 1, length: 1),
                replacement: checkbox,
                selectedRange: NSRange(
                    location: selectedRange.location - 1 + checkbox.utf16.count,
                    length: 0
                )
            )
        }

        let typedMarker = String(line.textBeforeCursor.suffix(1))
        guard shortcutMarkers(with: features).contains(typedMarker) else { return nil }

        let textBeforeTypedMarker = String(line.textBeforeCursor.dropLast())
        guard let prefix = prefix(in: textBeforeTypedMarker),
              textBeforeTypedMarker == prefix.matchedText,
              let replacement = prefix.shortcutReplacement(for: typedMarker) else {
            return nil
        }

        return Edit(
            range: NSRange(
                location: line.range.location,
                length: line.textBeforeCursor.utf16.count
            ),
            replacement: replacement,
            selectedRange: NSRange(
                location: line.range.location + replacement.utf16.count,
                length: 0
            )
        )
    }

    private struct LineContext {
        let range: NSRange
        let text: String
        let textBeforeCursor: String

        var contentEnd: Int { NSMaxRange(range) }

        /// Where the line's own text begins, once `prefix` is out of the way.
        func contentStart(after prefix: Prefix) -> Int {
            range.location + prefix.matchedText.utf16.count
        }

        /// The text before the cursor with any leading indentation removed.
        var contentBeforeCursor: String {
            String(textBeforeCursor.drop { OrgEditing.isHorizontalWhitespace($0) })
        }

        init?(in string: NSString, selectedRange: NSRange) {
            guard selectedRange.location <= string.length else { return nil }

            let lineRange = OrgEditing.lineRange(in: string, containing: selectedRange.location)
            guard selectedRange.location >= lineRange.location,
                  selectedRange.location <= NSMaxRange(lineRange) else {
                return nil
            }

            range = lineRange
            text = string.substring(with: lineRange)
            textBeforeCursor = string.substring(with: NSRange(
                location: lineRange.location,
                length: selectedRange.location - lineRange.location
            ))
        }
    }

    private struct Prefix {
        enum Kind {
            case heading
            case bullet(String)
            case checkbox(String)
        }

        let indentation: String
        let marker: String
        let kind: Kind

        var matchedText: String { indentation + marker }
        /// The character the marker is built from: the bullet of a list item, the star
        /// of a heading. Prefixes sharing it belong to the same family, whether or not
        /// they carry a checkbox or sit at the same nesting level.
        var markerCharacter: String {
            switch kind {
            case .heading: OrgEditing.headingShortcutMarker
            case let .bullet(bullet), let .checkbox(bullet): bullet
            }
        }
        var isList: Bool {
            switch kind {
            case .heading: false
            case .bullet, .checkbox: true
            }
        }
        var continuationText: String {
            switch kind {
            case let .checkbox(bullet): indentation + OrgEditing.checkboxMarker(bullet: bullet)
            case .heading, .bullet: matchedText
            }
        }

        /// The prefix that typing `shortcut` right after this one — on a line holding
        /// nothing else — produces: repeating a marker goes one level deeper, any other
        /// marker swaps this one out. `nil` when the shortcut means nothing here.
        func shortcutReplacement(for shortcut: String) -> String? {
            if repeats(shortcut: shortcut) { return deepened }
            guard let marker = OrgEditing.marker(opening: shortcut, at: indentation) else {
                return nil
            }
            return indentation + marker
        }

        private func repeats(shortcut: String) -> Bool {
            switch kind {
            case .heading: shortcut == OrgEditing.headingShortcutMarker
            case let .bullet(bullet): shortcut == bullet
            case .checkbox: OrgEditing.isCheckboxTrigger(shortcut)
            }
        }

        /// This prefix one level down: a heading gains a star, a list item gains an
        /// indentation step.
        private var deepened: String {
            switch kind {
            case .heading: indentation + OrgEditing.headingShortcutMarker + marker
            case .bullet, .checkbox: indentation + "  " + marker
            }
        }

        /// This prefix one level up. Lists return to an indentation found in the
        /// surrounding list; headings always lose exactly one star.
        func outdented(in string: NSString, before location: Int) -> String? {
            switch kind {
            case .heading:
                guard marker.hasPrefix("**") else { return nil }
                return String(marker.dropFirst())
            case .bullet, .checkbox:
                return OrgEditing.previousNestingIndentation(
                    in: string,
                    before: location,
                    currentIndentation: indentation
                ).map { $0 + marker }
            }
        }
    }

    private static func prefix(in line: String) -> Prefix? {
        let indentation = leadingIndentation(in: line)
        let content = String(line.dropFirst(indentation.count))

        if indentation.isEmpty, let marker = headingPrefix(in: content) {
            return Prefix(indentation: indentation, marker: marker, kind: .heading)
        }

        if let marker = bulletPrefix(in: content) {
            let bullet = String(marker.prefix(1))
            if let checkbox = checkboxPrefix(in: content, bulletMarker: marker) {
                return Prefix(indentation: indentation, marker: checkbox, kind: .checkbox(bullet))
            }
            return Prefix(
                indentation: indentation,
                marker: marker,
                kind: .bullet(bullet)
            )
        }
        return nil
    }

    private static func checkboxPrefix(in content: String, bulletMarker: String) -> String? {
        let checkboxStart = content.index(content.startIndex, offsetBy: bulletMarker.count)
        guard checkboxStart < content.endIndex, content[checkboxStart] == "[" else { return nil }
        let stateIndex = content.index(after: checkboxStart)
        guard stateIndex < content.endIndex,
              checkboxStates.contains(content[stateIndex]) else {
            return nil
        }
        let closingBracket = content.index(after: stateIndex)
        guard closingBracket < content.endIndex, content[closingBracket] == "]" else {
            return nil
        }

        let markerEnd = content.index(after: closingBracket)
        let end: String.Index
        if markerEnd == content.endIndex {
            end = markerEnd
        } else {
            guard let whitespaceEnd = consumeHorizontalWhitespace(in: content, from: markerEnd) else {
                return nil
            }
            end = whitespaceEnd
        }

        return String(content[..<end])
    }

    private static func headingPrefix(in content: String) -> String? {
        guard let heading = OrgHeading(content) else { return nil }
        return (content as NSString).substring(with: heading.prefixRange)
    }

    private static func bulletPrefix(in content: String) -> String? {
        guard let first = content.first, bulletCharacters.contains(first) else { return nil }
        let index = content.index(after: content.startIndex)
        guard let end = consumeHorizontalWhitespace(in: content, from: index) else {
            return nil
        }
        return String(content[..<end])
    }

    private static func isHorizontalWhitespace(_ character: Character) -> Bool {
        character == " " || character == "\t"
    }

    /// The marker `shortcut` opens a fresh line with, at `indentation`. Headings only
    /// exist flush with the left margin, so an indented line has no heading to become.
    private static func marker(opening shortcut: String, at indentation: String) -> String? {
        if shortcut == headingShortcutMarker {
            return indentation.isEmpty ? headingShortcutMarker + " " : nil
        }
        guard listShortcutMarkers.contains(shortcut) else { return nil }
        return isCheckboxTrigger(shortcut) ? checkboxMarker(bullet: "-") : shortcut + " "
    }

    private static func isCheckboxTrigger(_ text: String) -> Bool {
        text.lowercased() == "x"
    }

    private static func checkboxMarker(bullet: String) -> String {
        bullet + " [ ] "
    }

    private static func consumeHorizontalWhitespace(
        in string: String,
        from start: String.Index
    ) -> String.Index? {
        var index = start
        while index < string.endIndex, isHorizontalWhitespace(string[index]) {
            index = string.index(after: index)
        }
        return index == start ? nil : index
    }

    private static func leadingIndentation(in line: String) -> String {
        String(line.prefix { isHorizontalWhitespace($0) })
    }

    private static func lineRange(in string: NSString, containing location: Int) -> NSRange {
        var start = 0
        var contentsEnd = 0
        string.getLineStart(
            &start,
            end: nil,
            contentsEnd: &contentsEnd,
            for: NSRange(location: location, length: 0)
        )
        return NSRange(location: start, length: contentsEnd - start)
    }

    private static func previousNestingIndentation(
        in string: NSString,
        before lineStart: Int,
        currentIndentation: String
    ) -> String? {
        guard !currentIndentation.isEmpty, lineStart > 0 else { return nil }

        var cursor = lineStart
        while cursor > 0 {
            let lineRange = lineRange(in: string, containing: cursor - 1)
            let line = string.substring(with: lineRange)
            guard let prefix = prefix(in: line), prefix.isList else { return nil }
            if prefix.indentation.count < currentIndentation.count,
               currentIndentation.hasPrefix(prefix.indentation) {
                return prefix.indentation
            }
            cursor = lineRange.location
        }
        return nil
    }
}
