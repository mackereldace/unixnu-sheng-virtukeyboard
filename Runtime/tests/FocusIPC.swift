import AppKit

// Host only. The temporary embedded XPC service uses the production receiver
// with a synthetic foreground PID. It does not inspect the user's applications.
let probeRoot = URL(fileURLWithPath: fixtureDirectory)
func marker(_ name: String) -> URL { probeRoot.appendingPathComponent(name) }
func writeMarker(_ name: String, _ message: String) {
    try! message.write(to: marker(name), atomically: true, encoding: .utf8)
}
func readMarker(_ name: String) -> String? {
    try? String(contentsOf: marker(name), encoding: .utf8)
}

#if FOCUS_SERVICE
@main enum Server {
    static func main() {
        let r = FocusReceiver(listener: .service())
        var policy = CoverPolicy()
        policy.setAttached(false, autoFocus: true)
        var n = 0
        r.foreground = { readMarker("front").flatMap(Int32.init) }
        r.change = { snapshot, intent in
            n += 1
            if let s = snapshot {
                policy.setFocus(s.editing ? .editing : .inactive, identity: s.sequence, interaction: intent)
                let description = "\(s.pid) \(s.editing) \(intent) \(s.sequence) \(policy.display)"
                if n == 1 { policy.close() }
                writeMarker("result-\(n)",description)
            } else {
                writeMarker("result-\(n)","invalidated")
            }
        }
        writeMarker("child","\(getpid())")
        withExtendedLifetime(r) { r.start(); dispatchMain() }
    }
}
#else
@main enum Client {
    static func main() {
        let pid = getpid()
        let service = "org.unixnu.test.focus-service"
        var active: NSXPCConnection?
        let reporter = UniXNUTextFocus {
            let c = NSXPCConnection(serviceName: service)
            active = c
            return c
        }
        let editor = NSObject(), next = NSObject()
        func expect(_ number: Int, _ value: String) {
            let end = Date().addingTimeInterval(4)
            let path = "result-\(number)"
            while Date() < end && readMarker(path) == nil {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            guard let received = readMarker(path), received == value else {
                print("FAIL event", number, readMarker(path) ?? "missing", "expected", value)
                exit(1)
            }
        }
        writeMarker("front","\(pid)")
        reporter.update(editor: editor)
        expect(1, "\(pid) true false 1 keyboard")
        guard let remote = readMarker("child").flatMap(Int32.init), remote != pid else { exit(2) }
        reporter.update(editor: editor) // Duplicate app updates must be suppressed.
        let proxy = active!.remoteObjectProxy as! TabletFocusInput
        proxy.report(999) // Not part of the protocol.
        reporter.update(editor: editor, tapped: true)
        expect(2, "\(pid) true true 1 keyboard")
        reporter.update(editor: nil)
        expect(3, "\(pid) false false 2 handle")
        reporter.update(editor: next)
        expect(4, "\(pid) true false 3 keyboard")
        writeMarker("front","\(remote)")
        // A synchronous proxy waits for dispatch on the service. The service
        // checks foreground again on the UI thread before applying the event.
        (active!.synchronousRemoteObjectProxyWithErrorHandler { _ in exit(3) } as! TabletFocusInput).report(0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        writeMarker("front","\(pid)")
        reporter.update(editor: next, tapped: true)
        expect(5, "\(pid) true true 3 keyboard")
        active?.invalidate()
        expect(6, "invalidated")
        print("PASS separate processes: enter, duplicate, invalid, same editor tapped, blur, new editor, background, disconnect")
        withExtendedLifetime(reporter) {}
    }
}
#endif
