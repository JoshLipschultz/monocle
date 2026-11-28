// UNVERIFIED: nothing in this file has ever been executed. It compiles; the status
// mapping it relies on (AppleEventStatusMapping.permissionStatus) is unit-tested.

import AppKit
import ApplicationServices
import CoreServices
import Foundation
import SelectionKit

/// Real permission checks.
///
/// **Finder Automation.** There is no TCC query API for Automation; the only sources of
/// truth are sending an event, or `AEDeterminePermissionToAutomateTarget`, which asks the
/// same TCC check without sending anything. With `askUserIfNeeded: false` it returns
/// noErr (granted), -1743 (denied) or -1744 (never asked) without a prompt; with `true`
/// it puts up the consent prompt and blocks until the user answers. Both forms can block,
/// so they run on a private queue, never the main thread. Finder must be running (it
/// always is in practice); otherwise the answer is -600 and `.unknown`. In that sense the
/// status can "only be learned by trying": the system answers per target, at the time of
/// asking, and a denial can only be undone in System Settings > Privacy & Security >
/// Automation.
///
/// **Accessibility.** `AXIsProcessTrusted()` answers instantly with no prompt, but cannot
/// tell "never asked" from "turned off" (both `.notGranted`). `request` calls
/// `AXIsProcessTrustedWithOptions` with the prompt option, which shows the system dialog
/// pointing to System Settings and returns at once; the grant arrives later, so poll
/// `status` (or re-check when the app becomes active). A new build signed differently
/// can silently lose the grant.
public struct SystemPermissions: PermissionChecking {
    public let finderBundleID: String
    private static let queue = DispatchQueue(label: "SelectionKit.SystemPermissions", qos: .userInitiated)

    public init(finderBundleID: String = SelectionConfiguration.finderBundleID) {
        self.finderBundleID = finderBundleID
    }

    public func status(of permission: SelectionPermission) async -> PermissionStatus {
        switch permission {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .notGranted
        case .finderAutomation:
            return await automation(ask: false)
        }
    }

    public func request(_ permission: SelectionPermission) async -> PermissionStatus {
        switch permission {
        case .accessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options) ? .granted : .notGranted
        case .finderAutomation:
            return await automation(ask: true)
        }
    }

    private func automation(ask: Bool) async -> PermissionStatus {
        let bundleID = finderBundleID
        return await withCheckedContinuation { continuation in
            Self.queue.async {
                let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                let status: OSStatus
                if let desc = target.aeDesc {
                    // Ask for the exact event the reader sends ('core'/'getd').
                    status = AEDeterminePermissionToAutomateTarget(desc, fourCC("core"), fourCC("getd"), ask)
                } else {
                    status = OSStatus(AppleEventStatusMapping.procNotFound)
                }
                continuation.resume(returning: AppleEventStatusMapping.permissionStatus(forOSStatus: Int(status)))
            }
        }
    }
}
