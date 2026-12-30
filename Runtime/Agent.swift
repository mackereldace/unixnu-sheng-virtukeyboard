import AppKit
import ApplicationServices
import SwiftUI

final class InputPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor final class TabletKeyboard: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = VirtualKeyboardModel()
    private let presentation = PanelPresentation()
    private var aboveCandidates = true
    private let levelKey = "TabletKeyboardAboveCandidates"
    private let cover = KeyboardStatusMonitor()
    private let focus = FocusMonitor()
    private let native = FocusReceiver()
    private var frontPID: pid_t?
    private var policy = CoverPolicy()
    private var panel: NSPanel?
    private var button: NSPanel?
    private var buttonNeedsAccess = false
    private var explainingAccess = false
    private var handle: DragHandleView?
    private var keySurface: KeySurface?
    private var focusRecovery: DispatchWorkItem?
    private var wasInSettings = false
    private var hostView: NSHostingView<VirtualKeyboardView>?
    private let originKey = "TabletKeyboardOrigin"
    private let sizeKey = "TabletKeyboardSize"
    private var connection: NSXPCConnection?
    private let preview = CommandLine.arguments.contains("--keyboard-preview")
    private var locked = false
    private var sleeping = false
    private var activeSession = true
    private var theme: KeyboardTheme {
        if let saved = UserDefaults.standard.string(forKey: "TabletKeyboardTheme"),
           let choice = KeyboardTheme(rawValue: saved) { return choice }
        return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        aboveCandidates = UserDefaults.standard.object(forKey: levelKey) as? Bool ?? true
        model.onKey = { [weak self] stroke in self?.send(stroke) }
        model.onHide = { [weak self] in self?.closeKeyboard() }
        if preview { showKeyboard(); return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.addObserver(self, selector: #selector(applicationChanged), name: name, object: nil)
        }
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(session(_:)), name: name, object: nil)
        }
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(session(_:)),
                name: Notification.Name(name), object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(redraw),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        focus.changed = { [weak self] state, id, interaction in
            self?.applyFocus(state, id, interaction)
        }
        focus.wantsReopen = { [weak self] in self?.policy.isDismissed ?? false }
        native.change = { [weak self] _, tapped in
            self?.refreshFocus(interaction: tapped)
        }
        native.foreground = { [weak self] in
            guard self?.policy.active == true else { return nil }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        native.start()
        cover.onChange = { [weak self] status in
            let attached = status.cover.isAttached
            guard let self else { return }
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let nativeReady = pid != nil && self.native.current?.pid == pid
            if attached != self.policy.attached {
                let automatic = attached != false || nativeReady || AXIsProcessTrusted()
                self.policy.setAttached(attached, autoFocus: automatic)
            }
            if self.policy.enabled { self.refreshFocus() }
            else {
                self.focusRecovery?.cancel()
                self.wasInSettings = false
                self.frontPID = nil
                self.focus.stop()
            }
            self.redraw()
        }
        if !cover.start() {
            NSLog("Tablet keyboard status notifications unavailable. Using explicit refreshes.")
        }
    }
    @objc private func applicationChanged() {
        if !cover.isObserving { cover.refresh() }
        guard policy.enabled else { return }
        syncCaps()
        refreshFocus()
    }
    private func applyFocus(_ state: CoverFocus, _ id: UInt64, _ interaction: Bool) {
        let before = policy.display
        if state == .inactive && policy.manual { keySurface?.cancelAll() }
        policy.setFocus(state, identity: id, interaction: interaction)
        if policy.display != before || (policy.display == .handle && buttonNeedsAccess != focus.needsAccess) {
            redraw()
        }
    }
    private func refreshFocus(interaction: Bool = false, rebuild: Bool = false) {
        guard policy.enabled, !explainingAccess else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let pid = front?.processIdentifier
        if pid == getpid() { return }
        let inSettings = front?.bundleIdentifier == "com.apple.systempreferences"
        let returned = wasInSettings && !inSettings
        wasInSettings = inSettings
        if returned { schedulePermissionCheck() }
        if frontPID != nil && frontPID != pid {
            focus.stop()
            applyFocus(.inactive, 0, false)
        }
        frontPID = pid
        native.select(pid)
        if let current = native.current {
            focus.stop()
            // Odd IDs are local-app reports. AX identities are even.
            applyFocus(current.editing ? .editing : .inactive, (current.sequence << 1) | 1, interaction)
        } else {
            focus.refresh(rebuild: rebuild || returned)
        }
    }
    // One delayed preflight after leaving Settings handles late permission
    // propagation. No idle polling, no forced grant, no restart of the agent.
    private func schedulePermissionCheck() {
        focusRecovery?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.policy.enabled, !self.wasInSettings,
                  self.native.current == nil else { return }
            self.refreshFocus(rebuild: self.focus.needsRecovery)
        }
        focusRecovery = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: item)
    }
    @objc private func session(_ note: Notification) {
        switch note.name {
        case NSWorkspace.sessionDidResignActiveNotification: activeSession = false
        case NSWorkspace.sessionDidBecomeActiveNotification: activeSession = true
        case NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification: sleeping = true
        case NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification: sleeping = false
        case Notification.Name("com.apple.screenIsLocked"): locked = true
        case Notification.Name("com.apple.screenIsUnlocked"): locked = false
        default: break
        }
        policy.setActive(activeSession && !locked && !sleeping)
        if policy.active {
            cover.refresh()
        } else {
            frontPID = nil
            focusRecovery?.cancel()
            wasInSettings = false
            native.select(nil)
            focus.stop()
            redraw()
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        cover.stop()
        focusRecovery?.cancel()
        keySurface?.cancelAll()
        focus.stop()
        connection?.invalidate()
    }
    private func syncCaps() {
        guard !preview else { return }
        let value = KeyboardStatus.readCapsLock()
            ?? NSEvent.modifierFlags.contains(.capsLock)
        if value != model.capsLocked { model.capsLocked = value }
    }
    private func send(_ stroke: Stroke) {
        guard !preview, stroke.key == 0 || (policy.display == .keyboard && panel?.isVisible == true) else { return }
        if connection == nil {
            if stroke.key == 0 { return }
            let c = NSXPCConnection(machServiceName: serviceName, options: .privileged)
            c.remoteObjectInterface = NSXPCInterface(with: KeyboardHID.self)
            c.invalidationHandler = { [weak self, weak c] in
                DispatchQueue.main.async {
                    if self?.connection === c { self?.connection = nil; self?.model.reset() }
                }
            }
            connection = c
            c.resume()
        }
        let proxy = connection?.remoteObjectProxyWithErrorHandler { [weak self] error in
            NSLog("Tablet keyboard service unavailable (%ld)", (error as NSError).code)
            DispatchQueue.main.async { self?.model.reset() }
        } as? KeyboardHID
        proxy?.tap(stroke.key, modifiers: stroke.modifiers) { [weak self] status in
            if status != 0 { NSLog("Tablet keyboard HID unavailable (%d)", status) }
            DispatchQueue.main.async {
                if status != 0 { self?.model.reset() }
                if stroke.key == 0x39 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self?.syncCaps() }
                }
            }
        }
    }
    private func makeView() -> VirtualKeyboardView {
        VirtualKeyboardView(model: model, presentation: presentation, theme: theme)
    }
    // Only the full keyboard opts into the elevated level. Never raise the
    // edge button or the permission UI, or request any special window rights.
    private var keyboardLevel: NSWindow.Level {
        aboveCandidates ? NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1) : .floating
    }
    @objc private func toggleLevel() {
        aboveCandidates.toggle()
        panel?.level = keyboardLevel
        if !preview { UserDefaults.standard.set(aboveCandidates, forKey: levelKey) }
    }
    @objc private func resizeFromMenu(_ sender: NSMenuItem) {
        guard let panel, let screen = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let width = sender.tag == 0 ? KeyboardGeometry.defaultWidth : panel.frame.width * (sender.tag > 0 ? 1.14 : 1 / 1.14)
        let newFrame = KeyboardGeometry.centeredSize(width, frame: panel.frame, screen: screen)
        panel.setFrame(newFrame, display: true, animate: false)
    }
    private func controls(at location: NSPoint) {
        guard let panel, let handle, panel.isVisible else { return }
        keySurface?.cancelAll()
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (tag, title) in [(-1, "缩小键盘"), (0, "恢复默认大小"), (1, "放大键盘")] {
            let item = menu.addItem(withTitle: title, action: #selector(resizeFromMenu(_:)), keyEquivalent: "")
            item.tag = tag
            item.target = self
        }
        menu.addItem(.separator())
        let level = menu.addItem(withTitle: "显示在候选窗上方", action: #selector(toggleLevel), keyEquivalent: "")
        level.target = self
        level.state = aboveCandidates ? .on : .off
        // The temporary menu must remain reachable even when the keyboard is raised.
        panel.level = .floating
        defer { panel.level = keyboardLevel }
        menu.popUp(positioning: nil, at: location, in: handle)
    }
    private func closeKeyboard() {
        if preview { NSApp.terminate(nil); return }
        focus.cancelPendingInput()
        policy.close()
        redraw()
    }
    @objc private func openKeyboard() {
        policy.open()
        redraw()
    }
    @objc private func changeTheme() {
        UserDefaults.standard.set(theme == .dark ? "light" : "dark", forKey: "TabletKeyboardTheme")
        hostView?.rootView = makeView()
    }
    // User-initiated only. Do not prompt at login, on detach or on app changes.
    private func explainAccess() {
        guard policy.enabled, !explainingAccess else { return }
        explainingAccess = true
        defer { explainingAccess = false; refreshFocus() }
        let alert = NSAlert()
        alert.messageText = "让键盘跟随输入焦点"
        alert.informativeText = """
        在“系统设置 → 隐私与安全性 → 辅助功能”中，允许“UniXNU 平板键盘”访问需要的应用。希望跨应用使用时，可选择所有应用。

        键盘只检查控件类型和编辑状态，不读取输入内容。完成后切回原应用即可。若找不到组件，点“显示组件”定位它。
        """
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "显示组件")
        alert.addButton(withTitle: "暂不开启")
        alert.window.level = .floating
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
               NSWorkspace.shared.open(url) { break }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                NSWorkspace.shared.open(url)
            }
        case .alertSecondButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        default: break
        }
    }
    private func showHandle() {
        guard let screen = NSScreen.main else { return }
        let needsAccess = focus.needsAccess
        let width: CGFloat = needsAccess ? 172 : 58
        if button == nil || buttonNeedsAccess != needsAccess {
            button?.orderOut(nil)
            buttonNeedsAccess = needsAccess
            let p = InputPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 42),
                styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.hidesOnDeactivate = false
            p.level = .floating
            p.isReleasedWhenClosed = false
            let view = HStack(spacing: 6) {
                if needsAccess {
                    Button(action: { [weak self] in self?.explainAccess() }) {
                        Text("启用焦点跟随").font(.system(size: 14, weight: .medium))
                            .frame(width: 108, height: 40)
                            .background(.regularMaterial, in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
                Button(action: { [weak self] in self?.openKeyboard() }) {
                    Image(systemName: "keyboard").font(.system(size: 21, weight: .medium))
                        .frame(width: 56, height: 40).background(.regularMaterial, in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityLabel("显示并保持键盘")
                    .help("手动展开后保持显示，按 × 恢复自动收放")
                    .contextMenu {
                        Button("重新检测焦点权限") { [weak self] in self?.refreshFocus(rebuild: true) }
                    }
            }
            p.contentView = NSHostingView(rootView: view)
            button = p
        }
        let frame = screen.visibleFrame
        button?.setFrameOrigin(NSPoint(x: frame.maxX - width - 16, y: frame.minY + 12))
        if button?.isVisible == false { button?.orderFrontRegardless() }
    }
    private func showKeyboard() {
        if panel == nil { makePanel() }
        guard let panel else { return }
        if !panel.isVisible {
            syncCaps()
            clampToScreen()
            panel.orderFrontRegardless()
        } else { clampToScreen() }
    }
    @objc private func redraw() {
        if policy.display != .handle { button?.orderOut(nil) }
        if policy.display != .keyboard && panel?.isVisible == true {
            handle?.cancelDrag()
            keySurface?.cancelAll()
            model.reset()
            send(.release)
            panel?.orderOut(nil)
        }
        switch policy.display {
        case .hidden: break
        case .handle: showHandle()
        case .keyboard: showKeyboard()
        }
    }
    private func makePanel() {
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let defaults = UserDefaults.standard
        let width = defaults.string(forKey: sizeKey).map { NSSizeFromString($0).width } ?? KeyboardGeometry.defaultWidth
        let origin = defaults.string(forKey: originKey).map { NSPointFromString($0) }
        let frame = KeyboardGeometry.fit(width: width, origin: origin, screen: screen)
        let layout = KeyboardGeometry(width: frame.width)
        let hosting = NSHostingView(rootView: makeView())
        hosting.sizingOptions = []
        hostView = hosting
        let p = InputPanel(contentRect: frame,
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = keyboardLevel
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.title = "UniXNU 键盘"
        p.contentView = hosting
        p.delegate = self
        panel = p

        // Install recognizers only after these views belong to the window.
        let keys = KeySurface(frame: layout.tray, model: model)
        let strip = DragHandleView(frame: layout.top)
        strip.panel = p
        strip.toggleTheme = { [weak self] in self?.changeTheme() }
        strip.showControls = { [weak self] point in self?.controls(at: point) }
        strip.onStart = { [weak self, weak keys] grip in
            keys?.suspended = true
            keys?.cancelAll()
            if grip != .move { self?.presentation.frozenWidth = self?.panel?.frame.width }
        }
        strip.onEnd = { [weak self, weak keys] in
            keys?.suspended = false
            if self?.presentation.frozenWidth != nil { self?.presentation.frozenWidth = nil }
        }
        hosting.addSubview(keys)
        hosting.addSubview(strip)
        keys.install()
        strip.install()
        keySurface = keys
        handle = strip
        updateSurfaces()
    }
    private func clampToScreen() {
        guard let panel, let vf = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let frame = KeyboardGeometry.fit(width: panel.frame.width, origin: panel.frame.origin, screen: vf)
        if panel.frame != frame { panel.setFrame(frame, display: true, animate: false) }
        updateSurfaces()
    }
    private func updateSurfaces() {
        guard let panel, let handle, let keySurface else { return }
        let layout = KeyboardGeometry(width: panel.frame.width)
        if handle.frame != layout.top {
            handle.frame = layout.top
            panel.invalidateCursorRects(for: handle)
        }
        if keySurface.frame != layout.tray {
            keySurface.cancelAll()
            keySurface.frame = layout.tray
        }
    }
    private var pendingFrameSave: DispatchWorkItem?
    private func saveFrameSoon() {
        guard !preview, let panel else { return }
        pendingFrameSave?.cancel()
        let frame = panel.frame
        let work = DispatchWorkItem { [originKey, sizeKey] in
            UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: originKey)
            UserDefaults.standard.set(NSStringFromSize(frame.size), forKey: sizeKey)
        }
        pendingFrameSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }
    func windowDidMove(_ note: Notification) { saveFrameSoon() }
    func windowDidResize(_ note: Notification) { updateSurfaces(); saveFrameSoon() }


}
@main enum AgentMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let keyboard = TabletKeyboard()
        app.setActivationPolicy(.accessory)
        app.delegate = keyboard
        withExtendedLifetime(keyboard) { app.run() }
    }
}
