import Foundation
import SystemConfiguration

// Serialized transactions ensure no taps are interleaved, even during user switches.
final class KeyboardService: NSObject, NSXPCListenerDelegate {
    private let lock = NSLock()
    private var owner: ObjectIdentifier?

    private func write(_ frames: [UInt64]) -> Int32 {
        var result: Int32 = 0
        for var frame in frames {
            if sysctlbyname("kern.unixnu_vhid", nil, nil, &frame, 8) != 0 {
                result = errno
                if frames != Stroke.clear { break }
            }
        }
        return result
    }
    func reset(_ id: ObjectIdentifier? = nil) {
        lock.lock(); defer { lock.unlock() }
        if id == nil || owner == id {
            _ = write(Stroke.clear)
            owner = nil
        }
    }
    func submit(_ stroke: Stroke, from client: KeyboardClient) -> Int32 {
        guard let frames = stroke.reports else { return EINVAL }
        lock.lock(); defer { lock.unlock() }
        let id = ObjectIdentifier(client)
        if stroke.key == 0 {
            guard owner == id else { return 0 }
            owner = nil
            return write(Stroke.clear)
        }
        guard let connection = client.connection, consoleUser(connection),
              readStatus("kern.unixnu_keyboard_cover") == 0 else {
            if owner == id { _ = write(Stroke.clear); owner = nil }
            return EPERM
        }
        if let other = owner, other != id { _ = write(Stroke.clear) }
        owner = id
        let status = write(frames)
        if status != 0 { _ = write(Stroke.clear) }
        return status
    }
    private func consoleUser(_ connection: NSXPCConnection) -> Bool {
        var uid: uid_t = 0
        guard SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil else { return false }
        return uid != 0 && connection.effectiveUserIdentifier == uid
    }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard consoleUser(c) else { return false }
        let client = KeyboardClient(service: self, connection: c)
        let id = ObjectIdentifier(client)
        c.exportedInterface = NSXPCInterface(with: KeyboardHID.self)
        c.exportedObject = client
        c.invalidationHandler = { [weak self] in self?.reset(id) }
        c.interruptionHandler = { [weak self] in self?.reset(id) }
        c.resume()
        return true
    }
}
final class KeyboardClient: NSObject, KeyboardHID {
    let service: KeyboardService
    weak var connection: NSXPCConnection?
    init(service: KeyboardService, connection: NSXPCConnection) {
        self.service = service
        self.connection = connection
    }
    func tap(_ key: UInt32, modifiers: UInt32, reply: @escaping (Int32) -> Void) {
        reply(service.submit(Stroke(key, modifiers), from: self))
    }
}

@main enum DriverMain {
    static func main() {
        let service = KeyboardService()
        service.reset()
        let listener = NSXPCListener(machServiceName: serviceName)
        // Generated from the matching signed UI executable in this same addon.
        listener.setConnectionCodeSigningRequirement(clientRequirement)
        listener.delegate = service
        listener.resume()
        withExtendedLifetime((listener, service)) { dispatchMain() }
    }
}
