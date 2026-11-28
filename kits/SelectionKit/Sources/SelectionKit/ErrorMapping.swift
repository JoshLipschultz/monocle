import Foundation

/// Pure mapping of Apple Event OSStatus codes, so it is testable without sending events.
public enum AppleEventStatusMapping {
    public static let errAEEventNotPermitted = -1743
    public static let errAEEventWouldRequireUserConsent = -1744
    public static let errAETimeout = -1712
    public static let errAENoSuchObject = -1728
    public static let errAECoercionFail = -1700
    public static let procNotFound = -600
    public static let connectionInvalid = -609
    public static let userCanceled = -128

    /// The read result for a failed send or an error in the reply. `0` (noErr) is not a
    /// failure and returns nil.
    public static func readResult(forOSStatus status: Int) -> SelectionReadResult? {
        switch status {
        case 0: return nil
        case errAEEventNotPermitted: return .permissionNeeded(.denied)
        case errAEEventWouldRequireUserConsent: return .permissionNeeded(.notDetermined)
        case errAETimeout: return .failed(.timedOut)
        case procNotFound, connectionInvalid: return .failed(.appNotRunning)
        case errAENoSuchObject: return .nothingSelected
        case errAECoercionFail: return .failed(.unexpectedReply)
        case userCanceled: return .failed(.userCancelled)
        default: return .failed(.appleEvent(status))
        }
    }

    /// The permission status for a result of `AEDeterminePermissionToAutomateTarget`.
    public static func permissionStatus(forOSStatus status: Int) -> PermissionStatus {
        switch status {
        case 0: return .granted
        case errAEEventNotPermitted: return .denied
        case errAEEventWouldRequireUserConsent: return .notDetermined
        default: return .unknown
        }
    }
}

/// Pure mapping of `AXError` raw values.
public enum AccessibilityErrorMapping {
    public static let success = 0
    public static let failure = -25200
    public static let illegalArgument = -25201
    public static let invalidUIElement = -25202
    public static let cannotComplete = -25204
    public static let attributeUnsupported = -25205
    public static let notImplemented = -25208
    public static let apiDisabled = -25211
    public static let noValue = -25212

    /// nil for success.
    public static func readResult(forAXError raw: Int) -> SelectionReadResult? {
        switch raw {
        case success: return nil
        case apiDisabled: return .permissionNeeded(.notGranted)
        case noValue, attributeUnsupported, notImplemented, invalidUIElement: return .nothingSelected
        case cannotComplete: return .failed(.timedOut)
        default: return .failed(.accessibility(raw))
        }
    }

    /// Whether an element must be treated as a secure (password) field when reading its
    /// subrole failed with `raw`. Fails closed: only "this element has no subrole"
    /// (`attributeUnsupported`, `noValue`) lets the read go on; any other error (timeout,
    /// invalid element, API disabled, unknown) is treated as secure and nothing is read.
    public static func subroleErrorMeansSecure(forAXError raw: Int) -> Bool {
        switch raw {
        case success, attributeUnsupported, noValue: return false
        default: return true
        }
    }
}
