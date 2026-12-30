import XCTest
@testable import UniXNUKeyboardStatus

final class KeyboardStatusTests: XCTestCase {
    func testSuccessfulEmptyRegistryIsNotAnError() {
        XCTAssertEqual(KeyboardRegistry.registered("UniXNUStatusTestNeverRegisteredService"), false)
    }

    func testSnapshotTruthTable() {
        let flags: [Bool?] = [true, false, nil]
        let raw: [Int32?] = [0, 1, -1, 2, nil]
        for flag in raw {
            for physical in flags {
                for virtual in flags {
                    for led in flags {
                        let input = KeyboardSample(rawCover: flag, coverLive: physical,
                                                   keyboardLive: virtual, led: led)
                        let value = input.status
                        let expected: KeyboardCoverState
                        if flag == 1 { expected = .attached }
                        else if flag == 0, let physical { expected = physical ? .attached : .detached }
                        else { expected = .unknown }
                        XCTAssertEqual(value.cover, expected)
                        XCTAssertEqual(value.virtualKeyboardRegistered, virtual)
                        XCTAssertEqual(value.capsLock, virtual == true ? led : nil)
                        XCTAssertEqual(input.needsResample,
                            flag == 0 && physical == true || flag == 1 && physical == false)
                    }
                }
            }
        }
    }

    func testVisibilityIsSeparateFromRegistration() {
        var policy = CoverPolicy()
        XCTAssertNil(KeyboardCoverState.unknown.isAttached)
        policy.setAttached(KeyboardCoverState.detached.isAttached, autoFocus: true)
        XCTAssertEqual(policy.display, .handle)
        policy.setFocus(.editing, identity: 42)
        XCTAssertEqual(policy.display, .keyboard)
        policy.close()
        policy.setFocus(.editing, identity: 42)
        XCTAssertEqual(policy.display, .handle)
        policy.setFocus(.editing, identity: 42, interaction: true)
        XCTAssertEqual(policy.display, .keyboard)
        policy.setFocus(.inactive, identity: 0)
        XCTAssertEqual(policy.display, .handle)
        policy.open()
        policy.setFocus(.inactive, identity: 0)
        XCTAssertTrue(policy.manual)
        XCTAssertEqual(policy.display, .keyboard)
        policy.setAttached(nil, autoFocus: false)
        XCTAssertFalse(policy.manual)
        XCTAssertEqual(policy.display, .hidden)
        policy.setAttached(true, autoFocus: false)
        policy.open()
        XCTAssertEqual(policy.display, .hidden)
        policy.setAttached(false, autoFocus: false)
        XCTAssertEqual(policy.display, .keyboard)
        policy.setActive(false)
        XCTAssertEqual(policy.display, .hidden)
    }

    @MainActor func testStartStopAndOldNotification() async {
        var signals = [@MainActor () -> Void]()
        var closed = 0
        var reads = 0
        var attached = true
        var output = [KeyboardCoverState]()
        let monitor = KeyboardStatusMonitor(read: {
            reads += 1
            return KeyboardSample(rawCover: attached ? 1 : 0, coverLive: attached,
                                  keyboardLive: true, led: false)
        }, subscribe: { signal in
            signals.append(signal)
            return KeyboardObservation { closed += 1 }
        })
        monitor.onChange = { output.append($0.cover) }
        XCTAssertTrue(monitor.start())
        XCTAssertTrue(monitor.start())
        XCTAssertEqual(signals.count, 1)
        XCTAssertEqual(reads, 1)
        signals[0]()
        XCTAssertEqual(output, [.attached])
        attached = false
        signals[0]()
        monitor.refresh()
        XCTAssertEqual(output, [.attached, .detached, .detached])
        monitor.stop()
        monitor.stop()
        monitor.refresh()
        XCTAssertNil(monitor.latest)
        XCTAssertEqual(closed, 1)
        attached = true
        XCTAssertTrue(monitor.start())
        let before = reads
        signals[0]()
        XCTAssertEqual(reads, before)
        signals[1]()
        XCTAssertEqual(reads, before + 1)
        monitor.stop()
        XCTAssertEqual(closed, 2)
    }

    @MainActor func testFailureStillReturnsSnapshot() async {
        var samples = [KeyboardCoverState]()
        let monitor = KeyboardStatusMonitor(read: {
            KeyboardSample(rawCover: nil, coverLive: false, keyboardLive: false, led: nil)
        }, subscribe: { _ in nil })
        monitor.onChange = { samples.append($0.cover) }
        XCTAssertFalse(monitor.start())
        XCTAssertFalse(monitor.isObserving)
        monitor.refresh()
        XCTAssertEqual(samples, [.unknown, .unknown])
        monitor.stop()
    }

    @MainActor func testTerminationRaceAndBoundedRetry() async throws {
        var calls = 0
        var raw: Int32 = 1
        var events = [KeyboardCoverState]()
        let monitor = KeyboardStatusMonitor(read: {
            calls += 1
            return KeyboardSample(rawCover: raw, coverLive: false, keyboardLive: true, led: nil)
        }, subscribe: { _ in KeyboardObservation {} })
        monitor.onChange = { events.append($0.cover) }
        monitor.start()
        raw = 0
        try await Task.sleep(nanoseconds: 110_000_000)
        XCTAssertEqual(events, [.attached, .detached])
        XCTAssertEqual(calls, 2)
        raw = 1
        monitor.refresh()
        try await Task.sleep(nanoseconds: 330_000_000)
        XCTAssertEqual(calls, 5)
        XCTAssertEqual(events, [.attached, .detached, .attached])
        monitor.refresh()
        monitor.stop()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(calls, 6)
    }

    @MainActor func testQuickReattachCancelsOldRead() async throws {
        var live = false
        var calls = 0
        var signal: (@MainActor () -> Void)?
        let monitor = KeyboardStatusMonitor(read: {
            calls += 1
            return KeyboardSample(rawCover: 1, coverLive: live, keyboardLive: true, led: nil)
        }, subscribe: { callback in signal = callback; return KeyboardObservation {} })
        var count = 0
        monitor.onChange = { _ in count += 1 }
        monitor.start()
        live = true
        signal?()
        try await Task.sleep(nanoseconds: 90_000_000)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(monitor.latest?.cover, .attached)
        monitor.stop()
    }

    @MainActor func testRealReadOnlyObserverLifecycle() async {
        let monitor = KeyboardStatusMonitor()
        for _ in 0..<3 {
            _ = monitor.start() // permissions are host-dependent
            XCTAssertNotNil(monitor.latest)
            monitor.stop()
            XCTAssertNil(monitor.latest)
            XCTAssertFalse(monitor.isObserving)
        }
    }
}
