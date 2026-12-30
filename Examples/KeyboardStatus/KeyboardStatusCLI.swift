import Foundation
import UniXNUKeyboardStatus

@main enum StatusCommand {
    static func printStatus(_ state: KeyboardStatus) {
        func json(_ flag: Bool?) -> String { flag.map { $0 ? "true" : "false" } ?? "null" }
        print(#"{"cover":"\#(state.cover.rawValue)","virtualKeyboardRegistered":\#(json(state.virtualKeyboardRegistered)),"capsLock":\#(json(state.capsLock))}"#)
        fflush(stdout)
    }

    @MainActor static func main() {
        switch Array(CommandLine.arguments.dropFirst()) {
        case [], ["--once"]:
            printStatus(.current())
        case ["--watch"]:
            let monitor = KeyboardStatusMonitor()
            monitor.onChange = printStatus
            guard monitor.start() else {
                FileHandle.standardError.write(Data("IOKit notifications unavailable; only the initial snapshot was read.\n".utf8))
                exit(2)
            }
            withExtendedLifetime(monitor) { RunLoop.main.run() }
        case ["-h"], ["--help"]:
            print("unixnu-keyboard-status [--once | --watch]\nRead hardware status once or watch device changes as JSON lines. Stop with Ctrl-C.")
        default:
            FileHandle.standardError.write(Data("usage: unixnu-keyboard-status [--once | --watch]\n".utf8))
            exit(64)
        }
    }
}
