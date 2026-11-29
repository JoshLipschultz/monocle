import AppKit
import Darwin
import MonocleCore

// Relaunch to Update (SPEC 24, E). The owner runs Monocle straight from the repo's
// dist/Monocle.app, and a rebuild replaces that bundle while the old copy keeps running. Monocle
// notices at the next show (or when the status menu opens) that the bundle on disk carries a
// newer CFBundleVersion than the one running, and offers to relaunch into it: a menu item, and a
// line under the idle header that says so. Nothing is copied anywhere.

/// A bundle's build as its Info.plist states it.
public struct BundleBuild: Equatable, Sendable {
    /// CFBundleVersion: `scripts/make_app.sh` stamps an integer that only grows.
    public var build: Int

    public init(build: Int) { self.build = build }

    /// A CFBundleVersion as a build number: a positive integer, or nil (a `swift run` binary has
    /// none, and a dotted version is not a build this pipeline stamps).
    public static func number(_ raw: String?) -> Int? {
        guard let raw, let n = Int(raw.trimmingCharacters(in: .whitespaces)), n > 0 else { return nil }
        return n
    }

    /// The build an Info.plist file states; nil when it is missing, half written or has no build.
    public static func read(infoPlist url: URL) -> BundleBuild? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let build = number(plist["CFBundleVersion"] as? String) else { return nil }
        return BundleBuild(build: build)
    }
}

/// What identifies one version of a file without reading it: a replaced bundle has a new
/// inode, a rewritten file a new modification time or size.
struct FileStamp: Equatable {
    var inode: UInt64
    var size: Int64
    var modified: timespec
    /// When the file itself last changed on this disk (written, renamed, copied in). Unlike the
    /// modification time, no copy (ditto, cp -p) can carry it over from the source.
    var changed: timespec

    /// One `stat`: a few microseconds, so it can run on every show. Nil when there is no file.
    init?(path: String) {
        var st = Darwin.stat()
        guard statFile(path, &st) == 0 else { return nil }
        inode = UInt64(st.st_ino)
        size = Int64(st.st_size)
        modified = st.st_mtimespec
        changed = st.st_ctimespec
    }

    var changedSeconds: Double { Double(changed.tv_sec) + Double(changed.tv_nsec) / 1e9 }

    static func == (a: FileStamp, b: FileStamp) -> Bool {
        a.inode == b.inode && a.size == b.size && a.modified.tv_sec == b.modified.tv_sec
            && a.modified.tv_nsec == b.modified.tv_nsec && a.changed.tv_sec == b.changed.tv_sec
            && a.changed.tv_nsec == b.changed.tv_nsec
    }
}

/// `stat(2)`, out here where the name is not shadowed by the struct of the same name.
private func statFile(_ path: String, _ st: inout Darwin.stat) -> Int32 { stat(path, &st) }

/// Watches the running app's own bundle on disk for a newer build. No polling: `check()` is
/// called at show time and when the status menu opens. It stats three files and reads
/// Info.plist only when that file changed since the last look.
///
/// A build is offered only once the bundle is whole: relaunching into one that is still being
/// written or copied would start an unsigned or half-copied app, which macOS treats as a new app
/// (its permissions gone) or cannot start. So the bundle must have its signature
/// (`_CodeSignature/CodeResources`) and its executable, and none of the three may have changed
/// in the last `settleTime`. `make_app.sh` moves a finished bundle into place in one rename;
/// the time covers a bundle copied over file by file. (The signature's time is not compared
/// with the plist's: a plain `cp -R` stamps each file as it lands, in directory order, and that
/// rule would then hide the build for good.)
@MainActor
public final class BundleUpdateMonitor {
    /// How long the bundle's files must have stood unchanged before its build is offered.
    public static let settleTime: TimeInterval = 2

    public let infoPlist: URL
    let signature: URL
    let executable: URL
    /// The build this process was launched from, or nil (no bundle, no build: never offers).
    public let runningBuild: Int?
    /// The wall clock, in seconds since 1970 (the timebase of file times). A seam for tests.
    private let now: () -> Double
    /// How many times Info.plist was actually read: tests of the cache look at it.
    private(set) var reads = 0
    private var stamp: FileStamp?
    private var onDisk: BundleBuild?

    /// `bundleURL`: the .app the process runs from. `runningBuild`: its build at launch (from
    /// `Bundle.main.infoDictionary`, which is read once and not again from disk).
    public init(bundleURL: URL, runningBuild: Int?, now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        infoPlist = bundleURL.appendingPathComponent("Contents/Info.plist")
        signature = bundleURL.appendingPathComponent("Contents/_CodeSignature/CodeResources")
        // make_app.sh's CFBundleExecutable.
        executable = bundleURL.appendingPathComponent("Contents/MacOS/Monocle", isDirectory: false)
        self.runningBuild = runningBuild
        self.now = now
    }

    /// The newer build waiting on disk, or nil when there is none (same, older, missing,
    /// unreadable, or not yet whole and settled).
    public func check() -> BundleBuild? {
        guard let runningBuild else { return nil }
        let plist = FileStamp(path: infoPlist.path)
        if plist != stamp {
            stamp = plist
            onDisk = plist == nil ? nil : BundleBuild.read(infoPlist: infoPlist)
            reads += 1
        }
        guard let onDisk, onDisk.build > runningBuild, let plist else { return nil }
        // Stats of the other two files every time: they can arrive after the plist has been read.
        guard let sig = FileStamp(path: signature.path), let exe = FileStamp(path: executable.path) else { return nil }
        let lastChange = max(plist.changedSeconds, sig.changedSeconds, exe.changedSeconds)
        guard now() - lastChange >= BundleUpdateMonitor.settleTime else { return nil }
        return onDisk
    }
}

/// Starts the bundle again once this process has gone. Behind a protocol so tests never relaunch.
public protocol AppRelaunching {
    /// Arranges for `bundle` to be opened as soon as process `pid` has exited. Throws when the
    /// helper could not be started; the caller then must not quit.
    func relaunch(bundle: URL, afterExitOf pid: Int32) throws
}

/// The helper that does the relaunch: a few lines of /bin/sh, given the pid and the path as
/// arguments (never spliced into the script, so a path with spaces or quotes needs no quoting).
/// The shell starts the waiter in the background and exits at once, so the waiter belongs to
/// launchd, not to Monocle: nothing is left for Monocle to reap if quitting is delayed or
/// cancelled. The waiter waits for the old process to exit, because a second copy started
/// while the first still runs quits at once (`InstanceGuard`); it gives up waiting after 10 s
/// and opens anyway.
public enum RelaunchCommand {
    public static let shell = "/bin/sh"
    public static let script = """
        ( i=0; while /bin/kill -0 "$1" 2>/dev/null && [ "$i" -lt 100 ]; do /bin/sleep 0.1; i=$((i+1)); done; \
        /bin/sleep 0.3; exec /usr/bin/open -n "$2" ) &
        """

    /// The shell's arguments: `-c`, the script, its $0, then $1 the pid and $2 the bundle path.
    public static func arguments(bundle: URL, pid: Int32) -> [String] {
        ["-c", script, "monocle-relaunch", String(pid), bundle.path]
    }

    /// All the helper is given of Monocle's environment: a Monocle started from Terminal may
    /// carry DYLD_* or other settings the next one should not inherit.
    public static func environment(home: String = NSHomeDirectory()) -> [String] {
        ["PATH=/usr/bin:/bin", "HOME=\(home)"]
    }
}

public struct RelaunchError: Error, CustomStringConvertible {
    public var status: Int32
    public var description: String { "the relaunch helper could not be started (errno \(status))" }
}

/// Spawns `RelaunchCommand` in its own session (so closing the Terminal Monocle was started
/// from does not take it down), with no open files but /dev/null and the minimal environment.
public struct DetachedRelauncher: AppRelaunching {
    public init() {}

    public func relaunch(bundle: URL, afterExitOf pid: Int32) throws {
        let argv = [RelaunchCommand.shell] + RelaunchCommand.arguments(bundle: bundle, pid: pid)
        var attr = posix_spawnattr_t(nil as OpaquePointer?)
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var files = posix_spawn_file_actions_t(nil as OpaquePointer?)
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        for fd: Int32 in [0, 1, 2] {
            posix_spawn_file_actions_addopen(&files, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
        }
        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = RelaunchCommand.environment().map { strdup($0) } + [nil]
        defer { for p in cArgs + cEnv { free(p) } }
        var child: pid_t = 0
        let status = posix_spawn(&child, RelaunchCommand.shell, &files, &attr, cArgs, cEnv)
        guard status == 0 else { throw RelaunchError(status: status) }
        // The shell only puts the waiter in the background and exits: reaped here, at once.
        var exit: Int32 = 0
        _ = waitpid(child, &exit, 0)
    }
}

/// The update offer as the app shows it: the menu item's title, the line under the idle
/// header, and the relaunch itself.
@MainActor
public final class UpdateCoordinator {
    let monitor: BundleUpdateMonitor
    public let bundleURL: URL
    private let relauncher: any AppRelaunching
    private let terminate: @MainActor () -> Void
    private let pid: Int32
    /// The newer build on disk as of the last `refresh`.
    public private(set) var pending: BundleBuild?
    /// Tells the user the relaunch did not happen (the app shows an alert). Monocle is still running.
    public var onFailure: @MainActor (String) -> Void = { _ in }

    public static let failureMessage = "Monocle couldn\u{2019}t relaunch itself. Quit Monocle and open it again."

    /// `relauncher` has no default, so a test cannot start the real helper by forgetting its fake.
    public init(bundleURL: URL, runningBuild: Int?, relauncher: any AppRelaunching,
                pid: Int32 = ProcessInfo.processInfo.processIdentifier,
                now: @escaping () -> Double = { Date().timeIntervalSince1970 },
                terminate: @escaping @MainActor () -> Void) {
        self.bundleURL = bundleURL
        monitor = BundleUpdateMonitor(bundleURL: bundleURL, runningBuild: runningBuild, now: now)
        self.relauncher = relauncher
        self.pid = pid
        self.terminate = terminate
    }

    /// Looks at the bundle on disk again (a few stats).
    public func refresh() { pending = monitor.check() }

    /// "Relaunch to Update (build 214)".
    public static func title(for build: BundleBuild) -> String { "Relaunch to Update (build \(build.build))" }

    /// The line under the idle header: a hint, not a row. On the empty field a row would be the
    /// selection, and Return, which does nothing there, would quit and relaunch Monocle.
    public static func hint(for build: BundleBuild) -> String {
        "Build \(build.build) is ready. Choose Relaunch to Update in the menu bar."
    }

    /// The status menu's item, while there is something to relaunch into.
    public var menuTitle: String? { pending.map(UpdateCoordinator.title(for:)) }

    /// The idle header's line, while there is something to relaunch into.
    public var headerHint: String? { pending.map(UpdateCoordinator.hint(for:)) }

    /// Starts the helper and quits. When the helper could not start, Monocle keeps running and
    /// says so through `onFailure`.
    public func relaunch() {
        do {
            try relauncher.relaunch(bundle: bundleURL, afterExitOf: pid)
        } catch {
            Log.line("update: \(error)")
            onFailure(UpdateCoordinator.failureMessage)
            return
        }
        Log.line("update: relaunching into build \(pending.map { String($0.build) } ?? "?")")
        terminate()
    }
}
