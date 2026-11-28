import Foundation
import MonocleCore

/// What other modules may ask about running apps: the running indicator on an installed-app
/// row, and whether "Quit" makes sense for it. Published with
/// `registrar.provide(RunningAppsService.self, ...)`.
///
/// Every answer comes from an in-memory snapshot kept up to date by workspace events, so the
/// calls are safe inside the keystroke: a lock, a hash and a dictionary probe (well under a
/// microsecond), no allocation, no system call. Before the app has started its providers
/// every question answers false.
///
/// NOTE for the owner of MonocleCore: this protocol lives in MonocleRunningApps because Core
/// has no frozen protocol for it, so a module that may only import Core (MonocleApps,
/// MonocleUI) cannot name it yet. Moving it to Core unchanged is all that is needed.
@MainActor
public protocol RunningAppsService: AnyObject {
    /// Any process with this bundle identifier is running (ASCII case-insensitive). Prefer
    /// this over the path: a running system app may report another path than a folder scan.
    func isRunning(bundleID: String) -> Bool
    /// An app whose bundle is at this path is running ("/Applications/Foo.app").
    func isRunning(bundlePath: String) -> Bool
    /// Goes up each time the set or order of running apps changes: compare to skip redraws.
    var generation: UInt64 { get }
    /// `handler` runs on the main actor after each change. Returns a token for `removeChangeListener`.
    @discardableResult func addChangeListener(_ handler: @escaping @MainActor () -> Void) -> Int
    func removeChangeListener(_ token: Int)
}
