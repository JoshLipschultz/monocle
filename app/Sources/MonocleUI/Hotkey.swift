import AppKit
import Carbon.HIToolbox
import MonocleCore

/// Only one copy may run: two would both register the hotkey (the system accepts
/// that silently) and take key status from each other. A named Mach port is the
/// lock, so nothing is written to disk and it vanishes with the process. The
/// name differs from the prototype's, so the two can run side by side.
@MainActor
public enum InstanceGuard {
    public static let portName = "app.monocle.personal.instance"
    private static var port: CFMessagePort?

    public static func acquire() -> Bool {
        if port != nil { return true }
        port = CFMessagePortCreateLocal(nil, portName as CFString, nil, nil, nil)
        return port != nil
    }
}
