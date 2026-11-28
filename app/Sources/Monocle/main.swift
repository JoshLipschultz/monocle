import AppKit
import MonocleCore
import MonocleUI

// Monocle: composition root. Process name "Monocle", bundle id app.monocle.personal,
// a background agent (LSUIElement) with a status item and a hotkey panel.

let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0-dev"
let usage = """
usage: Monocle [--storage-root DIR]
       Monocle --timing-report [--storage-root DIR]   print the latency summary from the timing log and exit
       Monocle --version
"""

var storage = StorageRoot.default
var timingReport = false
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--storage-root":
        guard !args.isEmpty else {
            FileHandle.standardError.write(Data("Monocle: --storage-root needs a folder\n\(usage)\n".utf8))
            exit(2)
        }
        storage = StorageRoot(url: URL(fileURLWithPath: args.removeFirst(), isDirectory: true))
    case "--timing-report":
        timingReport = true
    case "--version":
        print("Monocle \(version)")
        exit(0)
    case "-h", "--help":
        print(usage)
        exit(0)
    default:
        // Launch Services passes arguments such as -NSDocumentRevisionsDebugMode or -psn_...; ignore those.
        if a.hasPrefix("-NS") || a.hasPrefix("-psn") || a.hasPrefix("-Apple") {
            if let next = args.first, !next.hasPrefix("-") { args.removeFirst() }
        } else {
            FileHandle.standardError.write(Data("Monocle: unknown argument \(a)\n\(usage)\n".utf8))
            exit(2)
        }
    }
}

if timingReport {
    // No window, no hotkey, no status item: read the log, print, leave.
    print(TimingReport.report(storage: storage), terminator: "")
    exit(0)
}

guard InstanceGuard.acquire() else {
    Log.line("another copy of Monocle is already running; exiting")
    exit(4)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate(storage: storage)
app.delegate = delegate
app.run()
