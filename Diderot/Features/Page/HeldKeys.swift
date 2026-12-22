import UIKit

/// Keys typed while editing goes to another line (Return, Backspace at a line's start, a Markdown mark that turns it).
/// The text view shows that line only with SwiftUI's next updates; a key before then went into the text it still showed,
/// which the page took for the new line's: "Eins", Return, "Zwei" typed fast made the second line "EinsZwei". They wait
/// here, and are typed in order once the text view shows the line and its caret.
@MainActor final class HeldKeys {
    enum Key {
        case text(String), delete
        /// An editor key or undo, which acts on the line as the keys before it leave it.
        case action(@MainActor () -> Void)
    }

    /// Whether editing is still on its way to another line.
    private let waits: () -> Bool
    /// Has the page take in what was typed last, which may send editing on its way (`DocumentModel.takeInTypedText`).
    private let takeIn: () -> Void
    /// The text view the keys go to; nil where they have no line any more, and go nowhere.
    private let view: () -> UITextView?
    private var keys: [Key] = []
    /// The held keys are being typed: they aren't held again.
    private(set) var isTyping = false

    init(waits: @escaping () -> Bool, takeIn: @escaping () -> Void, view: @escaping () -> UITextView?) {
        self.waits = waits
        self.takeIn = takeIn
        self.view = view
    }

    /// Holds the key while editing is on its way, or behind keys that wait. False leaves it to the text view.
    func take(_ key: Key) -> Bool {
        guard !isTyping else { return false }
        if keys.isEmpty {
            // Longer text is a paste, whose formatting would go; nobody pastes or dictates in the moment this takes.
            if case .text(let text) = key, text.count > 1 { return false }
            guard waits() else {
                // Return: at once, not only with SwiftUI's report.
                if case .text("\n") = key { Task { takeIn() } }
                return false
            }
            Task { await type() }
        }
        keys.append(key)
        return true
    }

    /// The keys that wait, which are then not typed: their line is being left (`DocumentModel.typeHeldKeys`).
    func takeAll() -> [Key] {
        defer { keys = [] }
        return keys
    }

    /// Waits until the keys that wait are typed, a second at most: before the page's input is saved.
    func typed() async {
        for _ in 0..<100 where !keys.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func type() async {
        takeIn()
        while !keys.isEmpty {
            // Nor into letters being composed, which it would replace.
            while waits() || view()?.markedTextRange != nil { try? await Task.sleep(for: .milliseconds(5)) }
            guard let view = view() else { return keys = [] }
            isTyping = true
            // Up to a key that sends editing on to another line itself.
            while !keys.isEmpty, !waits() {
                switch keys.removeFirst() {
                case .text(let text): view.insertText(text)
                case .delete: view.deleteBackward()
                case .action(let action): action()
                }
            }
            // The keyboard didn't type them: told nothing, it went on as at the line's start, with capital letters. All of it
            // now, not the first half before the keys: then the next key's letter at times went to the line's start.
            view.inputDelegate?.textWillChange(view)
            view.inputDelegate?.textDidChange(view)
            view.inputDelegate?.selectionWillChange(view)
            view.inputDelegate?.selectionDidChange(view)
            isTyping = false
            takeIn()
        }
    }
}
