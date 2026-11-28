import Foundation

/// The mutable core of the model. Pure value logic: no locks, no callbacks, no I/O.
struct ModelState: Sendable {
    /// Every tracked app, most recently used first. At most one has `isActive == true`,
    /// and if one does it is at index 0.
    var order: [RunningApp] = []
    var generation: UInt64 = 0
    var snapshot = RunningAppsSnapshot.empty
    var configuration: RunningAppsModel.Configuration
    var observation: (any RunningAppsObservation)?
    var onChange: (@Sendable () -> Void)?
    var stopped = false

    /// The app the last activation (event or full list) pointed at. A never-activated
    /// accessory app is not allowed to become the default target; see `defaultTarget`.
    var lastActivatedPID: Int32?
    /// Bundle ids of accessory apps that are tracked but never listed, folded once.
    let unlistedAccessoryIDs: Set<FoldedID>

    // Resync window. While at least one `resync()` is between "about to read the source"
    // and "reconciled", every event records the pid it was about. The list being read may
    // predate those events, so reconcile lets the event-built state win for those pids.
    var resyncsInFlight = 0
    var touchedDuringResync: Set<Int32> = []
    /// An activation-type event arrived in the window: the list's `isActive` flags are
    /// then ignored for every app, not only the touched ones.
    var activityDuringResync = false

    /// Processes that were reported terminated, newest last, bounded. A late non-launch
    /// event for one of them is ignored instead of bringing it back.
    var tombstones: [RunningApp] = []
    static let tombstoneLimit = 32

    init(configuration: RunningAppsModel.Configuration) {
        self.configuration = configuration
        self.unlistedAccessoryIDs = Set(configuration.unlistedAccessoryBundleIDs.map(FoldedID.init))
    }

    // MARK: Resync window

    mutating func beginResync() { resyncsInFlight += 1 }

    mutating func endResync() {
        resyncsInFlight -= 1
        if resyncsInFlight <= 0 {
            resyncsInFlight = 0
            touchedDuringResync.removeAll(keepingCapacity: true)
            activityDuringResync = false
        }
    }

    private mutating func noteTouched(_ pid: Int32, activity: Bool) {
        guard resyncsInFlight > 0 else { return }
        touchedDuringResync.insert(pid)
        if activity { activityDuringResync = true }
    }

    // MARK: Listing rules

    /// Whether an app may appear in a view and be a default target.
    ///
    /// Regular apps always; background-only processes never. An accessory app only when it
    /// looks like something the user runs: a file-URL bundle ending in ".app", not nested
    /// inside another bundle or framework (login-item helpers, XPC services, "Dock Extra"),
    /// not under /System (except /System/Applications) or /usr (loginwindow, Dock,
    /// SystemUIServer, Control Center and the like), and not on the configured deny list.
    static func isListable(_ app: RunningApp, unlisted: Set<FoldedID>) -> Bool {
        switch app.activationPolicy {
        case .regular: return true
        case .prohibited: return false
        case .accessory: break
        }
        if let id = app.bundleID, unlisted.contains(FoldedID(id)) { return false }
        guard let url = app.bundleURL, url.isFileURL else { return false }
        return isUserFacingBundle(path: url.path)
    }

    /// One pass over the path's bytes: the last component must end in ".app" and no
    /// earlier component may be a bundle (".app", ".framework", ".xpc", ".appex",
    /// ".bundle", ".plugin").
    static func isUserFacingBundle(path: String) -> Bool {
        var path = path
        return path.withUTF8 { bytes -> Bool in
            var end = bytes.count
            while end > 1, bytes[end - 1] == UInt8(ascii: "/") { end -= 1 }
            // Shortest possible: "/x.app".
            guard end >= 6, bytes[0] == UInt8(ascii: "/") else { return false }
            func hasPrefix(_ p: StaticString) -> Bool {
                guard end >= p.utf8CodeUnitCount else { return false }
                return p.withUTF8Buffer { q in
                    for i in 0..<q.count where bytes[i] != q[i] { return false }
                    return true
                }
            }
            if hasPrefix("/usr/") { return false }
            if hasPrefix("/System/"), !hasPrefix("/System/Applications/") { return false }
            // Component ending at `stop` (exclusive) has extension `ext`, ASCII case-insensitively.
            func component(endingAt stop: Int, has ext: StaticString) -> Bool {
                let n = ext.utf8CodeUnitCount
                guard stop - n >= 1 else { return false }
                return ext.withUTF8Buffer { q in
                    for i in 0..<n {
                        let b = bytes[stop - n + i]
                        let folded = (b >= 65 && b <= 90) ? b | 0x20 : b
                        if folded != q[i] { return false }
                    }
                    return true
                }
            }
            // ".app" with a non-empty stem in front of it.
            guard bytes[end - 5] != UInt8(ascii: "/"), component(endingAt: end, has: ".app")
            else { return false }
            var i = 1
            while i < end {
                if bytes[i] == UInt8(ascii: "/") {
                    if component(endingAt: i, has: ".app") || component(endingAt: i, has: ".framework")
                        || component(endingAt: i, has: ".xpc") || component(endingAt: i, has: ".appex")
                        || component(endingAt: i, has: ".bundle") || component(endingAt: i, has: ".plugin") {
                        return false
                    }
                }
                i += 1
            }
            return true
        }
    }

    /// The default target of actions, as an index into `order`: the front app when it is
    /// regular, or when it is a listable accessory app that was actually activated;
    /// otherwise the most recently used regular app. A system agent, a helper or a
    /// menu-bar app that merely launched never becomes the default.
    var defaultTargetIndex: Int? {
        if let first = order.first, first.activationPolicy == .accessory, first.pid == lastActivatedPID,
           Self.isListable(first, unlisted: unlistedAccessoryIDs) {
            return 0
        }
        return order.firstIndex { $0.activationPolicy == .regular }
    }

    private func isTombstoned(_ app: RunningApp) -> Bool {
        tombstones.contains { $0.isSameProcess(as: app) }
    }

    // MARK: Identity helpers

    func isLauncher(_ app: RunningApp) -> Bool {
        if let own = configuration.launcherPID, own == app.pid { return true }
        if let own = configuration.launcherBundleID, let id = app.bundleID {
            return FoldedID(own) == FoldedID(id)
        }
        return false
    }

    /// Drops malformed entries and fills in a blank name.
    static func normalised(_ app: RunningApp) -> RunningApp? {
        guard app.pid > 0 else { return nil }
        var app = app
        let trimmed = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let stem = app.bundleURL.map {
                $0.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            } ?? ""
            if !stem.isEmpty, stem != "/" {
                app.name = stem
            } else if let id = app.bundleID, !id.isEmpty {
                app.name = id
            } else {
                app.name = "pid \(app.pid)"
            }
        } else if trimmed.count != app.name.count {
            app.name = trimmed
        }
        return app
    }

    /// The tracked app that is the same process as `app`, if it is still there.
    func current(_ app: RunningApp) -> RunningApp? {
        order.first { $0.pid == app.pid && $0.isSameProcess(as: app) }
    }

    // MARK: Events

    /// Applies one event. Returns true when anything changed (and the snapshot was rebuilt).
    mutating func apply(_ event: RunningAppEvent) -> Bool {
        let before = order, beforeTarget = lastActivatedPID
        switch event {
        case .launched(let raw):
            guard let app = Self.normalised(raw) else { break }
            // A launch is the one event that proves a pid is alive again.
            tombstones.removeAll { $0.pid == app.pid }
            noteTouched(app.pid, activity: app.isActive)
            guard !isLauncher(app) else { break }
            let i = upsert(app, flagsFromEvent: true)
            if order[i].isActive { makeActive(at: i) }
        case .activated(let raw):
            guard let app = Self.normalised(raw), !isStale(app) else { break }
            noteTouched(app.pid, activity: true)
            if isLauncher(app) {
                // The launcher came forward (e.g. its Settings window): nobody else is
                // active, but the MRU order must not move.
                for i in order.indices { order[i].isActive = false }
                break
            }
            let i = upsert(app, flagsFromEvent: false)
            makeActive(at: i)
        case .deactivated(let raw):
            guard let app = Self.normalised(raw), !isStale(app) else { break }
            noteTouched(app.pid, activity: true)
            guard !isLauncher(app) else { break }
            let i = upsert(app, flagsFromEvent: false)
            order[i].isActive = false
        case .hidden(let raw):
            guard let app = Self.normalised(raw), !isStale(app) else { break }
            noteTouched(app.pid, activity: false)
            guard !isLauncher(app) else { break }
            let i = upsert(app, flagsFromEvent: false)
            order[i].isHidden = true
            if order[i].isActive { makeActive(at: i) }
        case .unhidden(let raw):
            guard let app = Self.normalised(raw), !isStale(app) else { break }
            noteTouched(app.pid, activity: false)
            guard !isLauncher(app) else { break }
            let i = upsert(app, flagsFromEvent: false)
            order[i].isHidden = false
            if order[i].isActive { makeActive(at: i) }
        case .terminated(let raw):
            guard raw.pid > 0 else { break }
            noteTouched(raw.pid, activity: false)
            order.removeAll { $0.pid == raw.pid && $0.isSameProcess(as: raw) }
            if !order.contains(where: { $0.pid == raw.pid }) {
                if lastActivatedPID == raw.pid { lastActivatedPID = nil }
                tombstones.removeAll { $0.pid == raw.pid }
                tombstones.append(raw)
                if tombstones.count > Self.tombstoneLimit {
                    tombstones.removeFirst(tombstones.count - Self.tombstoneLimit)
                }
            }
        }
        return commit(ifChangedFrom: before, beforeTarget)
    }

    /// True for a non-launch event about a process that is not tracked and was already
    /// reported terminated: a late notification, to be ignored.
    private func isStale(_ app: RunningApp) -> Bool {
        !tombstones.isEmpty && current(app) == nil && isTombstoned(app)
    }

    /// Inserts or updates `app`, returning its index.
    ///
    /// A known app keeps its position. Its metadata (name, policy, URL) is refreshed from
    /// the event; its `isActive` / `isHidden` flags are kept unless `flagsFromEvent` is set,
    /// because each event is only authoritative for the flag it is about. An unknown app
    /// (or a reused pid) is inserted just behind the most recently used one, with the
    /// flags the event carried.
    private mutating func upsert(_ app: RunningApp, flagsFromEvent: Bool) -> Int {
        if let i = order.firstIndex(where: { $0.pid == app.pid }) {
            if order[i].isSameProcess(as: app) {
                var merged = app
                if merged.launchDate == nil { merged.launchDate = order[i].launchDate }
                if merged.bundleID == nil { merged.bundleID = order[i].bundleID }
                if !flagsFromEvent {
                    merged.isActive = order[i].isActive
                    merged.isHidden = order[i].isHidden
                }
                order[i] = merged
                return i
            }
            order.remove(at: i) // pid reuse: the old process is gone
            if lastActivatedPID == app.pid { lastActivatedPID = nil }
        }
        let i = min(1, order.count)
        order.insert(app, at: i)
        return i
    }

    private mutating func makeActive(at index: Int) {
        var app = order.remove(at: index)
        for i in order.indices { order[i].isActive = false }
        app.isActive = true
        lastActivatedPID = app.pid
        order.insert(app, at: 0)
    }

    // MARK: Reconciliation

    /// Reconciles with a fresh full list: survivors keep their MRU position and take the
    /// fresh field values, vanished apps are dropped, new apps go in just behind the most
    /// recently used one (newest launch first), and the app the list says is active moves
    /// to the front.
    ///
    /// The list may be older than events that arrived while it was being read. For every
    /// pid such an event was about, the state the events built wins: the app is neither
    /// dropped, re-added nor overwritten from the list. If any of those events was about
    /// activation, the list's `isActive` flags are ignored altogether.
    mutating func reconcile(with fresh: [RunningApp]) -> Bool {
        let before = order, beforeTarget = lastActivatedPID
        let touched = touchedDuringResync, keepActivity = activityDuringResync
        var byPID: [Int32: RunningApp] = [:]
        var freshOrder: [Int32] = []
        for raw in fresh {
            guard let app = Self.normalised(raw), !isLauncher(app), !touched.contains(app.pid),
                  byPID[app.pid] == nil
            else { continue }
            byPID[app.pid] = app
            freshOrder.append(app.pid)
        }
        // Outside the window the list is the authority: a process it reports is running,
        // whatever an earlier terminate event said about that pid.
        if !tombstones.isEmpty { tombstones.removeAll { byPID[$0.pid] != nil } }
        var result: [RunningApp] = []
        result.reserveCapacity(freshOrder.count)
        for old in order {
            if touched.contains(old.pid) { result.append(old); continue }
            guard var app = byPID[old.pid], old.isSameProcess(as: app) else {
                // Gone, or its pid now belongs to another process that was never activated.
                if lastActivatedPID == old.pid { lastActivatedPID = nil }
                continue
            }
            if app.launchDate == nil { app.launchDate = old.launchDate }
            if app.bundleID == nil { app.bundleID = old.bundleID }
            if keepActivity { app.isActive = old.isActive }
            result.append(app)
            byPID[old.pid] = nil
        }
        let added = freshOrder.enumerated()
            .compactMap { (offset, pid) in byPID[pid].map { (offset, $0) } }
            .sorted { l, r in
                switch (l.1.launchDate, r.1.launchDate) {
                case let (a?, b?) where a != b: return a > b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return l.0 < r.0
                }
            }
            .map { pair -> RunningApp in
                var app = pair.1
                if keepActivity { app.isActive = false }
                return app
            }
        result.insert(contentsOf: added, at: min(1, result.count))
        if !keepActivity {
            if let active = result.firstIndex(where: \.isActive) {
                let app = result.remove(at: active)
                result.insert(app, at: 0)
                lastActivatedPID = app.pid
            }
            for i in result.indices.dropFirst() { result[i].isActive = false }
        }
        order = result
        return commit(ifChangedFrom: before, beforeTarget)
    }

    private mutating func commit(ifChangedFrom before: [RunningApp], _ beforeActivated: Int32?) -> Bool {
        guard order != before || lastActivatedPID != beforeActivated else { return false }
        generation &+= 1
        snapshot = RunningAppsSnapshot(
            generation: generation, order: order,
            defaultTarget: defaultTargetIndex, unlisted: unlistedAccessoryIDs)
        return true
    }
}
