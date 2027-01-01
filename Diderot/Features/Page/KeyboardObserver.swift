import SwiftUI
import UIKit
import DocmostKit

/// Reports the keyboard's top edge (accessory bar included) in window coordinates and its animation duration. The page
/// view turns off SwiftUI's keyboard avoidance and centers the active block itself, in one motion with the keyboard.
@MainActor
final class KeyboardObserver {
    private var token: NotificationCenter.ObservationToken?

    /// `top` is `nil` when the keyboard hides or isn't docked at the bottom (floating iPad keyboard).
    func start(onChange: @escaping @MainActor (_ top: CGFloat?, _ duration: Double) -> Void) {
        stop()
        token = NotificationCenter.default.addObserver(of: UIScreen.self, for: .keyboardWillChangeFrame) { message in
            guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else {
                onChange(nil, max(message.animationDuration, 0.1))
                return
            }
            let frame = window.convert(message.endFrame, from: window.screen.coordinateSpace)
            let bottom = window.bounds.maxY
            let docked = frame.height > 0 && frame.minY < bottom - 1 && frame.maxY >= bottom - 1
            onChange(docked ? frame.minY : nil, max(message.animationDuration, 0.1))
        }
    }

    func stop() {
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
    }
}

/// Signals when the editor it sits behind is in the window; only then may the editor request focus. An earlier
/// request fails (no window yet), yet SwiftUI already resigns the previous editor, so the keyboard hides and reappears;
/// in the window, UIKit hands focus over directly. Signals again when the lazy list moves the editor to another
/// container: leaving the window on the way costs it its focus.
struct FocusWhenInWindow: UIViewRepresentable {
    let request: () -> Void

    func makeUIView(context: Context) -> SignalView {
        SignalView(request: request)
    }

    func updateUIView(_ view: SignalView, context: Context) {
        view.request = request
    }

    final class SignalView: UIView {
        var request: () -> Void

        init(request: @escaping () -> Void) {
            self.request = request
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            // Next run loop: by then the sibling text field is in the window too.
            DispatchQueue.main.async { [weak self] in self?.request() }
        }
    }
}

/// The current first responder, for the active `TextEditor`'s text view and caret, which SwiftUI doesn't expose.
enum FirstResponder {
    fileprivate static weak var found: UIResponder?

    static var current: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.docmostReportFirstResponder), to: nil, from: nil, for: nil)
        return found
    }

    /// Caret (selection end) of the active text field in window coordinates, or `nil` without a usable value (yet):
    /// right after fast typing, the field sometimes returns an empty rect at the start.
    static var caretRectInWindow: CGRect? {
        guard let input = current as? (UIView & UITextInput), let range = input.selectedTextRange else { return nil }
        input.layoutIfNeeded()
        let caret = input.caretRect(for: range.end)
        guard !caret.isNull, !caret.isInfinite, caret.height >= 8 else { return nil }
        return input.convert(caret, to: nil)
    }
}

private extension UIResponder {
    @objc func docmostReportFirstResponder() {
        FirstResponder.found = self
    }
}

/// What SwiftUI's `TextEditor` has no API for, hooked once on the page editor's text view class:
/// - Backspace at the start of the text, which `TextEditor` doesn't report (the text doesn't change). The editor used to
///   put an invisible character there for Backspace to delete, but iOS then saw a letter before the cursor: no capital
///   letter and no sentence-start suggestions at a block's start. Other text views of that class pass through (the
///   handler answers `false`). The Return key stays with the text view: hooking `insertText` too left the keyboard at a
///   sentence start while typing.
/// - Keys that wait while editing goes to another line (`holdsKey`), and the marks typed text takes on
///   (`setTypingAttributes`), both in the text view's delegate.
/// - Formats saving can't keep, refused (`refusedActions`), so the selection menu and the keyboard don't offer them.
/// - "Comment" in the selection menu (`commentsOnSelection`, `commentOnSelection`), and "Select Blocks" (`selectBlocks`).
/// - The web editor's keys (`EditorKeyAction`) as key commands, ahead of the text view's own Tab and Return.
/// - Undo and redo through the engine's history (`EditorUndoManager`, `onUndo`).
@MainActor
enum TextInputHooks {
    static var onBackspaceAtStart: ((UITextView) -> Bool)?
    /// Whether the text view takes the key (`onKey`) now: the page's editor does, ↑ and ↓ only at a block's first or last
    /// line (nil: asked for no particular key). Other text views of the class keep Tab, Return and the arrows as they are.
    static var takesKey: ((UITextView, EditorKeyAction?) -> Bool)?
    static var onKey: ((UITextView, EditorKeyAction) -> Void)?
    /// Undo (false) or redo (true) from the system, for the text view that takes the editor's keys (`takesKey`).
    static var onUndo: ((UITextView, Bool) -> Void)?
    /// Whether the key waits (`HeldKeys`), so that the text view doesn't take it.
    static var holdsKey: ((UITextView, HeldKeys.Key) -> Bool)?
    private static var undoManagerKey: UInt8 = 0
    /// What the key commands call, added to the text view's class: no responder in the chain would answer it.
    static let keySelector = NSSelectorFromString("docmostEditorKey:")
    /// `wantsPriorityOverSystemBehavior`: Tab, Shift-Tab and Shift-Return go to the editor, not to the text view's
    /// typing or the focus system. A hook on the presses doesn't see them: the text view's keyboard input takes them
    /// before.
    static let keyCommands: [UIKeyCommand] = EditorKeyAction.shortcuts.map { shortcut in
        let command = UIKeyCommand(input: shortcut.input, modifierFlags: shortcut.modifiers, action: keySelector)
        command.wantsPriorityOverSystemBehavior = true
        return command
    }
    /// Whether the text view's page offers "Comment" for its selected text: asked when the selection menu is built and
    /// again when the entry is tapped. Other text views of the class answer false.
    static var commentsOnSelection: ((UITextView) -> Bool)?
    /// Opens the comment sheet for the text view's selected text.
    static var commentOnSelection: ((UITextView) -> Void)?
    /// Selects the block being edited as the first of several, from the menu of a text view that takes the editor's keys.
    static var selectBlocks: (() -> Void)?
    private static var hooked: Set<ObjectIdentifier> = []

    /// "Format › More…" opened the system's formatting panel, and ⌘+ and ⌘− step the font size: fonts, sizes, colors,
    /// line height and alignment, which the editor showed and saving dropped without a word (only bold, italic,
    /// underline and strikethrough map to Docmost's marks, `EditorText.normalized`). The panel's action has no public
    /// name; refusing it by name calls nothing private.
    static let refusedActions: Set<Selector> = [
        NSSelectorFromString("_showTextFormattingOptions:"),
        #selector(UIResponderStandardEditActions.increaseSize(_:)),
        #selector(UIResponderStandardEditActions.decreaseSize(_:)),
    ]

    static func install(on view: UITextView) {
        if let delegate = view.delegate { hookShouldChange(of: delegate, view: view) }
        // The class the view says it has: while it is observed, `object_getClass` gives KVO's subclass, which goes,
        // with the hook, once the observation ends.
        let cls: AnyClass = view.classForCoder
        // A subclass of a hooked class has the hook: a second one would ask the handler twice.
        guard !sequence(first: cls, next: class_getSuperclass).contains(where: { hooked.contains(ObjectIdentifier($0)) }) else { return }
        hooked.insert(ObjectIdentifier(cls))
        hookDeleteBackward(of: cls)
        hookCanPerformAction(of: cls)
        hookBuildMenu(of: cls)
        hookKeyCommands(of: cls)
        hookUndoManager(of: cls)
    }

    /// While a block is edited, the text view's undo manager is the editor's (`EditorUndoManager`): ⌘Z, ⌘⇧Z, shaking,
    /// the three-finger swipes and the edit menu's Undo go through the engine's history. Otherwise the text view's own.
    private static func hookUndoManager(of cls: AnyClass) {
        let selector = #selector(getter: UIResponder.undoManager)
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Function = @convention(c) (AnyObject, Selector) -> UndoManager?
        /// The class's own implementation, if it had one; an inherited one is looked up at each call.
        var own: Function?
        let block: @convention(block) (AnyObject) -> UndoManager? = { object in
            var manager: UndoManager?
            MainActor.assumeIsolated {
                if let view = object as? UITextView, takesKey?(view, nil) == true {
                    manager = editorUndoManager(of: view)
                } else if let own {
                    manager = own(object, selector)
                } else if let superclass = class_getSuperclass(cls), let implementation = class_getMethodImplementation(superclass, selector) {
                    manager = unsafeBitCast(implementation, to: Function.self)(object, selector)
                }
            }
            return manager
        }
        let implementation = imp_implementationWithBlock(block)
        if !class_addMethod(cls, selector, implementation, method_getTypeEncoding(method)) {
            own = unsafeBitCast(method_setImplementation(method, implementation), to: Function.self)
        }
    }

    /// The text view's editor undo manager, made once and kept by the text view: an undo goes to the text view it was
    /// asked from.
    static func editorUndoManager(of view: UITextView) -> EditorUndoManager {
        if let manager = objc_getAssociatedObject(view, &undoManagerKey) as? EditorUndoManager { return manager }
        let manager = EditorUndoManager { [weak view] redo in
            if let view { onUndo?(view, redo) }
        }
        objc_setAssociatedObject(view, &undoManagerKey, manager, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return manager
    }

    /// The editor's key commands next to the text view's own, and the method they call. Only the page's editor performs
    /// them (`canPerformAction`, `takesKey`); in other text views of the class the keys go on as without them.
    private static func hookKeyCommands(of cls: AnyClass) {
        let action: @convention(block) (AnyObject, UIKeyCommand) -> Void = { object, command in
            MainActor.assumeIsolated {
                guard let view = object as? UITextView, let input = command.input,
                      let key = EditorKeyAction(input: input, modifiers: command.modifierFlags) else { return }
                onKey?(view, key)
            }
        }
        class_addMethod(cls, keySelector, imp_implementationWithBlock(action), "v@:@")

        let selector = #selector(getter: UIResponder.keyCommands)
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Function = @convention(c) (AnyObject, Selector) -> NSArray?
        /// The class's own implementation, if it had one; an inherited one is looked up at each call.
        var own: Function?
        let block: @convention(block) (AnyObject) -> NSArray? = { object in
            var commands: NSArray?
            MainActor.assumeIsolated {
                var inherited: NSArray?
                if let own {
                    inherited = own(object, selector)
                } else if let superclass = class_getSuperclass(cls), let implementation = class_getMethodImplementation(superclass, selector) {
                    inherited = unsafeBitCast(implementation, to: Function.self)(object, selector)
                }
                commands = ((inherited as? [UIKeyCommand] ?? []) + keyCommands) as NSArray
            }
            return commands
        }
        let implementation = imp_implementationWithBlock(block)
        if !class_addMethod(cls, selector, implementation, method_getTypeEncoding(method)) {
            own = unsafeBitCast(method_setImplementation(method, implementation), to: Function.self)
        }
    }

    /// Adds "Comment" to the selection menu, before Cut, Copy and Paste (after them it lands on the menu's second page
    /// on narrow screens); only to a menu that has them, which other context menus of the text view don't. UIKit builds
    /// the menu along the responder chain, which ends at SwiftUI's app delegate, not the app's own: the entry it added
    /// there never showed. So it goes in here, at the first responder, and runs its action itself, as a command's
    /// selector would find no responder to answer it.
    private static func hookBuildMenu(of cls: AnyClass) {
        let selector = #selector(UIResponder.buildMenu(with:))
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Function = @convention(c) (AnyObject, Selector, UIMenuBuilder) -> Void
        /// The class's own implementation, if it had one; an inherited one is looked up at each call.
        var own: Function?
        let block: @convention(block) (AnyObject, UIMenuBuilder) -> Void = { object, builder in
            if let own {
                own(object, selector, builder)
            } else if let superclass = class_getSuperclass(cls), let inherited = class_getMethodImplementation(superclass, selector) {
                unsafeBitCast(inherited, to: Function.self)(object, selector, builder)
            }
            MainActor.assumeIsolated {
                guard builder.system == .context, builder.menu(for: .standardEdit) != nil, let view = object as? UITextView else { return }
                if takesKey?(view, nil) == true {
                    let item = UIAction(title: String(localized: "Select Blocks"), image: UIImage(systemName: "checklist")) { _ in selectBlocks?() }
                    builder.insertSibling(UIMenu(options: .displayInline, children: [item]), afterMenu: .standardEdit)
                }
                guard commentsOnSelection?(view) == true else { return }
                // Asked again at the tap: the selection or the right to comment may have gone since the menu was built.
                let item = UIAction(title: String(localized: "Comment"), image: UIImage(systemName: "text.bubble")) { [weak view] _ in
                    guard let view, commentsOnSelection?(view) == true else { return }
                    commentOnSelection?(view)
                }
                builder.insertSibling(UIMenu(options: .displayInline, children: [item]), beforeMenu: .standardEdit)
            }
        }
        let implementation = imp_implementationWithBlock(block)
        if !class_addMethod(cls, selector, implementation, method_getTypeEncoding(method)) {
            own = unsafeBitCast(method_setImplementation(method, implementation), to: Function.self)
        }
    }

    private static func hookCanPerformAction(of cls: AnyClass) {
        let selector = #selector(UIResponder.canPerformAction(_:withSender:))
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Function = @convention(c) (AnyObject, Selector, Selector, Any?) -> Bool
        /// The class's own implementation, if it had one; an inherited one is looked up at each call.
        var own: Function?
        let block: @convention(block) (AnyObject, Selector, Any?) -> Bool = { object, action, sender in
            if MainActor.assumeIsolated({ refusedActions.contains(action) }) { return false }
            if MainActor.assumeIsolated({ action == keySelector }) {
                return MainActor.assumeIsolated {
                    guard let view = object as? UITextView else { return false }
                    let key = (sender as? UIKeyCommand).flatMap { command in
                        command.input.flatMap { EditorKeyAction(input: $0, modifiers: command.modifierFlags) }
                    }
                    return takesKey?(view, key) == true
                }
            }
            if let own { return own(object, selector, action, sender) }
            guard let superclass = class_getSuperclass(cls), let inherited = class_getMethodImplementation(superclass, selector) else { return false }
            return unsafeBitCast(inherited, to: Function.self)(object, selector, action, sender)
        }
        let implementation = imp_implementationWithBlock(block)
        if !class_addMethod(cls, selector, implementation, method_getTypeEncoding(method)) {
            own = unsafeBitCast(method_setImplementation(method, implementation), to: Function.self)
        }
    }

    /// Asks before typed text goes in (`holdsKey`), through the text view's delegate: `insertText` can't be hooked (see
    /// above). SwiftUI's delegate doesn't answer `shouldChangeTextIn`; should it one day, its answer counts.
    private static func hookShouldChange(of delegate: any UITextViewDelegate, view: UITextView) {
        guard let cls = object_getClass(delegate), hooked.insert(ObjectIdentifier(cls)).inserted else { return }
        let selector = #selector(UITextViewDelegate.textView(_:shouldChangeTextIn:replacementText:))
        typealias Function = @convention(c) (AnyObject, Selector, UITextView, NSRange, NSString) -> Bool
        var own: Function?
        let block: @convention(block) (AnyObject, UITextView, NSRange, NSString) -> Bool = { object, view, range, text in
            // Only typing: not what replaces text (a correction, a paste over a selection).
            if range.length == 0, text.length > 0, MainActor.assumeIsolated({ holdsKey?(view, .text(text as String)) == true }) { return false }
            if text.length > 0 { MainActor.assumeIsolated { setTypingAttributes(for: text as String, over: range, in: view) } }
            return own?(object, selector, view, range, text) ?? true
        }
        let implementation = imp_implementationWithBlock(block)
        if let method = class_getInstanceMethod(cls, selector) {
            own = unsafeBitCast(method_getImplementation(method), to: Function.self)
            class_replaceMethod(cls, selector, implementation, method_getTypeEncoding(method))
        } else {
            class_addMethod(cls, selector, implementation, "B@:@{_NSRange=QQ}@")
            // A text view asks its delegate what it answers only when it gets it.
            view.delegate = nil
            view.delegate = delegate
        }
    }

    /// The cursor while words before it are corrected: its place from the text's end, and its own typing attributes.
    private static var cursor: (view: UITextView, toEnd: Int, attributes: [NSAttributedString.Key: Any])?

    /// What typed text takes on. A correction takes all its word had, and the cursor then goes on with its own: a format
    /// switched off there, or a mark it has left (`EditorText.pastLink`), ended with the word. Typed over a whole mark,
    /// text leaves the mark: before SwiftUI's next update only the first letter would have it.
    static func setTypingAttributes(for typed: String, over range: NSRange, in view: UITextView) {
        let text = view.textStorage
        // Not while the keyboard composes text (Japanese input), which replaces it at each key.
        guard view.markedTextRange == nil, range.upperBound <= text.length else { return }
        guard range == view.selectedRange else {
            guard range.length > 0 else { return }
            cursor = cursor ?? (view, text.length - view.selectedRange.upperBound, view.typingAttributes)
            view.typingAttributes = text.attributes(at: range.location, effectiveRange: nil)
            // For the toolbar, where no key comes right away.
            DispatchQueue.main.async { endCorrection() }
            return
        }
        endCorrection()
        let next = range.upperBound < text.length ? text.attributes(at: range.upperBound, effectiveRange: nil) : [:]
        let stored = NSAttributedString.Key(DocmostAttributes.StoredMarksAttribute.name)
        let names = [DocmostAttributes.LinkProviderAttribute.name, DocmostAttributes.CommentAttribute.name,
                     DocmostAttributes.SuperscriptAttribute.name, DocmostAttributes.SubscriptAttribute.name]
        for key in [.link, stored] + names.map({ NSAttributedString.Key($0) }) where view.typingAttributes[key] as? NSObject != next[key] as? NSObject {
            // More than a letter may be a suggestion for the selected word, which keeps a mark on all of it.
            var marked = NSRange(location: NSNotFound, length: 0)
            if range.length > 0, typed.count > 1 { _ = text.attribute(key, at: range.location, longestEffectiveRange: &marked, in: range) }
            guard marked != range else { continue }
            view.typingAttributes[key] = key == stored
                ? InlineAttributedText.storedMarks(view.typingAttributes[key] as? String, before: next[key] as? String) : nil
        }
    }

    /// Not where a tap has taken the cursor elsewhere, which corrects the word too: that place has its own.
    private static func endCorrection() {
        if let cursor, cursor.view.selectedRange == NSRange(location: cursor.view.textStorage.length - cursor.toEnd, length: 0) {
            cursor.view.typingAttributes = cursor.attributes
        }
        cursor = nil
    }

    private static func hookDeleteBackward(of cls: AnyClass) {
        let selector = #selector(UITextView.deleteBackward)
        guard let method = class_getInstanceMethod(cls, selector) else {
            AppLog.ui.fault("\(NSStringFromClass(cls), privacy: .public) has no deleteBackward: Backspace at a block's start won't join it")
            return
        }
        typealias Function = @convention(c) (AnyObject, Selector) -> Void
        /// The class's own implementation, if it had one; an inherited one is looked up at each call.
        var own: Function?
        let block: @convention(block) (AnyObject) -> Void = { object in
            let handled = MainActor.assumeIsolated {
                guard let view = object as? UITextView else { return false }
                if holdsKey?(view, .delete) == true { return true }
                guard view.selectedRange == NSRange(location: 0, length: 0) else { return false }
                return onBackspaceAtStart?(view) ?? false
            }
            guard !handled else { return }
            if let own {
                own(object, selector)
            } else if let superclass = class_getSuperclass(cls), let inherited = class_getMethodImplementation(superclass, selector) {
                // As the superclass has it now, so a change made there later (another hook) still runs.
                unsafeBitCast(inherited, to: Function.self)(object, selector)
            }
        }
        let implementation = imp_implementationWithBlock(block)
        // An inherited method gets an override on this class only, so other subclasses of its superclass stay as they are.
        if !class_addMethod(cls, selector, implementation, method_getTypeEncoding(method)) {
            own = unsafeBitCast(method_setImplementation(method, implementation), to: Function.self)
        }
    }
}

/// The page editor's undo, for ⌘Z, ⌘⇧Z, shaking and the three-finger swipes: the engine's Yjs history, as the toolbar's
/// Undo and Redo and the web editor have it. The text view's own knew only what was typed in the active block since it
/// became active: Return's split, a conversion or typing in another block stayed. It takes no registrations, so the
/// text view's typing builds no second history. Undo is always offered: the engine says when there is nothing to undo.
@MainActor
final class EditorUndoManager: UndoManager {
    private let step: (Bool) -> Void

    /// `step`: undoes (false) or redoes (true).
    init(step: @escaping (Bool) -> Void) {
        self.step = step
        super.init()
        super.disableUndoRegistration()
    }

    override var canUndo: Bool { true }
    override var canRedo: Bool { true }
    override var undoActionName: String { "" }
    override var redoActionName: String { "" }

    /// Registration stays off for good: the text view's disable and enable pairs, or an enable without its disable,
    /// leave it so.
    override func disableUndoRegistration() {}
    override func enableUndoRegistration() {}

    override func undo() { step(false) }
    override func redo() { step(true) }
}
