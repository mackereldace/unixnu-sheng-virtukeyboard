import Foundation

// All mutable scheduling state belongs to the main queue. An operation already
// inside another application's AX server may finish late. Never deliver an old
// response after focus, session, or permission changes.
final class FocusWork<Value> {
    private let queue: DispatchQueue
    private var version: UInt64 = 0
    private var pending: DispatchWorkItem?
    var busy: Bool { pending != nil }

    init(queue: DispatchQueue) { self.queue = queue }
    func cancel() {
        dispatchPrecondition(condition: .onQueue(.main))
        version &+= 1
        pending?.cancel()
        pending = nil
    }
    func start(_ operation: @escaping () -> Value, deliver: @escaping (Value) -> Void) {
        cancel()
        let number = version
        let job = DispatchWorkItem { [weak self] in
            let value = autoreleasepool(invoking: operation)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.version == number else { return }
                self.pending = nil
                deliver(value)
            }
        }
        pending = job
        queue.async(execute: job)
    }
}
