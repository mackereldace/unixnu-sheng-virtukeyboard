// Focus is supplied by the foreground app or by an already authorised AX observer.
// Unknown never means the user tapped inside an editable control.
public enum CoverDisplay: String, Sendable { case hidden, handle, keyboard }
public enum CoverFocus: Sendable { case unknown, inactive, editing }

/// Pure, process-local display policy. Supply the foreground focus yourself.
/// An unknown cover always hides the panel, even after manual opening.
public struct CoverPolicy {
    public init() {}
    public private(set) var attached: Bool?
    public private(set) var active = true
    private var editing: UInt64?
    private var dismissed: UInt64?
    private var fallback = false
    public private(set) var manual = false
    public var enabled: Bool { active && attached == false }
    public var isDismissed: Bool { enabled && dismissed != nil && dismissed == editing }
    public var display: CoverDisplay {
        guard enabled else { return .hidden }
        return manual || fallback || (editing != nil && !isDismissed) ? .keyboard : .handle
    }
    private mutating func reset(keepManual: Bool = false) {
        if !keepManual { manual = false }
        fallback = false
        dismissed = nil
        editing = nil
    }
    public mutating func setAttached(_ state: Bool?, autoFocus: Bool) {
        guard attached != state else { return }
        reset()
        attached = state
        fallback = enabled && !autoFocus
    }
    public mutating func setActive(_ value: Bool) {
        if active != value { reset(); active = value }
    }
    public mutating func setFocus(_ state: CoverFocus, identity: UInt64, interaction: Bool = false) {
        guard enabled else { return }
        switch state {
        case .inactive:
            // Only the bottom-right button pins the keyboard. A real blur
            // ends an automatic opening, even the one-off detach fallback.
            reset(keepManual: true)
        case .editing:
            fallback = false
            if interaction || identity != dismissed { dismissed = nil }
            editing = identity
        case .unknown:
            // No new evidence. Do not undo a manual close on duplicate events.
            editing = nil
        }
    }
    public mutating func open() {
        guard enabled else { return }
        manual = true
        fallback = false
        dismissed = nil
    }
    public mutating func close() {
        manual = false
        fallback = false
        dismissed = editing
    }
}
