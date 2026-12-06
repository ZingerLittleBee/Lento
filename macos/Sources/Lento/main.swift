import AppKit
import CLentoCore

signal(SIGPIPE, SIG_IGN)

let workerIdleSeconds = ProcessInfo.processInfo.environment["LENTO_WORKER_IDLE_SECS"].flatMap(UInt64.init) ?? 120

if CommandLine.arguments.contains("--voice-worker") {
    exit(lento_worker_main(workerIdleSeconds))
}

if CommandLine.arguments.contains("--rewrite-worker") {
    exit(lento_rewrite_worker_main(workerIdleSeconds))
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
