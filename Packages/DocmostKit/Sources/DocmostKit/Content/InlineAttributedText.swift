import Foundation

/// Custom attributes for Docmost marks that have no Foundation equivalent.
public enum DocmostAttributes {
    public enum HighlightAttribute: CodableAttributedStringKey {
        public typealias Value = String   // colorName or hex
        public static let name = "docmost.highlight"
    }

    public enum TextColorAttribute: CodableAttributedStringKey {
        public typealias Value = String   // hex
        public static let name = "docmost.textColor"
    }

    public enum UnderlineAttribute: CodableAttributedStringKey {
        public typealias Value = Bool
        public static let name = "docmost.underline"
    }

    public enum SuperscriptAttribute: CodableAttributedStringKey {
        public typealias Value = Bool
        public static let name = "docmost.superscript"
    }

    public enum SubscriptAttribute: CodableAttributedStringKey {
        public typealias Value = Bool
        public static let name = "docmost.subscript"
    }

    public enum CommentAttribute: CodableAttributedStringKey {
        public typealias Value = String   // commentId
        public static let name = "docmost.comment"
    }

    /// The comment here is resolved (set on resolving: by the server for those who may comment but not edit, else by
    /// the client); preserved while editing.
    public enum CommentResolvedAttribute: CodableAttributedStringKey {
        public typealias Value = Bool
        public static let name = "docmost.commentResolved"
    }

    /// The service a link points to (the link mark's `integrationProvider`, Docmost 0.97); kept while editing.
    public enum LinkProviderAttribute: CodableAttributedStringKey {
        public typealias Value = String
        public static let name = "docmost.linkProvider"
    }

    /// Non-editable inline node (mention, status, math …), stored as JSON text plus a key unique to the atom (see
    /// `InlineAttributedText.atomKeySeparator`).
    public enum InlineNodeAttribute: CodableAttributedStringKey {
        public typealias Value = String
        public static let name = "docmost.inlineNode"
    }

    /// The marks of the node a run came from, as JSON, as the server stored them: each goes back as it was while the run
    /// shows it the same (see `InlineAttributedText.marks(for:)`).
    public enum StoredMarksAttribute: CodableAttributedStringKey {
        public typealias Value = String
        public static let name = "docmost.storedMarks"
    }

    /// The attributes of the hard break a line break came from, as JSON, as the server stored them (its text direction,
    /// which the editor doesn't show): they go back with it.
    public enum StoredBreakAttribute: CodableAttributedStringKey {
        public typealias Value = String
        public static let name = "docmost.storedBreak"
    }
}

public struct DocmostAttributeScope: AttributeScope {
    public let highlight: DocmostAttributes.HighlightAttribute
    public let textColor: DocmostAttributes.TextColorAttribute
    public let underline: DocmostAttributes.UnderlineAttribute
    public let superscript: DocmostAttributes.SuperscriptAttribute
    public let `subscript`: DocmostAttributes.SubscriptAttribute
    public let comment: DocmostAttributes.CommentAttribute
    public let commentResolved: DocmostAttributes.CommentResolvedAttribute
    public let linkProvider: DocmostAttributes.LinkProviderAttribute
    public let inlineNode: DocmostAttributes.InlineNodeAttribute
    public let storedMarks: DocmostAttributes.StoredMarksAttribute
    public let storedBreak: DocmostAttributes.StoredBreakAttribute
    public let foundation: AttributeScopes.FoundationAttributes
}

extension AttributeScopes {
    public var docmost: DocmostAttributeScope.Type { DocmostAttributeScope.self }
}

extension AttributeDynamicLookup {
    public subscript<T: AttributedStringKey>(dynamicMember keyPath: KeyPath<DocmostAttributeScope, T>) -> T {
        self[T.self]
    }
}

/// Converts ProseMirror inline content to `AttributedString` (for `TextEditor`) and back; marks map to Foundation
/// presentation intents and custom attributes.
public enum InlineAttributedText {
    /// `hardBreak` in the editor text: a line separator, so a typed `\n` stays recognizable as Return.
    public static let lineBreak: Character = "\u{2028}"
    /// Separates an atom's JSON from its unique key: two equal atoms side by side would merge into one run otherwise
    /// (and turn into text). JSON escapes control characters, so it never contains this one.
    static let atomKeySeparator: Character = "\u{1F}"

    public static func attributedString(from inlines: [PMNode]) -> AttributedString {
        var result = AttributedString()
        for node in inlines {
            switch node.type {
            case "text":
                // A line break inside the text (pasted, imported) becomes a hardBreak, which it shows as; read as it is,
                // it would count as Return and split the block.
                var run = AttributedString(String((node.text ?? "").map { $0.isNewline ? lineBreak : $0 }))
                apply(marks: node.marks ?? [], to: &run)
                keep(node.marks, in: &run)
                result.append(run)
            case "hardBreak":
                // Formatting a range on the web formats the breaks in it, and setting its direction sets theirs.
                var run = AttributedString(String(lineBreak))
                apply(marks: node.marks ?? [], to: &run)
                keep(node.marks, in: &run)
                if let attrs = node.attrs, let data = try? JSONEncoder().encode(attrs) {
                    run.docmost.storedBreak = String(decoding: data, as: UTF8.self)
                }
                result.append(run)
            default:
                // Inline atom: display text with the atom's marks, plus the node as an attribute so it survives the
                // round trip.
                var run = AttributedString(displayText(for: node))
                apply(marks: node.marks ?? [], to: &run)
                keep(node.marks, in: &run)
                if let data = try? JSONEncoder().encode(node), let json = String(data: data, encoding: .utf8) {
                    run.docmost.inlineNode = json + String(atomKeySeparator) + UUID().uuidString
                }
                result.append(run)
            }
        }
        return result
    }

    public static func inlines(from text: AttributedString) -> [PMNode] {
        var nodes: [PMNode] = []
        // An atom spans all adjacent runs with its JSON, since formatting part of it splits its run.
        for (value, range) in text.runs[\.inlineNode] {
            if let json = value?.split(separator: atomKeySeparator).first,
               let node = try? JSONDecoder().decode(PMNode.self, from: Data(json.utf8)),
               // If the display text was edited, only plain text remains.
               String(text[range].characters) == displayText(for: node)
            {
                // Formatting, links and comments on any part apply to the whole atom, as the web stores them (there a
                // selection covers an atom whole or not at all). Per type the first wins: each mark type excludes itself.
                var atomMarks: [PMMark] = []
                for run in text[range].runs {
                    for mark in marks(for: run) where !atomMarks.contains(where: { $0.type == mark.type }) {
                        atomMarks.append(mark)
                    }
                }
                nodes.append(PMNode(type: node.type, attrs: node.attrs, content: node.content,
                                    marks: atomMarks.isEmpty ? nil : atomMarks, text: node.text))
                continue
            }
            for run in text[range].runs {
                let marks = marks(for: run)
                // Hard breaks are separate nodes, with the run's marks as text has them; one inserted in the app has no
                // attributes, and the engine gives it the default direction.
                let breakAttrs = run.docmost.storedBreak.flatMap {
                    try? JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8))
                }
                let parts = String(text[run.range].characters).split(separator: lineBreak, omittingEmptySubsequences: false)
                for (index, part) in parts.enumerated() {
                    if index > 0 { nodes.append(PMNode(type: "hardBreak", attrs: breakAttrs, marks: marks.isEmpty ? nil : marks)) }
                    if !part.isEmpty {
                        nodes.append(PMNode(type: "text", marks: marks.isEmpty ? nil : marks, text: String(part)))
                    }
                }
            }
        }
        return mergeAdjacentText(nodes)
    }

    // MARK: - Marks ↔ attributes

    private static func apply(marks: [PMMark], to run: inout AttributedString) {
        var intents: InlinePresentationIntent = []
        for mark in marks.compactMap(InlineMark.init) {
            switch mark {
            case .bold: intents.insert(.stronglyEmphasized)
            case .italic: intents.insert(.emphasized)
            case .strike: intents.insert(.strikethrough)
            case .code: intents.insert(.code)
            case .underline: run.docmost.underline = true
            case .superscript: run.docmost.superscript = true
            case .subscript: run.docmost.subscript = true
            case .link(let href, let provider):
                if let url = URL(string: href) {
                    run.link = url
                    if let provider { run.docmost.linkProvider = provider }
                }
            case .highlight(let color, let colorName):
                run.docmost.highlight = colorName ?? color ?? "yellow"
            case .textColor(let color):
                run.docmost.textColor = color
            case .comment(let id, let resolved):
                if let id {
                    run.docmost.comment = id
                    if resolved { run.docmost.commentResolved = true }
                }
            }
        }
        if !intents.isEmpty { run.inlinePresentationIntent = intents }
    }

    /// Remembers the node's marks as stored, for `marks(for:)`.
    private static func keep(_ marks: [PMMark]?, in run: inout AttributedString) {
        guard let marks, !marks.isEmpty, let data = try? JSONEncoder().encode(marks) else { return }
        run.docmost.storedMarks = String(decoding: data, as: UTF8.self)
    }

    /// The stored marks (`StoredMarksAttribute`) for text typed after `stored` and before `next`: one the editor can't show
    /// ends there, unless `next` has it too.
    public static func storedMarks(_ stored: String?, before next: String?) -> String? {
        let marks = storedMarks(stored) ?? [], following = storedMarks(next) ?? []
        let kept = marks.filter { shownMark(of: $0) != nil || following.contains($0) }
        // As it was: written anew, the same marks can come out in another order, which counted as a change.
        guard kept.count < marks.count else { return stored }
        var run = AttributedString(" ")
        keep(kept, in: &run)
        return run.docmost.storedMarks
    }

    private static func storedMarks(_ json: String?) -> [PMMark]? {
        json.flatMap { try? JSONDecoder().decode([PMMark].self, from: Data($0.utf8)) }
    }

    /// The run's marks: a stored one the run still shows as it was goes back unchanged, one the editor can't show (an
    /// unknown mark, a text style without color) stays, and the rest is built from what the run shows now (a changed
    /// link, a new format). All built from the attributes, they changed whenever the paragraph was edited: a link lost
    /// `rel` and `title` and got `target` `_blank`, a highlight took its name's color (`#f9e79f` "yellow" became
    /// `#faf594`), and the block's difference to its base grew, so the engine's rebase gave up more often.
    private static func marks(for run: AttributedString.Runs.Run) -> [PMMark] {
        let shown = shownMarks(for: run)
        guard let stored = storedMarks(run.docmost.storedMarks) else { return shown }
        var marks: [PMMark] = []
        var added = shown
        for mark in stored {
            guard let back = shownMark(of: mark) else {
                marks.append(mark)
                continue
            }
            if let index = added.firstIndex(of: back) {
                marks.append(mark)
                added.remove(at: index)
            }
        }
        return marks + added
    }

    /// What the editor makes of `mark` alone: the mark `shownMarks(for:)` builds back from the attributes it shows as;
    /// nil if it shows as none.
    private static func shownMark(of mark: PMMark) -> PMMark? {
        var run = AttributedString(" ")
        apply(marks: [mark], to: &run)
        return run.runs.first.flatMap { shownMarks(for: $0).first }
    }

    /// The marks the run's attributes show, written as the web writes new ones (`InlineMark.mark`).
    private static func shownMarks(for run: AttributedString.Runs.Run) -> [PMMark] {
        var marks: [InlineMark] = []
        let intents = run.inlinePresentationIntent ?? []
        if intents.contains(.stronglyEmphasized) { marks.append(.bold) }
        if intents.contains(.emphasized) { marks.append(.italic) }
        if intents.contains(.strikethrough) { marks.append(.strike) }
        if intents.contains(.code) { marks.append(.code) }
        if run.docmost.underline == true { marks.append(.underline) }
        if run.docmost.superscript == true { marks.append(.superscript) }
        if run.docmost.subscript == true { marks.append(.subscript) }
        if let url = run.link { marks.append(.link(href: url.absoluteString, integrationProvider: run.docmost.linkProvider)) }
        if let highlight = run.docmost.highlight {
            marks.append(highlight.hasPrefix("#") ? .highlight(color: highlight, colorName: nil)
                                                  : .highlight(color: HighlightColors.hex(for: highlight), colorName: highlight))
        }
        if let color = run.docmost.textColor { marks.append(.textColor(color)) }
        if let comment = run.docmost.comment { marks.append(.comment(id: comment, resolved: run.docmost.commentResolved == true)) }
        return marks.map(\.mark)
    }

    private static func mergeAdjacentText(_ nodes: [PMNode]) -> [PMNode] {
        var merged: [PMNode] = []
        for node in nodes {
            if node.type == "text", let last = merged.last, last.type == "text", last.marks == node.marks {
                merged[merged.count - 1] = PMNode(type: "text", marks: last.marks, text: (last.text ?? "") + (node.text ?? ""))
            } else {
                merged.append(node)
            }
        }
        return merged
    }

    /// The atom an `inlineNode` attribute holds, without its key.
    public static func atom(of inlineNode: String) -> PMNode? {
        guard let json = inlineNode.split(separator: atomKeySeparator).first else { return nil }
        return try? JSONDecoder().decode(PMNode.self, from: Data(json.utf8))
    }

    /// On one line: a line break in an atom's text (a formula written with Shift-Return) would count as Return and split
    /// the block. The atom's JSON keeps the real text.
    ///
    /// An atom without text (an empty status or formula, which the web allows; a page mention with an empty label or an
    /// integration mention without an address, from an import or another client) gets a no-break space: an empty run
    /// loses its attributes, so the atom left the editor's text and went from the page with the next edit.
    public static func displayText(for node: PMNode) -> String {
        let text = String(atomText(for: node).map { $0.isNewline ? " " : $0 })
        return text.isEmpty ? "\u{00A0}" : text
    }

    private static func atomText(for node: PMNode) -> String {
        switch node.type {
        case "mention":
            let label = node.string("label") ?? "…"
            return node.string("entityType") == "user" ? "@\(label)" : label
        case "mathInline", "status": return node.string("text") ?? ""
        case "footnoteReference": return "[\(node.string("referenceNumber") ?? "?")]"
        case "integrationMention": return IntegrationLinks.describe(node.string("url") ?? "").inline
        // A date the web can't read shows as "Date" there; the kit has no texts of its own.
        case "date": return CalendarDay(node.string("date"))?.label() ?? "📅"
        case "templatePlaceholder": return node.string("hint") ?? ""
        case "templateVariable": return node.string("name") ?? ""
        // Docmost 0.98.1: a web page's preview by its title or address, and an anchor for links, which the reader leaves
        // out; while editing it shows, so it isn't deleted unseen.
        case "linkMention": return node.string("title").flatMap { $0.isEmpty ? nil : $0 } ?? node.string("url") ?? ""
        case "sectionAnchor": return "§"
        default: return "\u{FFFC}"
        }
    }
}

/// The web client's highlight colors (`color-selector.tsx`) in its order, name → hex. Exact values: the web picks its
/// light and dark highlight styles by hex.
public enum HighlightColors {
    public static let named: KeyValuePairs<String, String> = [
        "blue": "#98d8f2", "green": "#7edb6c", "purple": "#e0d6ed", "red": "#ffc6c2", "yellow": "#faf594",
        "orange": "#f5c8a9", "pink": "#f5cfe0", "gray": "#dfdfd7", "brown": "#d7c4b7",
    ]
    public static let names = named.map(\.key)

    public static func hex(for name: String) -> String {
        named.first { $0.key == name.lowercased() }?.value ?? "#faf594"
    }
}

/// The web client's text colors (`color-selector.tsx`) in its order, name → hex as it stores them in `textStyle`.
public enum TextColors {
    public static let named: KeyValuePairs<String, String> = [
        "blue": "#2563EB", "green": "#008A00", "purple": "#9333EA", "red": "#E00000", "yellow": "#EAB308",
        "orange": "#FFA500", "pink": "#BA4081", "gray": "#A8A29E", "brown": "#92400E",
    ]
}
