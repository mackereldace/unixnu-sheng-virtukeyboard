import AppKit
import ApplicationServices

// Keep all synchronous cross-process AX calls off the panel's input thread.
// NSEvent, the observer run-loop source, and display decisions stay on main.
final class FocusMonitor {
    private let queue = DispatchQueue(label: "org.unixnu.tablet-keyboard.ax", qos: .userInitiated)
    private lazy var accessWork = FocusWork<(Bool, Bool)>(queue: queue)
    private lazy var setupWork = FocusWork<FocusEndpoint>(queue: queue)
    private lazy var readWork = FocusWork<FocusReply>(queue: queue)
    private var endpoint: FocusEndpoint?
    private var pid: pid_t = 0
    private var last: AXUIElement?
    private var identity: UInt64 = 0
    private var pending: DispatchWorkItem?
    private var pendingRetry = false
    private var pendingInteraction = false
    private var pendingPoint: CGPoint?
    private var readAgain = false
    private var generation: UInt64 = 0
    private var mouse: Any?
    private(set) var needsAccess = false
    private var access = FocusAccess()
    var needsRecovery: Bool { needsAccess || endpoint?.observer == nil || mouse == nil }
    var changed: ((CoverFocus, UInt64, Bool) -> Void)?
    var wantsReopen: (() -> Bool)?

    func cancelPendingInput() {
        generation &+= 1
        pending?.cancel()
        pending = nil
        pendingInteraction = false
        pendingPoint = nil
        readAgain = false
        readWork.cancel()
    }
    func stop() {
        cancelPendingInput()
        accessWork.cancel()
        setupWork.cancel()
        needsAccess = false
        if let mouse { NSEvent.removeMonitor(mouse) }
        mouse = nil
        if let observer = endpoint?.observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        endpoint = nil
        pid = 0
        last = nil
    }
    private func denied() {
        stop()
        needsAccess = true
        changed?(.unknown, 0, false)
    }
    private var foregroundMatches: Bool {
        pid > 0 && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    func refresh(rebuild: Bool = false) {
        guard let id = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            stop()
            changed?(.inactive, 0, false)
            return
        }
        guard id != getpid() else { return }
        if pid != id { stop(); pid = id }
        accessWork.start({
            let ax = AXIsProcessTrusted()
            return (ax, ax && CGPreflightListenEventAccess())
        }, deliver: { [weak self] permissions in
            guard let self, self.pid == id, self.foregroundMatches else { return }
            let changed = self.access.changed(ax: permissions.0, listen: permissions.1)
            guard permissions.0 else { self.denied(); return }
            // The listen-event preflight is advisory. AX can still function
            // when a particular target or the optional pointer monitor is denied.
            if changed || rebuild || self.needsRecovery {
                self.connect(id)
            } else {
                self.schedule()
            }
        })
    }
    private func connect(_ id: pid_t) {
        let old = last
        stop()
        pid = id
        last = old
        setupWork.start({ FocusEndpoint(id: id) }, deliver: { [weak self] target in
            guard let self, self.pid == id, self.foregroundMatches else { return }
            if target.denied { self.denied(); return }
            self.endpoint = target
            target.notify = { [weak self, weak target] caret in
                guard let self, let target, self.endpoint === target else { return }
                if caret && self.wantsReopen?() != true { return }
                self.schedule(interaction: caret)
            }
            if let observer = target.observer {
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
            self.mouse = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .directTouch]) { [weak self, weak target] event in
                guard let self, let target, self.endpoint === target else { return }
                if event.type == .directTouch {
                    self.schedule(interaction: self.wantsReopen?() == true)
                } else if let point = event.cgEvent?.location {
                    self.schedule(interaction: true, point: point)
                }
            }
            self.schedule()
        })
    }

    // One read in flight, one merged request behind it. A burst cannot
    // postpone its own deadline. A fresh event supersedes a delayed retry.
    private func schedule(interaction: Bool = false, point: CGPoint? = nil, retry: Bool = false) {
        guard endpoint != nil else { return }
        pendingInteraction = pendingInteraction || interaction
        if let point { pendingPoint = point }
        if readWork.busy { readAgain = true; return }
        if pending != nil && (!pendingRetry || retry) { return }
        pendingRetry = retry
        pending?.cancel()
        generation &+= 1
        let expected = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == expected else { return }
            self.pending = nil
            let intent = self.pendingInteraction
            let hit = self.pendingPoint
            self.pendingInteraction = false
            self.pendingPoint = nil
            guard let target = self.endpoint, self.foregroundMatches else { return }
            self.readWork.start({
                target.query(interaction: intent, point: hit)
            }, deliver: { [weak self] response in
                guard let self, self.endpoint === target, self.foregroundMatches else { return }
                if response.denied { self.denied(); return }
                let again = self.readAgain
                self.readAgain = false
                if response.state == .unknown && !retry {
                    self.schedule(interaction: intent, point: self.pendingPoint ?? hit, retry: !again)
                    return
                }
                if let element = response.element, response.state == .editing {
                    if self.last == nil || !CFEqual(self.last!, element) { self.identity &+= 1 }
                    self.last = element
                } else if response.state == .inactive { self.last = nil }
                self.changed?(response.state, self.identity << 1, response.interaction)
                if again { self.schedule() }
            })
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (retry ? 0.032 : 0.008), execute: work)
    }
}

private struct FocusReply {
    let state: CoverFocus
    var element: AXUIElement?
    var interaction = false
    var denied = false
}

private final class FocusEndpoint {
    let app: AXUIElement
    private(set) var observer: AXObserver?
    private(set) var denied = false
    // Set and called only on the main run loop while the observer is installed.
    var notify: ((Bool) -> Void)?
    init(id: pid_t) {
        dispatchPrecondition(condition: .notOnQueue(.main))
        app = AXUIElementCreateApplication(id)
        AXUIElementSetMessagingTimeout(app, 0.035)
        var next: AXObserver?
        let result = AXObserverCreate(id, { obs, _, name, ptr in
            guard let ptr else { return }
            let endpoint = Unmanaged<FocusEndpoint>.fromOpaque(ptr).takeUnretainedValue()
            guard endpoint.observer === obs else { return }
            endpoint.notify?(name as String == kAXSelectedTextChangedNotification)
        }, &next)
        guard result == .success, let next else { denied = result == .apiDisabled; return }
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
                     kAXSelectedTextChangedNotification, kAXWindowMiniaturizedNotification] {
            let status = AXObserverAddNotification(next, app, name as CFString, ptr)
            if status == .success { observer = next }
            if status == .apiDisabled { denied = true; return }
            // Do not wait through four consecutive timeouts from the same app.
            if status == .cannotComplete { break }
        }
    }

    func query(interaction: Bool, point: CGPoint?) -> FocusReply {
        dispatchPrecondition(condition: .notOnQueue(.main))
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &raw)
        guard status == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            let ended = status == .noValue || status == .invalidUIElement
            return FocusReply(state: ended ? .inactive : .unknown, denied: status == .apiDisabled)
        }
        let element = raw as! AXUIElement
        var state = classification(element)
        var explicit = interaction
        if let point, state == .editing {
            var hit: AXUIElement?
            let rc = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
            if rc == .success, let hit {
                if !CFEqual(hit, element) {
                    let role = classification(hit)
                    if role == .inactive { state = .inactive }
                    explicit = role == .editing
                }
            } else { explicit = false }
        }
        return FocusReply(state: state, element: element, interaction: explicit)
    }


    private func classification(_ element: AXUIElement) -> CoverFocus {
        AXUIElementSetMessagingTimeout(element, 0.035)
        let keys = [kAXRoleAttribute, kAXEnabledAttribute, "AXEditable", kAXSubroleAttribute,
                    "AXEditableAncestor", "AXHighestEditableAncestor"]
        var result: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &result)
        guard status == .success, let values = result as? [Any], values.count == keys.count else {
            // Some clients implement only single-attribute lookups.
            guard status == .notImplemented || status == .attributeUnsupported else { return .unknown }
            func attribute(_ name: String) -> CFTypeRef? {
                var v: CFTypeRef?
                return AXUIElementCopyAttributeValue(element, name as CFString, &v) == .success ? v : nil
            }
            return classifyEditor(role: attribute(kAXRoleAttribute) as? String,
                                  subrole: attribute(kAXSubroleAttribute) as? String,
                                  enabled: attribute(kAXEnabledAttribute) as? Bool,
                                  editable: attribute("AXEditable") as? Bool,
                                  ancestor: attribute("AXEditableAncestor") != nil)
        }
        let ancestor = values.suffix(2).contains { CFGetTypeID($0 as CFTypeRef) == AXUIElementGetTypeID() }
        return classifyEditor(role: values[0] as? String, subrole: values[3] as? String,
                              enabled: values[1] as? Bool, editable: values[2] as? Bool, ancestor: ancestor)
    }

}
