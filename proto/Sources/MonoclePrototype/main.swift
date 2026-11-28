import AppKit

let mainEntryMs = ProcessFacts.msSinceProcessStart()
let options = Options.parse(CommandLine.arguments)
if let dir = options.summarizeDir {
    exit(Summary.run(dir: dir, previous: options.previousDir))
}

// Two copies would both register the hotkey and take key status from each other.
guard InstanceGuard.acquire() else {
    logLine("another MonoclePrototype is already running (any mode); quit it first. Exiting with status 4.")
    exit(4)
}

let app = NSApplication.shared
let delegate = AppDelegate(options: options, mainEntryMs: mainEntryMs)
app.delegate = delegate
// Background agent: no Dock icon, no menu bar of its own; quit from the status item.
app.setActivationPolicy(.accessory)
app.run()
