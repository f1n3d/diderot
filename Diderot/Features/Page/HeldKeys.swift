import UIKit

/// Keys typed while editing goes to another line (Return, Backspace at a line's start, a Markdown mark that turns it).
/// The text view shows that line only with SwiftUI's next updates; a key before then went into the text it still showed,
/// which the page took for the new line's: "Eins", Return, "Zwei" typed fast made the second line "EinsZwei". They wait
/// here, and are typed in order once the text view shows the line and its caret.
@MainActor final class HeldKeys {
    enum Key: Equatable {
        case text(String), delete
    }

    /// Whether editing is still on its way to another line.
    private let waits: () -> Bool
    /// The text view the keys go to; nil once editing has ended, and the keys go nowhere.
    private let view: () -> UITextView?
    private var keys: [Key] = []
    /// The held keys are being typed: they aren't held again.
    private var isTyping = false

    init(waits: @escaping () -> Bool, view: @escaping () -> UITextView?) {
        self.waits = waits
        self.view = view
    }

    /// Holds the key while editing is on its way, or behind keys that wait. False leaves it to the text view.
    func take(_ key: Key) -> Bool {
        guard !isTyping, !keys.isEmpty || waits() else { return false }
        keys.append(key)
        if keys.count == 1 { Task { await type() } }
        return true
    }

    private func type() async {
        while !keys.isEmpty {
            while waits() { try? await Task.sleep(for: .milliseconds(5)) }
            guard let view = view() else { return keys = [] }
            isTyping = true
            // Up to a key that sends editing on to another line itself.
            repeat {
                switch keys.first {
                case .text(let text): view.insertText(text)
                case .delete: view.deleteBackward()
                case nil: break
                }
                keys = Array(keys.dropFirst())
            } while !keys.isEmpty && !waits()
            isTyping = false
        }
    }
}
