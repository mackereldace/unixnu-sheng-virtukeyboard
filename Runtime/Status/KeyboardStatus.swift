// SPDX-License-Identifier: BSD-2-Clause-Patent
import Foundation
import IOKit

/// Attachment is independent of lid angle, text focus, and the virtual HID.
public enum KeyboardCoverState: String, Codable, Sendable {
    case attached, detached, unknown
    public var isAttached: Bool? {
        switch self {
        case .attached: return true
        case .detached: return false
        case .unknown: return nil
        }
    }
}

/// Read-only hardware status. A registered virtual keyboard can have a hidden panel.
/// Caps Lock is sampled on refresh and device changes; it is not a key event stream.
public struct KeyboardStatus: Equatable, Sendable {
    public let cover: KeyboardCoverState
    public let virtualKeyboardRegistered: Bool?
    public let capsLock: Bool?

    public static func current() -> KeyboardStatus { KeyboardSample.read().status }

    /// Use this for a cheap LED refresh after a Caps Lock action.
    public static func readCapsLock() -> Bool? {
        switch readInt("kern.unixnu_vhid_leds") {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }
}

private func readInt(_ name: String) -> Int32? {
    var value: Int32 = 0
    var count = MemoryLayout<Int32>.size
    guard sysctlbyname(name, &value, &count, nil, 0) == 0,
          count == MemoryLayout<Int32>.size else { return nil }
    return value
}

enum KeyboardRegistry {
    static let cover = "ShengKeyboardCover"
    static let keyboard = "ShengVirtualKeyboard"

    static func registered(_ name: String) -> Bool? {
        var iterator: io_iterator_t = 0
        guard let match = IOServiceMatching(name),
              IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == KERN_SUCCESS else {
            return nil
        }
        // IOServiceGetMatchingServices also succeeds with IO_OBJECT_NULL
        // when the registry has no matches. That is a definite absence.
        guard iterator != 0 else { return false }
        defer { IOObjectRelease(iterator) }
        let item = IOIteratorNext(iterator)
        guard item != 0 else { return IOIteratorIsValid(iterator) != 0 ? false : nil }
        IOObjectRelease(item)
        return true
    }
}

struct KeyboardSample {
    let rawCover: Int32?
    let coverLive: Bool?
    let keyboardLive: Bool?
    let led: Bool?

    static func read() -> Self {
        let raw = readInt("kern.unixnu_keyboard_cover")
        let cover = KeyboardRegistry.registered(KeyboardRegistry.cover)
        let keyboard = KeyboardRegistry.registered(KeyboardRegistry.keyboard)
        return Self(rawCover: raw, coverLive: cover, keyboardLive: keyboard,
                    led: keyboard == true ? KeyboardStatus.readCapsLock() : nil)
    }

    var status: KeyboardStatus {
        let cover: KeyboardCoverState
        // A new registration can precede the sysctl update. Never show the
        // panel on a missing interface or while a live physical cover exists.
        switch (rawCover, coverLive) {
        case (1, _), (0, true): cover = .attached
        case (0, false): cover = .detached
        default: cover = .unknown
        }
        return KeyboardStatus(cover: cover, virtualKeyboardRegistered: keyboardLive,
                              capsLock: keyboardLive == true ? led : nil)
    }

    var needsResample: Bool {
        (rawCover == 1 && coverLive == false) || (rawCover == 0 && coverLive == true)
    }
}

// Remove registrations on the same queue that delivers notifications. An opaque
// number, never a borrowed Swift object address, crosses the C callback boundary.
final class KeyboardObservation {
    private var cleanup: (@MainActor () -> Void)?
    init(_ cleanup: @escaping @MainActor () -> Void) { self.cleanup = cleanup }
    @MainActor func cancel() {
        let action = cleanup
        cleanup = nil
        action?()
    }
    deinit {
        if let action = cleanup { DispatchQueue.main.async { action() } }
    }
}

@MainActor private enum KeyboardEvents {
    static var next: UInt = 0
    static var receivers: [UInt: @MainActor () -> Void] = [:]
    static func drain(_ iterator: io_iterator_t) {
        while case let item = IOIteratorNext(iterator), item != 0 { IOObjectRelease(item) }
    }
    static func connect(_ notify: @escaping @MainActor () -> Void) -> KeyboardObservation? {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        IONotificationPortSetDispatchQueue(port, .main)
        next += 1
        let id = next
        receivers[id] = notify
        var subscriptions = [io_iterator_t]()
        let token = KeyboardObservation {
            receivers[id] = nil
            subscriptions.forEach { IOObjectRelease($0) }
            IONotificationPortDestroy(port)
        }
        for device in [KeyboardRegistry.cover, KeyboardRegistry.keyboard] {
            for kind in [kIOPublishNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                guard let match = IOServiceMatching(device) else { token.cancel(); return nil }
                let result = IOServiceAddMatchingNotification(port, kind, match, { context, iterator in
                    let id = UInt(bitPattern: context)
                    MainActor.assumeIsolated {
                        guard let callback = KeyboardEvents.receivers[id] else { return }
                        KeyboardEvents.drain(iterator)
                        callback()
                    }
                }, UnsafeMutableRawPointer(bitPattern: id), &iterator)
                guard result == KERN_SUCCESS, iterator != 0 else { token.cancel(); return nil }
                subscriptions.append(iterator)
                drain(iterator)
            }
        }
        return token
    }
}

/// Start and stop on the main actor. Retain the monitor for the lifetime of
/// the subscription. Neither an input-monitoring nor a focus API is used.
@MainActor public final class KeyboardStatusMonitor {
    public var onChange: ((KeyboardStatus) -> Void)?
    public private(set) var latest: KeyboardStatus?
    public var isObserving: Bool { observation != nil }
    private let read: () -> KeyboardSample
    private let subscribe: (@escaping @MainActor () -> Void) -> KeyboardObservation?
    private var observation: KeyboardObservation?
    private var active = false
    private var epoch: UInt = 0
    private var revision: UInt = 0
    private var delayed: DispatchWorkItem?

    public convenience init() { self.init(read: KeyboardSample.read, subscribe: KeyboardEvents.connect) }
    init(read: @escaping () -> KeyboardSample,
         subscribe: @escaping (@escaping @MainActor () -> Void) -> KeyboardObservation?) {
        self.read = read
        self.subscribe = subscribe
    }

    /// Delivers an initial sample even if the OS refuses a subscription.
    /// Returns true only if both devices have publish and terminate observers.
    @discardableResult public func start() -> Bool {
        if isObserving { return true }
        active = true
        epoch &+= 1
        let current = epoch
        observation = subscribe { [weak self] in
            guard let self, self.active, self.epoch == current else { return }
            self.update(force: false)
        }
        refresh()
        return isObserving
    }

    /// Deliver a snapshot after wake/unlock or when explicit LED state is needed.
    public func refresh() {
        guard active else { return }
        update(force: true)
    }
    public func stop() {
        active = false
        epoch &+= 1
        revision &+= 1
        delayed?.cancel()
        delayed = nil
        observation?.cancel()
        observation = nil
        latest = nil
    }

    private func update(force: Bool, attempt: Int = 0) {
        revision &+= 1
        let current = revision
        delayed?.cancel()
        delayed = nil
        let sample = read()
        let value = sample.status
        let emit = force || value != latest
        latest = value
        // The driver may publish before updating its exported flag. Two
        // bounded rechecks cover that race without a permanent poll timer.
        if sample.needsResample && attempt < 2 {
            let job = DispatchWorkItem { [weak self] in
                guard let self, self.active, self.revision == current else { return }
                self.update(force: false, attempt: attempt + 1)
            }
            delayed = job
            DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.035 : 0.12), execute: job)
        }
        if emit { onChange?(value) }
    }
}
