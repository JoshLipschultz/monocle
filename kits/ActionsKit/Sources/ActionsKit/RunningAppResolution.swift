import Foundation

/// One running application, as the workspace executor sees it. A plain value
/// so the choice of which process to quit, hide or force quit can be made
/// (and tested) without AppKit.
public struct RunningAppCandidate: Sendable, Equatable {
    public var processIdentifier: Int32
    public var bundleURL: URL?
    public var bundleIdentifier: String?
    public init(processIdentifier: Int32, bundleURL: URL?, bundleIdentifier: String?) {
        self.processIdentifier = processIdentifier
        self.bundleURL = bundleURL
        self.bundleIdentifier = bundleIdentifier
    }
}

public enum RunningAppResolution: Sendable, Equatable {
    /// Exactly this process is the target.
    case match(processIdentifier: Int32)
    /// Nothing running can be tied to the target.
    case notRunning
    /// Several processes fit and nothing says which one was meant. The
    /// executor must not guess.
    case ambiguous
}

extension AppTarget {
    /// Decide which running process this target means. Pure: no I/O, a few
    /// string comparisons per candidate.
    ///
    /// 1. The target's process id is used only if that process is still the
    ///    same app: its bundle URL equals the target's (or, when the process
    ///    reports no bundle URL, its bundle identifier does). A process id
    ///    that now belongs to something else is ignored, never trusted.
    /// 2. Otherwise the processes whose bundle URL equals the target's: one
    ///    is a match, several are `.ambiguous`.
    /// 3. Otherwise, if the target has a bundle identifier, the processes with
    ///    that identifier: one is a match (covers an app the system runs from
    ///    another path, e.g. translocated), several are `.ambiguous`.
    /// 4. Otherwise `.notRunning`.
    ///
    /// Bundle URLs are compared by standardized path; pass URLs with symbolic
    /// links already resolved if the two sides may spell a path differently.
    public func resolve(among running: [RunningAppCandidate]) -> RunningAppResolution {
        let wantedPath = Self.comparablePath(bundleURL)
        let wantedID = (bundleIdentifier?.isEmpty == false) ? bundleIdentifier : nil

        if let pid = processIdentifier, let candidate = running.first(where: { $0.processIdentifier == pid }) {
            if let candidateURL = candidate.bundleURL {
                if Self.comparablePath(candidateURL) == wantedPath { return .match(processIdentifier: pid) }
            } else if let wantedID, candidate.bundleIdentifier == wantedID {
                return .match(processIdentifier: pid)
            }
        }

        var first: Int32?
        var count = 0
        for c in running {
            if let u = c.bundleURL, Self.comparablePath(u) == wantedPath {
                if count == 0 { first = c.processIdentifier }
                count += 1
            }
        }
        if count == 1, let first { return .match(processIdentifier: first) }
        if count > 1 { return .ambiguous }

        if let wantedID {
            for c in running where c.bundleIdentifier == wantedID {
                if count == 0 { first = c.processIdentifier }
                count += 1
            }
            if count == 1, let first { return .match(processIdentifier: first) }
            if count > 1 { return .ambiguous }
        }
        return .notRunning
    }

    /// Standardized path without a trailing slash (`url.path` drops it).
    static func comparablePath(_ url: URL) -> String {
        url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
    }
}
