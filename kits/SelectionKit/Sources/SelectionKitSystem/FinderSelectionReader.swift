// UNVERIFIED: nothing in this file has ever been executed. It compiles; the error mapping
// it relies on (AppleEventStatusMapping in SelectionKit) is unit-tested on plain numbers.
// No Apple Event has been sent to Finder by this code. See the README before relying on it.

import AppKit
import CoreServices
import Foundation
import SelectionKit

/// Four-character code from a 4-byte ASCII string.
@inline(__always) func fourCC(_ s: StaticString) -> FourCharCode {
    precondition(s.utf8CodeUnitCount == 4)
    let p = s.utf8Start
    return FourCharCode(p[0]) << 24 | FourCharCode(p[1]) << 16 | FourCharCode(p[2]) << 8 | FourCharCode(p[3])
}

/// Whether the first Apple Event may put up the system's Automation consent prompt.
public enum AutomationPromptPolicy: Sendable, Hashable {
    /// Send with `kAEDoNotPromptForUserConsent`: if the user was never asked, the send
    /// fails with -1744 and the reader returns `.permissionNeeded(.notDetermined)`. The
    /// panel then explains and calls `SystemPermissions.request(.finderAutomation)`.
    /// Recommended (SPEC §14: ask at the moment it is needed, and explain why).
    case doNotPrompt
    /// Let the first send put up "Monocle wants to control Finder". The send blocks until
    /// the user answers, so that first hold times out (the coordinator returns
    /// `.timedOut` after its deadline) and the next hold works.
    case promptIfNeeded
}

/// Finder's selection (front Finder window, or the desktop when no window is in front)
/// as file URLs, through one in-process Apple Event.
///
/// Mechanism: `NSAppleEventDescriptor`, chosen over `NSAppleScript` (main-thread bound,
/// compiles source each time), OSAKit (same engine, more weight) and ScriptingBridge
/// (needs a generated header, harder to bound with a timeout). The event is the
/// equivalent of `tell application "Finder" to get selection as alias list`:
///
///     class 'core', id 'getd'
///     direct object:  property 'sele' of application (null container)
///     'rtyp':          'alst' (alias list)
///
/// Each item of the reply list is coerced to `typeFileURL`. The send runs on a private
/// serial queue with `systemCallTimeout`, so it never blocks the main thread or the Swift
/// cooperative pool. Errors map through ``AppleEventStatusMapping``: -1743 is
/// `.permissionNeeded(.denied)`, -1744 `.permissionNeeded(.notDetermined)`.
public struct FinderSelectionReader: SelectionSource {
    public let promptPolicy: AutomationPromptPolicy
    public let finderBundleID: String

    private static let queue = DispatchQueue(label: "SelectionKit.FinderSelectionReader", qos: .userInitiated)

    public init(promptPolicy: AutomationPromptPolicy = .doNotPrompt, finderBundleID: String = SelectionConfiguration.finderBundleID) {
        self.promptPolicy = promptPolicy
        self.finderBundleID = finderBundleID
    }

    public func readSelection(_ request: SelectionRequest) async -> SelectionReadResult {
        let policy = promptPolicy
        let bundleID = finderBundleID
        return await withCheckedContinuation { continuation in
            Self.queue.async {
                // The queue is serial: behind a blocked send (or a consent prompt) this
                // request may start long after its hold. Then it must not run at all.
                guard !request.isAbandoned else {
                    continuation.resume(returning: .failed(.timedOut))
                    return
                }
                continuation.resume(returning: Self.readBlocking(bundleID: bundleID, policy: policy, request: request))
            }
        }
    }

    static func makeEvent(bundleID: String) -> NSAppleEventDescriptor? {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: fourCC("core"),
            eventID: fourCC("getd"),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))

        let specifier = NSAppleEventDescriptor.record()
        specifier.setDescriptor(NSAppleEventDescriptor(typeCode: fourCC("prop")), forKeyword: fourCC("want"))
        specifier.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: fourCC("from"))
        specifier.setDescriptor(NSAppleEventDescriptor(enumCode: fourCC("prop")), forKeyword: fourCC("form"))
        specifier.setDescriptor(NSAppleEventDescriptor(typeCode: fourCC("sele")), forKeyword: fourCC("seld"))
        guard let objectSpecifier = specifier.coerce(toDescriptorType: fourCC("obj ")) else { return nil }

        event.setParam(objectSpecifier, forKeyword: fourCC("----"))
        event.setParam(NSAppleEventDescriptor(typeCode: fourCC("alst")), forKeyword: fourCC("rtyp"))
        return event
    }

    static func readBlocking(bundleID: String, policy: AutomationPromptPolicy, request: SelectionRequest) -> SelectionReadResult {
        guard let event = makeEvent(bundleID: bundleID) else { return .failed(.unexpectedReply) }
        var options: NSAppleEventDescriptor.SendOptions = [.waitForReply, .neverInteract]
        if policy == .doNotPrompt {
            // kAEDoNotPromptForUserConsent = 0x00020000 (AE/AppleEvents.h, macOS 10.14+).
            options.insert(NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent)))
        }

        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: options, timeout: request.systemCallTimeout)
        } catch let error as NSError {
            return AppleEventStatusMapping.readResult(forOSStatus: error.code) ?? .failed(.unexpectedReply)
        }

        if let number = reply.paramDescriptor(forKeyword: fourCC("errn")),
           let mapped = AppleEventStatusMapping.readResult(forOSStatus: Int(number.int32Value)) {
            return mapped
        }
        guard let result = reply.paramDescriptor(forKeyword: fourCC("----")) else {
            return .nothingSelected
        }
        return parse(result, maximumFileCount: request.maximumFileCount)
    }

    /// A list of aliases (or a single alias), each coerced to a file URL. Items that do not
    /// coerce (sidebar or "Computer" entries, say) are skipped; the reply is a failure only
    /// when items were there and none of them coerced.
    static func parse(_ result: NSAppleEventDescriptor, maximumFileCount: Int) -> SelectionReadResult {
        var urls: [URL] = []
        let count = result.numberOfItems
        if result.descriptorType == fourCC("list") || count > 0 {
            if count == 0 { return .nothingSelected }
            // Descriptor lists are 1-based. Keep one more than the cap so the coordinator
            // can tell the user the list was cut. Overflow-safe for any cap.
            let wanted = maximumFileCount < Int.max ? max(1, maximumFileCount + 1) : Int.max
            var skipped = 0
            for index in 1...count {
                guard urls.count < wanted else { break }
                guard let item = result.atIndex(index), let url = fileURL(item) else {
                    skipped += 1
                    continue
                }
                urls.append(url)
            }
            if urls.isEmpty, skipped > 0 { return .failed(.unexpectedReply) }
        } else if let url = fileURL(result) {
            urls.append(url)
        } else {
            return .failed(.unexpectedReply)
        }
        return urls.isEmpty ? .nothingSelected : .files(urls)
    }

    static func fileURL(_ descriptor: NSAppleEventDescriptor) -> URL? {
        if let url = descriptor.fileURLValue { return url }
        return descriptor.coerce(toDescriptorType: fourCC("furl"))?.fileURLValue
    }
}
