import AppKit

// NSTouch objects can be replaced on every report. Their identities, compared
// using isEqual, survive until the corresponding contact is lifted or cancelled.
private struct Finger: Hashable {
    let raw: NSObjectProtocol & NSCopying
    init(_ touch: NSTouch) { raw = touch.identity }
    static func == (a: Self, b: Self) -> Bool { a.raw.isEqual(b.raw) }
    func hash(into hasher: inout Hasher) { hasher.combine(raw.hash) }
}

private final class PressRecognizer: NSGestureRecognizer {
    private var fingers = [Finger: Int]()
    private var sequence = 0
    private var surface: KeySurface? { view as? KeySurface }

    override func touchesBegan(with event: NSEvent) {
        super.touchesBegan(with: event)
        guard let surface else { return }
        var hits = [(Int, CGPoint)]()
        for t in event.touches(matching: .began, in: surface) where t.type == .direct {
            let finger = Finger(t)
            guard fingers[finger] == nil else { continue }
            sequence &+= 1
            fingers[finger] = sequence
            hits.append((sequence, t.location(in: surface)))
        }
        guard !hits.isEmpty else {
            if state == .possible { state = .failed }
            return
        }
        state = state == .possible ? .began : .changed
        if state == .began || state == .changed { surface.press(hits) }
    }

    override func touchesMoved(with event: NSEvent) {
        super.touchesMoved(with: event)
        guard let surface, !fingers.isEmpty else { return }
        for t in event.touches(matching: .moved, in: surface) where t.type == .direct {
            if let id = fingers[Finger(t)] { surface.moved(id, to: t.location(in: surface)) }
        }
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(with event: NSEvent) {
        super.touchesEnded(with: event)
        finish(event, cancelled: false)
    }
    override func touchesCancelled(with event: NSEvent) {
        super.touchesCancelled(with: event)
        finish(event, cancelled: true)
    }
    private func finish(_ event: NSEvent, cancelled: Bool) {
        guard let surface, !fingers.isEmpty else { return }
        let phase: NSTouch.Phase = cancelled ? .cancelled : .ended
        var matches = 0
        for t in event.touches(matching: phase, in: surface) where t.type == .direct {
            guard let id = fingers.removeValue(forKey: Finger(t)) else { continue }
            matches += 1
            if !cancelled { surface.moved(id, to: t.location(in: surface)) }
            surface.finish(id, cancelled: cancelled)
        }
        // AppKit can cancel a whole stream without an individual last sample.
        if matches == 0 {
            for id in Array(fingers.values) { surface.finish(id, cancelled: true) }
            fingers.removeAll()
        }
        guard state == .began || state == .changed else { return }
        if fingers.isEmpty { state = cancelled ? .cancelled : .ended }
        else { state = .changed }
    }

    override func reset() {
        let ids = Array(fingers.values)
        fingers.removeAll(keepingCapacity: true)
        for id in ids { surface?.finish(id, cancelled: true) }
        super.reset()
    }
}

final class KeySurface: NSView, NSGestureRecognizerDelegate {
    private let model: VirtualKeyboardModel
    private var locations = [Int: Int]()
    var suspended = false
    private var unit: CGFloat { bounds.width / 822 }
    private let pressRecognizer = PressRecognizer(target: nil, action: nil)
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(frame: CGRect, model: VirtualKeyboardModel) {
        self.model = model
        super.init(frame: frame)
        allowedTouchTypes = [.direct]
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    func install() {
        guard window != nil, gestureRecognizers.isEmpty else { return }
        pressRecognizer.allowedTouchTypes = [.direct]
        pressRecognizer.delegate = self
        addGestureRecognizer(pressRecognizer)
        // Some versions of the tablet's gesture bridge emit only a complete
        // click. Use it only if the raw recognizer did not recognize a press.
        let fallback = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        fallback.allowedTouchTypes = [.direct]
        fallback.delegate = self
        fallback.delaysPrimaryMouseButtonEvents = false
        addGestureRecognizer(fallback)
    }
    // AppKit routes trackpad clicks as mouse events. Keep them out of both
    // direct-touch recognizers so a single click has only one delivery path.
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp: return false
        default: return true
        }
    }
    override func mouseDown(with event: NSEvent) {
        finish(0, cancelled: true)
        press([(0, convert(event.locationInWindow, from: nil))])
    }
    override func mouseDragged(with event: NSEvent) {
        moved(0, to: convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        moved(0, to: convert(event.locationInWindow, from: nil))
        finish(0, cancelled: false)
    }
    override func mouseCancelled(with event: NSEvent) {
        finish(0, cancelled: true)
    }
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        otherGestureRecognizer === pressRecognizer
    }
    @objc private func clicked(_ g: NSClickGestureRecognizer) {
        guard !suspended, g.state == .ended, let i = KeyDeck.index(at: g.location(in: self), unit: unit) else { return }
        model.activate(i)
    }
    func press(_ points: [(Int, CGPoint)]) {
        guard !suspended else { return }
        var batch = [TouchBinding]()
        for (id, point) in points {
            guard locations[id] == nil, let index = KeyDeck.index(at: point, unit: unit) else { continue }
            locations[id] = index
            batch.append(KeyDeck.binding(index,id:id))
        }
        if !batch.isEmpty { model.begin(batch) }
    }
    func moved(_ id: Int, to point: CGPoint) {
        guard let index = locations[id] else { return }
        // Ignore small finger drift. Sliding off cancels only that finger's
        // pending modifier, close, or repeat, never a neighbouring character.
        let margin = max(6, 8 * unit)
        if !KeyDeck.rect(index, unit: unit).insetBy(dx: -margin, dy: -margin).contains(point) {
            finish(id, cancelled: true)
        }
    }
    func finish(_ id: Int, cancelled: Bool) {
        guard locations.removeValue(forKey: id) != nil else { return }
        model.end(id, cancelled: cancelled)
    }
    func cancelAll() {
        locations.removeAll(keepingCapacity: true)
        model.cancelContacts()
    }
}

// Three non-overlapping, 48pt-tall hit zones. The whole centre strip moves
// the panel; the ends resize it. Never cover the F row or the close key.
final class DragHandleView: NSView {
    weak var panel: NSPanel?
    var toggleTheme: (() -> Void)?
    var showControls: ((NSPoint) -> Void)?
    var onStart: ((KeyboardGeometry.Grip) -> Void)?
    var onEnd: (() -> Void)?
    private var startFrame: CGRect?
    private var startPoint = CGPoint.zero
    private var grip: KeyboardGeometry.Grip = .move
    private var screen = CGRect.zero
    private var pendingFrame: CGRect?
    private var frameQueued = false
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override init(frame rect: NSRect) {
        super.init(frame: rect)
        allowedTouchTypes = [.direct]
        // Use one 8-bit alpha step so transparent pixels can still receive
        // window events. No grip background, border, or visible resize zones.
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(1.0 / 255.0).cgColor
        toolTip = "拖动中间移动，双击切换主题。拖动两端缩放，双击两端还原。长按可设置大小和候选窗层级。"
    }
    required init?(coder: NSCoder) { fatalError() }
    func install() {
        guard window != nil, gestureRecognizers.isEmpty else { return }
        let pan = NSPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [.direct]
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        let double = NSClickGestureRecognizer(target: self, action: #selector(doubleClick(_:)))
        double.allowedTouchTypes = [.direct]
        double.numberOfClicksRequired = 2
        addGestureRecognizer(double)
        let press = NSPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        press.allowedTouchTypes = [.direct]
        press.minimumPressDuration = 0.48
        press.allowableMovement = 7
        addGestureRecognizer(press)
    }
    @objc private func longPress(_ g: NSPressGestureRecognizer) {
        guard g.state == .began, startFrame == nil else { return }
        showControls?(g.location(in: self))
    }
    override func rightMouseDown(with event: NSEvent) {
        showControls?(convert(event.locationInWindow, from: nil))
    }
    override func resetCursorRects() {
        let edge = KeyboardGeometry.grip
        addCursorRect(NSRect(x: edge, y: 0, width: max(0, bounds.width-2*edge), height: bounds.height), cursor: .openHand)
        for x in [0, bounds.width-edge] {
            addCursorRect(NSRect(x: x, y: 0, width: edge, height: bounds.height), cursor: .resizeLeftRight)
        }
    }
    @objc private func doubleClick(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended, let panel else { return }
        if KeyboardGeometry(width: bounds.width).region(g.location(in: self).x) == .move {
            toggleTheme?()
        } else if let vf = (panel.screen ?? NSScreen.main)?.visibleFrame {
            onStart?(.right)
            panel.setFrame(KeyboardGeometry.resetSize(panel.frame, screen: vf), display: true, animate: false)
            onEnd?()
        }
    }
    func cancelDrag() {
        guard startFrame != nil else { return }
        startFrame = nil
        pendingFrame = nil
        onEnd?()
    }
    private func applyPendingFrame() {
        guard let frame = pendingFrame, let panel else { return }
        pendingFrame = nil
        guard panel.frame != frame else { return }
        if grip == .move { panel.setFrameOrigin(frame.origin) }
        else { panel.setFrame(frame, display: false, animate: false) }
    }
    @objc private func handlePan(_ g: NSPanGestureRecognizer) {
        guard let panel else { return }
        let point = panel.convertPoint(toScreen: g.location(in: nil))
        switch g.state {
        case .began:
            guard let vf = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
            screen = vf
            let translation = g.translation(in: nil)
            startPoint = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
            startFrame = panel.frame
            grip = KeyboardGeometry(width: bounds.width).region(startPoint.x - panel.frame.minX)
            onStart?(grip)
            fallthrough
        case .changed, .ended:
            guard let start = startFrame else { return }
            let delta = CGPoint(x: point.x - startPoint.x, y: point.y - startPoint.y)
            pendingFrame = KeyboardGeometry.drag(grip, start: start, delta: delta, screen: screen)
            if g.state == .ended {
                applyPendingFrame()
                cancelDrag()
            } else if !frameQueued {
                frameQueued = true
                DispatchQueue.main.async { [weak self] in
                    self?.frameQueued = false
                    self?.applyPendingFrame()
                }
            }
        default:
            cancelDrag()
        }
    }
}
