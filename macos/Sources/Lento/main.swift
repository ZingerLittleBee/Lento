import AppKit
import CLentoCore

signal(SIGPIPE, SIG_IGN)

if CommandLine.arguments.contains("--voice-worker") {
    let idleSeconds = ProcessInfo.processInfo.environment["LENTO_WORKER_IDLE_SECS"].flatMap(UInt64.init) ?? 120
    exit(lento_worker_main(idleSeconds))
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
