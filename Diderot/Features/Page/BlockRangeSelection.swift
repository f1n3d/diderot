import SwiftUI
import UIKit

/// Dragging a selection's handle, or the pointer, out of the block being edited selects whole blocks, up to the one under
/// it (`DocumentModel.blockRange`). On the page's scroll view, beside the text view's own gesture, which goes on meanwhile
/// and stops at its edge: it only watches and never recognizes. A pan never began there, as the text view's gestures make
/// others wait for them.
final class BlockRangeDrag: UIGestureRecognizer {
    private weak var model: DocumentModel?
    private weak var finger: UITouch?
    private var beganAt = CGPoint.zero
    private var beganAtHandle = false
    /// The finger went farther than the page's scrolling needs to begin.
    private var wentFar = false
    private var beganWith = NSRange()
    /// Runs while blocks are being selected: at the screen's edge the page scrolls under a finger that stays.
    private var ticks: CADisplayLink?
    /// The keyboard's top edge in the window (`CentersAboveKeyboard`): it covers the page's lower part. Nil without one.
    var keyboardTop: CGFloat?

    init(model: DocumentModel) {
        self.model = model
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    /// Watches the drags on the page around `view`, its editor.
    func attach(to view: UITextView) {
        let around = sequence(first: view.superview) { $0?.superview }.lazy.compactMap { $0 as? UIScrollView }.first
        if let around, self.view !== around { around.addGestureRecognizer(self) }
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard numberOfTouches == 1, let touch = touches.first, let model, model.active != nil,
              let editor = model.editorTextView, let range = editor.selectedTextRange
        else { return state = .failed }
        finger = touch
        beganAt = touch.location(in: nil)
        wentFar = false
        beganWith = editor.selectedRange
        let point = touch.location(in: editor)
        // A finger's width around a handle, which sticks out of its line.
        beganAtHandle = !range.isEmpty && [range.start, range.end].contains { editor.caretRect(for: $0).insetBy(dx: -30, dy: -30).contains(point) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard ticks == nil, let finger, let model, model.active != nil, let editor = model.editorTextView, editor.selectedRange.length > 0,
              beganAtHandle || editor.selectedRange != beganWith, (view as? UIScrollView)?.isDragging == false,
              !(editor.bounds.minY...editor.bounds.maxY).contains(finger.location(in: editor).y)
        else { return }
        // A swipe beside a handle scrolls the page: by the move after a long enough way the scroll view has begun, if it does.
        guard wentFar else {
            let point = finger.location(in: nil)
            wentFar = hypot(point.x - beganAt.x, point.y - beganAt.y) > 20
            return
        }
        model.startBlockRange()
        ticks = CADisplayLink(target: self, selector: #selector(tick))
        ticks?.add(to: .main, forMode: .common)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

    override func reset() {
        super.reset()
        finger = nil
        guard ticks != nil else { return }
        ticks?.invalidate()
        ticks = nil
        model?.deactivate()
    }

    @objc private func tick() {
        guard let finger, let scrollView = view as? UIScrollView, let window = scrollView.window else { return }
        let page = scrollView.convert(scrollView.bounds.inset(by: scrollView.adjustedContentInset), to: window)
        let y = finger.location(in: window).y, edge: CGFloat = 50
        let top = page.minY + edge, bottom = min(page.maxY, keyboardTop ?? .infinity) - edge
        let past = y < top ? y - top : y > bottom ? y - bottom : 0
        if past != 0 {
            let inset = scrollView.adjustedContentInset
            let end = max(-inset.top, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
            scrollView.contentOffset.y = min(max(scrollView.contentOffset.y + past / 6, -inset.top), end)
        }
        // The scroll view's own coordinates are its content's: the page's (`DocumentModel.documentSpace`).
        model?.extendBlockRange(to: finger.location(in: scrollView))
    }
}

/// A block in a selection of several: it shows selected, and says where it is while there is one.
struct BlockRangeMark: ViewModifier {
    let model: DocumentModel
    let path: [Int]

    func body(content: Content) -> some View {
        let range = model.blockRange
        let selects = range != nil, isSelected = range?.paths.contains(path) == true
        content
            .onGeometryChange(for: CGRect?.self) { selects ? $0.frame(in: .named(DocumentModel.documentSpace)) : nil } action: { frame in
                if let frame { model.blockFrames[path] = frame }
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.accentColor.opacity(0.2))
                        .padding(.horizontal, -4)
                        .padding(.vertical, -2)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Over the page's blocks while several are selected: a tap selects up to the block there instead of editing it.
struct BlockRangeTaps: View {
    let model: DocumentModel

    var body: some View {
        if model.selectsBlocks, !model.hasActiveBlock {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .named(DocumentModel.documentSpace)) { model.extendBlockRange(to: $0) }
                .accessibilityHidden(true)
        }
    }
}

/// What can be done with several selected blocks, at the bottom of the page: they can be higher than the screen, and a
/// menu over them out of sight. Once the finger is up: the keyboard has gone by then.
struct BlockRangeBar: View {
    let model: DocumentModel

    var body: some View {
        if let range = model.blockRange, !model.hasActiveBlock {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(range.paths.count) blocks selected")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .accessibilityIdentifier("block-range-count")
                    Text("Tap a block to select up to there.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("Copy") { model.copyBlockRange() }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(Color.onAccent)
                    .keyboardShortcut("c", modifiers: .command)
                    .accessibilityIdentifier("block-range-copy")
                Button("Done") { model.deselectBlock() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("block-range-done")
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }
}
