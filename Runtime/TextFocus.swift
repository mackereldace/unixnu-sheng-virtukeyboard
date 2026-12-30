// An opt-in AppKit client can compile this file without the HID protocol.
// Clients send state transitions only. No text, positions or element identifiers.
import AppKit

let textFocusServiceName = "org.unixnu.tablet-keyboard.focus"
@objc(UXTabletTextFocus) protocol TabletFocusInput {
    func report(_ event: Int32)
}

enum TextFocusEvent: Int32 {
    case leave = 0, enter = 1, tap = 2
}

// Call from the application's main thread. Pass the editor itself to update()
// for a custom control. Default AppKit tracking uses the app's OWN responder.
public final class UniXNUTextFocus: NSObject, NSGestureRecognizerDelegate {
    private var connection: NSXPCConnection?
    private weak var lastEditor: AnyObject?
    private var lastEditing: Bool?
    private weak var observedView: NSView?
    private weak var tap: NSClickGestureRecognizer?
    private var installed = false

    private let connect: () -> NSXPCConnection
    public override init() {
        connect = { NSXPCConnection(machServiceName: textFocusServiceName) }
        super.init()
    }
    init(connect: @escaping () -> NSXPCConnection) {
        self.connect = connect
        super.init()
    }
    deinit {
        NotificationCenter.default.removeObserver(self)
        if let tap { observedView?.removeGestureRecognizer(tap) }
        connection?.invalidate()
    }

    // An editor losing focus must explicitly send nil, even when its storage
    // has already been released. The same editor can be tapped to reopen it.
    public func update(editor: AnyObject?, tapped: Bool = false) {
        precondition(Thread.isMainThread)
        let editing = editor != nil
        guard lastEditing != editing || (editing && (tapped || editor !== lastEditor)) else { return }
        lastEditing = editing
        lastEditor = editor
        if connection == nil {
            let c = connect()
            c.remoteObjectInterface = NSXPCInterface(with: TabletFocusInput.self)
            let reset: () -> Void = { [weak self, weak c] in
                DispatchQueue.main.async {
                    guard let self, let c, self.connection === c else { return }
                    self.connection = nil
                    self.lastEditing = nil
                    c.invalidate()
                }
            }
            c.interruptionHandler = reset
            c.invalidationHandler = reset
            connection = c
            c.resume()
        }
        let event: TextFocusEvent = !editing ? .leave : (tapped ? .tap : .enter)
        let sink = connection?.remoteObjectProxyWithErrorHandler { _ in } as? TabletFocusInput
        sink?.report(event.rawValue)
    }

    public func start() {
        guard !installed else { return }
        installed = true
        for name in [NSApplication.didUpdateNotification, NSApplication.didBecomeActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSControl.textDidBeginEditingNotification, NSControl.textDidEndEditingNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(rescan),
                                                   name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(deactivated),
            name: NSApplication.didResignActiveNotification, object: nil)
        rescan()
    }

    @objc private func deactivated() {
        update(editor: nil)
        lastEditing = nil
    }

    private func currentEditor() -> NSView? {
        guard NSApp.isActive, let text = NSApp.keyWindow?.firstResponder as? NSTextView,
              text.isEditable else { return nil }
        if text.isFieldEditor, let owner = text.delegate as? NSView { return owner }
        return text
    }

    @objc private func rescan() {
        guard NSApp.isActive else { return }
        let view = NSApp.keyWindow?.contentView
        if view !== observedView {
            if let tap { observedView?.removeGestureRecognizer(tap) }
            observedView = view
            if let view {
                let gesture = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
                gesture.allowedTouchTypes = [.direct]
                gesture.delaysPrimaryMouseButtonEvents = false
                gesture.delegate = self
                view.addGestureRecognizer(gesture)
                tap = gesture
            }
        }
        update(editor: currentEditor())
    }

    public func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                  shouldRecognizeSimultaneouslyWith otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        true
    }

    @objc private func clicked(_ sender: NSClickGestureRecognizer) {
        guard sender.state == .ended, let view = sender.view else { return }
        let point = sender.location(in: view)
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view, self.observedView === view, NSApp.isActive else { return }
            guard let editor = self.currentEditor() else { self.update(editor: nil); return }
            if editor.bounds.contains(editor.convert(point, from: view)) {
                self.update(editor: editor, tapped: true)
            } else {
                self.update(editor: editor)
            }
        }
    }
}
