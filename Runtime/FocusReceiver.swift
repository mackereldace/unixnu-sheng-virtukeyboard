import AppKit

// User-session endpoint. This interface has no reference to the HID service.
final class FocusReceiver: NSObject, NSXPCListenerDelegate {
    struct Snapshot {
        let pid: pid_t
        let source: UUID
        let editing: Bool
        let sequence: UInt64
    }
    private var sequence: UInt64 = 0
    private(set) var current: Snapshot?
    var foreground: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var change: ((Snapshot?, Bool) -> Void)?
    private let listener: NSXPCListener
    init(listener: NSXPCListener = NSXPCListener(machServiceName: textFocusServiceName)) {
        self.listener = listener
        super.init()
    }
    func start() { listener.delegate = self; listener.resume() }
    deinit { listener.invalidate() }

    func select(_ pid: pid_t?) {
        if current?.pid != pid { current = nil }
    }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard c.effectiveUserIdentifier == geteuid(), c.processIdentifier > 0 else { return false }
        let peer = Peer(self, pid: c.processIdentifier)
        c.exportedInterface = NSXPCInterface(with: TabletFocusInput.self)
        c.exportedObject = peer
        c.invalidationHandler = { [weak self, id = peer.id] in
            DispatchQueue.main.async {
                guard let self, self.current?.source == id else { return }
                self.current = nil
                self.change?(nil, false)
            }
        }
        c.resume()
        return true
    }

    private final class Peer: NSObject, TabletFocusInput {
        weak var receiver: FocusReceiver?
        let id = UUID()
        let pid: pid_t
        init(_ receiver: FocusReceiver, pid: pid_t) {
            self.receiver = receiver
            self.pid = pid
        }
        func report(_ event: Int32) {
            guard let input = TextFocusEvent(rawValue: event) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let r = self.receiver, r.foreground() == self.pid else { return }
                if input == .leave && r.current?.source == self.id && r.current?.editing == false { return }
                if input != .tap || r.current?.source != self.id || r.current?.editing != true {
                    r.sequence &+= 1
                }
                let state = Snapshot(pid: self.pid, source: self.id, editing: input != .leave, sequence: r.sequence)
                r.current = state
                r.change?(state, input == .tap)
            }
        }
    }
}
