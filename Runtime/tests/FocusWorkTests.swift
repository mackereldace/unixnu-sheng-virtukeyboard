import Foundation

@main enum FocusWorkTests {
    static func main() {
        var permission = FocusAccess()
        precondition(permission.changed(ax:false,listen:false))
        precondition(!permission.changed(ax:false,listen:false))
        precondition(permission.changed(ax:true,listen:false))
        precondition(permission.changed(ax:true,listen:true))
        precondition(!permission.changed(ax:true,listen:true))
        precondition(permission.changed(ax:false,listen:false))
        let queue=DispatchQueue(label:"org.unixnu.test.ax-latency")
        let work=FocusWork<Int>(queue:queue)
        var received=[Int]()
        final class Counter: @unchecked Sendable { var count = 0 }
        let pulses=Counter()
        let pulse=Timer.scheduledTimer(withTimeInterval:0.01,repeats:true) { _ in pulses.count+=1 }
        work.start({
            dispatchPrecondition(condition:.notOnQueue(.main))
            Thread.sleep(forTimeInterval:0.15)
            return 1
        },deliver:{ received.append($0) })
        RunLoop.main.run(until:Date().addingTimeInterval(0.045))
        precondition(work.busy && pulses.count>0 && received.isEmpty)
        for i in 2...15 { work.start({i},deliver:{received.append($0)}) }
        RunLoop.main.run(until:Date().addingTimeInterval(0.26))
        pulse.invalidate()
        precondition(pulses.count>=10 && received==[15] && !work.busy)
        work.start({Thread.sleep(forTimeInterval:0.05);return 16},deliver:{received.append($0)})
        work.cancel()
        RunLoop.main.run(until:Date().addingTimeInterval(0.08))
        precondition(received==[15])
        print("PASS permission transitions, nonblocking 150ms fake query, latest-only responses and cancellation")
    }
}
