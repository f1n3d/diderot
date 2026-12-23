import SwiftUI
import UIKit

/// Dragging a selection's handle, or the pointer, out of the block being edited selects on into the page's other blocks
/// (`DocumentModel.blockRange`): iOS's own selection ends with the text view. With several blocks selected iOS moves the
/// handles itself (`PageSelectionView`), and this scrolls the page under them. On the page's scroll view, beside the text
/// views' own gestures, which go on meanwhile: it only watches and never recognizes. A pan never began there, as the
/// text view's gestures make others wait for them.
final class BlockRangeDrag: UIGestureRecognizer {
    private weak var model: DocumentModel?
    private weak var finger: UITouch?
    private var beganAt = CGPoint.zero
    /// The text view's selection as the finger came down, and the end of it that stays when the finger took a handle.
    private var beganWith = NSRange()
    private var fixedEnd: Int?
    /// How far above or below the finger the line of the handle it took is, as iOS has it too: the finger holds the
    /// handle's knob, beside the line.
    private var lineFromFinger: CGFloat = 0
    /// The finger took a handle of several selected blocks.
    private var movesHandle = false
    /// The finger went farther than the page's scrolling needs to begin.
    private var wentFar = false
    /// Runs while the finger selects blocks: at the screen's edge the page scrolls under a finger that stays.
    private var ticks: CADisplayLink?
    /// The keyboard's top edge in the window (`CentersAboveKeyboard`): it covers the page's lower part. Nil without one.
    var keyboardTop: CGFloat?

    init(model: DocumentModel) {
        self.model = model
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    /// Watches the drags on the page around `view`, its editor or its selection.
    func attach(to view: UIView) {
        let around = sequence(first: view.superview) { $0?.superview }.lazy.compactMap { $0 as? UIScrollView }.first
        if let around, self.view !== around { around.addGestureRecognizer(self) }
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard numberOfTouches == 1, let touch = touches.first, let model else { return state = .failed }
        movesHandle = model.active == nil
        guard let view: UIView & UITextInput = movesHandle ? model.selectionView : model.editorTextView, let range = view.selectedTextRange
        else { return state = .failed }
        finger = touch
        beganAt = touch.location(in: nil)
        wentFar = false
        let point = touch.location(in: view)
        // A finger's width around a handle, which sticks out of its line; of two so close the nearer one.
        let handles = range.isEmpty ? [] : [range.start, range.end].map { view.caretRect(for: $0) }
        let taken = handles.indices.filter { handles[$0].insetBy(dx: -30, dy: -30).contains(point) }
            .min { abs(handles[$0].midX - point.x) < abs(handles[$1].midX - point.x) }
        if movesHandle, taken == nil { return state = .failed }
        beganWith = model.editorTextView?.selectedRange ?? NSRange()
        lineFromFinger = taken.map { handles[$0].midY - point.y } ?? 0
        fixedEnd = taken.map { $0 == 0 ? NSMaxRange(beganWith) : beganWith.location }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard ticks == nil, let finger, let model else { return }
        if !movesHandle {
            guard model.active != nil, let editor = model.editorTextView, editor.selectedRange.length > 0,
                  fixedEnd != nil || editor.selectedRange != beganWith, (view as? UIScrollView)?.isDragging == false,
                  !(editor.bounds.minY...editor.bounds.maxY).contains(finger.location(in: editor).y)
            else { return }
            // A swipe beside a handle scrolls the page: by the move after a long enough way the scroll view has begun, if
            // it does.
            guard wentFar else {
                let point = finger.location(in: nil)
                wentFar = hypot(point.x - beganAt.x, point.y - beganAt.y) > 20
                return
            }
            let selected = editor.selectedRange, goesDown = finger.location(in: editor).y > editor.bounds.maxY
            let fixed = fixedEnd ?? (goesDown ? selected.location : NSMaxRange(selected))
            model.startBlockRange(from: fixed, to: goesDown ? editor.text.utf16.count : 0)
        }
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
        if !movesHandle { model?.selectionTakesOver() }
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
        } else if movesHandle {
            return
        }
        // The scroll view's own coordinates are its content's: the page's (`DocumentModel.documentSpace`).
        var point = finger.location(in: scrollView)
        point.y += lineFromFinger
        model?.selectionView?.extend(to: point)
    }
}

/// A block in a selection of several: it says where it is while there is one, and with VoiceOver shows selected.
struct BlockRangeMark: ViewModifier {
    let model: DocumentModel
    let path: [Int]

    func body(content: Content) -> some View {
        let range = model.blockRange
        let selects = range != nil, isSelected = model.selectsWholeBlocks && range?.paths.contains(path) == true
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

/// What VoiceOver can do with several selected blocks, at the bottom of the page.
struct BlockRangeBar: View {
    let model: DocumentModel

    var body: some View {
        if model.selectsWholeBlocks, let range = model.blockRange, !model.hasActiveBlock {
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
            .background(.themeBar)
            .overlay(alignment: .top) { Divider() }
        }
    }
}
