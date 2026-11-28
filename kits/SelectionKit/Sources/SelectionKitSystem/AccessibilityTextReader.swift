// UNVERIFIED: nothing in this file has ever been executed. It compiles; the AXError
// mapping it relies on (AccessibilityErrorMapping in SelectionKit) is unit-tested on plain
// numbers. No other process has been queried by this code.

import ApplicationServices
import Foundation
import SelectionKit

/// The selected text of the focused element of one app, through Accessibility:
/// `AXUIElementCreateApplication(pid)` -> `kAXFocusedUIElementAttribute` ->
/// `kAXSelectedTextAttribute`.
///
/// - Checks `AXIsProcessTrusted()` first (no prompt) and returns
///   `.permissionNeeded(.notGranted)` when false. It never calls the prompting variant.
/// - Secure text fields (subrole `AXSecureTextField`) are never read; an element whose
///   subrole cannot be read (other than "has none") is treated as secure.
/// - Messaging timeout is `systemCallTimeout` on both elements.
/// - Runs on a private serial queue; the AX elements never leave that function.
/// - Apps that expose no selected text (many Electron and some web views until
///   `AXEnhancedUserInterface` is set, which this reader does NOT do) give
///   `.nothingSelected`.
public struct AccessibilityTextReader: SelectionSource {
    private static let queue = DispatchQueue(label: "SelectionKit.AccessibilityTextReader", qos: .userInitiated)

    public init() {}

    public func readSelection(_ request: SelectionRequest) async -> SelectionReadResult {
        await withCheckedContinuation { continuation in
            Self.queue.async {
                // The queue is serial: behind a blocked send (or a consent prompt) this
                // request may start long after its hold. Then it must not run at all.
                guard !request.isAbandoned else {
                    continuation.resume(returning: .failed(.timedOut))
                    return
                }
                continuation.resume(returning: Self.readBlocking(request))
            }
        }
    }

    static func readBlocking(_ request: SelectionRequest) -> SelectionReadResult {
        guard AXIsProcessTrusted() else { return .permissionNeeded(.notGranted) }
        guard let pid = request.app.pid, pid > 0 else { return .failed(.appNotRunning) }

        let timeout = Float(request.systemCallTimeout)
        let app = AXUIElementCreateApplication(pid_t(pid))
        _ = AXUIElementSetMessagingTimeout(app, timeout)

        var focusedValue: CFTypeRef?
        let focusError = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedValue)
        if let mapped = AccessibilityErrorMapping.readResult(forAXError: Int(focusError.rawValue)) { return mapped }
        guard let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else { return .nothingSelected }
        let focused = focusedValue as! AXUIElement  // type checked above
        _ = AXUIElementSetMessagingTimeout(focused, timeout)

        if isSecure(focused) { return .nothingSelected }

        var selectedValue: CFTypeRef?
        let textError = AXUIElementCopyAttributeValue(focused, kAXSelectedTextAttribute as CFString, &selectedValue)
        if let mapped = AccessibilityErrorMapping.readResult(forAXError: Int(textError.rawValue)) { return mapped }
        guard let text = selectedValue as? String, !text.isEmpty else { return .nothingSelected }

        // Cut here too so a huge selection is not carried further than needed; the
        // coordinator cuts again and reports truncation.
        let keep = request.maximumTextLength < Int.max ? request.maximumTextLength + 1 : Int.max
        if let end = text.index(text.startIndex, offsetBy: keep, limitedBy: text.endIndex) {
            return .text(String(text[..<end]))
        }
        return .text(text)
    }

    /// Fails closed: a subrole read error other than "no subrole" counts as secure
    /// (``AccessibilityErrorMapping/subroleErrorMeansSecure(forAXError:)``).
    static func isSecure(_ element: AXUIElement) -> Bool {
        var subrole: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard error == .success else {
            return AccessibilityErrorMapping.subroleErrorMeansSecure(forAXError: Int(error.rawValue))
        }
        return (subrole as? String) == (kAXSecureTextFieldSubrole as String)
    }
}
