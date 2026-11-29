import Foundation
import XCTest

/// The signing scripts (SPEC 24, E: stable signing). make_app.sh is run only with
/// --print-identity, which resolves the identity and exits before any build, and with a fake
/// `security` first on PATH and a temp config file; make_signing_identity.sh only with --dry-run,
/// with its tools pointed at fakes that would leave a mark if run. Nothing is built, signed,
/// imported or trusted.
final class SigningScriptTests: XCTestCase {
    private let scripts = packageRoot.appendingPathComponent("scripts")
    private let sha = "0123456789ABCDEF0123456789ABCDEF01234567"

    private struct Run { var status: Int32; var out: String; var err: String }

    private func run(_ script: String, _ args: [String], env: [String: String]) throws -> Run {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [scripts.appendingPathComponent(script).path] + args
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Run(status: p.terminationStatus, out: String(decoding: o, as: UTF8.self), err: String(decoding: e, as: UTF8.self))
    }

    /// A folder holding an executable `name` that prints `output` and records each run's
    /// arguments, one line per run, in the returned file.
    private func fakeTool(_ name: String, output: String, in dir: URL) throws -> URL {
        let tool = dir.appendingPathComponent(name)
        let mark = dir.appendingPathComponent("\(name).ran")
        try "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(mark.path)'\ncat <<'OUT'\n\(output)\nOUT\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return mark
    }

    private func env(path dir: URL, _ extra: [String: String] = [:]) -> [String: String] {
        ["PATH": "\(dir.path):/usr/bin:/bin", "HOME": dir.path].merging(extra) { $1 }
    }

    // MARK: make_app.sh

    func testTheIdentityInTheConfigFileIsUsedWhenTheKeychainListsIt() throws {
        let dir = makeTempDir()
        _ = try fakeTool("security", output: "  1) \(sha) \"Monocle Local Signing\"\n     1 valid identities found", in: dir)
        let config = dir.appendingPathComponent("signing-identity")
        try "# written by make_signing_identity.sh\n\(sha)\n".write(to: config, atomically: true, encoding: .utf8)
        let r = try run("make_app.sh", ["--print-identity"],
                        env: env(path: dir, ["MONOCLE_SIGNING_IDENTITY_FILE": config.path, "MONOCLE_SIGN_IDENTITY": "OTHER"]))
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertEqual(r.out.trimmingCharacters(in: .whitespacesAndNewlines), sha, "the file comes before the variable")
        XCTAssertFalse(r.err.contains("ad hoc"))
    }

    func testAMissingIdentityFallsBackToTheVariableThenToAdHocWithTheWarning() throws {
        let dir = makeTempDir()
        _ = try fakeTool("security", output: "     0 valid identities found", in: dir)
        let config = dir.appendingPathComponent("signing-identity")
        try "\(sha)\n".write(to: config, atomically: true, encoding: .utf8)

        let withVariable = try run("make_app.sh", ["--print-identity"],
                                   env: env(path: dir, ["MONOCLE_SIGNING_IDENTITY_FILE": config.path, "MONOCLE_SIGN_IDENTITY": "ABCD"]))
        XCTAssertEqual(withVariable.out.trimmingCharacters(in: .whitespacesAndNewlines), "ABCD")
        XCTAssertTrue(withVariable.err.contains("not a valid code-signing identity"), "a stale file is said to be stale")

        let none = try run("make_app.sh", ["--print-identity"],
                           env: env(path: dir, ["MONOCLE_SIGNING_IDENTITY_FILE": dir.appendingPathComponent("absent").path]))
        XCTAssertEqual(none.status, 0)
        XCTAssertEqual(none.out.trimmingCharacters(in: .whitespacesAndNewlines), "-")
        XCTAssertTrue(none.err.contains("Signing ad hoc: macOS will forget Monocle's permissions after this build. Run scripts/make_signing_identity.sh once."))
    }

    func testTheHelpPrintsTheWholeHeader() throws {
        let r = try run("make_app.sh", ["--help"], env: env(path: makeTempDir()))
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.out.contains("--print-identity"))
        XCTAssertTrue(r.out.contains("The script never launches the app."))
        XCTAssertFalse(r.out.contains("set -euo"))
    }

    func testTheBundleGetsWhatsNew() throws {
        let text = try String(contentsOf: scripts.appendingPathComponent("make_app.sh"), encoding: .utf8)
        XCTAssertTrue(text.contains("cp \"$ROOT/WHATSNEW.md\" \"$CONTENTS/Resources/WHATSNEW.md\""))
        let ignore = try String(contentsOf: packageRoot.appendingPathComponent(".gitignore"), encoding: .utf8)
        XCTAssertTrue(ignore.split(separator: "\n").contains(".signing-identity"), "the identity file stays local")
    }

    /// The relaunch offer needs every build to carry a higher CFBundleVersion than the one before,
    /// even two builds a few seconds apart: a counter, taken as a build takes it.
    func testEachBuildTakesTheNextBuildNumber() throws {
        let dir = makeTempDir()
        let counter = dir.appendingPathComponent("build-number")
        let e = env(path: dir, ["MONOCLE_BUILD_NUMBER_FILE": counter.path])
        let first = try run("make_app.sh", ["--next-build-number"], env: e)
        let second = try run("make_app.sh", ["--next-build-number"], env: e)
        XCTAssertEqual(first.status, 0, first.err)
        let a = try XCTUnwrap(Int(first.out.trimmingCharacters(in: .whitespacesAndNewlines)))
        let b = try XCTUnwrap(Int(second.out.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(a, 1, "no counter yet: the first build is 1")
        XCTAssertEqual(b, 2, "the next one is higher, however soon it comes")

        try "garbage\n".write(to: counter, atomically: true, encoding: .utf8)
        let reset = try run("make_app.sh", ["--next-build-number"], env: e)
        XCTAssertEqual(reset.out.trimmingCharacters(in: .whitespacesAndNewlines), "1", "an unreadable counter starts again")
        let text = try String(contentsOf: scripts.appendingPathComponent("make_app.sh"), encoding: .utf8)
        XCTAssertTrue(text.contains("BUILD_NUMBER=\"$(next_build_number)\""), "the build uses the same counter")
        let ignore = try String(contentsOf: packageRoot.appendingPathComponent(".gitignore"), encoding: .utf8)
        XCTAssertTrue(ignore.split(separator: "\n").contains(".build-number"), "the counter stays local")
    }

    /// A config file that holds something other than a whole SHA-1 of a listed identity (a stray
    /// "1" matches the listing's "1)"; a name or a prefix matches part of a line) falls back.
    func testAConfigFileThatIsNotAWholeListedHashFallsBack() throws {
        let dir = makeTempDir()
        _ = try fakeTool("security", output: "  1) \(sha) \"Monocle Local Signing\"\n     1 valid identities found", in: dir)
        let config = dir.appendingPathComponent("signing-identity")
        for value in ["1", "Monocle", String(sha.prefix(12)), sha + "00"] {
            try "\(value)\n".write(to: config, atomically: true, encoding: .utf8)
            let r = try run("make_app.sh", ["--print-identity"],
                            env: env(path: dir, ["MONOCLE_SIGNING_IDENTITY_FILE": config.path, "MONOCLE_SIGN_IDENTITY": "ABCD"]))
            XCTAssertEqual(r.status, 0, r.err)
            XCTAssertEqual(r.out.trimmingCharacters(in: .whitespacesAndNewlines), "ABCD", value)
            XCTAssertTrue(r.err.contains("not a valid code-signing identity"), value)
        }
        try "\(sha.lowercased())\n".write(to: config, atomically: true, encoding: .utf8)
        let lower = try run("make_app.sh", ["--print-identity"], env: env(path: dir, ["MONOCLE_SIGNING_IDENTITY_FILE": config.path]))
        XCTAssertEqual(lower.out.trimmingCharacters(in: .whitespacesAndNewlines), sha.lowercased(), "case does not matter")
    }

    /// No config file and no variable: an identity named "Monocle Local Signing" in the keychain is used.
    func testTheIdentityIsFoundByNameWhenNothingNamesIt() throws {
        let dir = makeTempDir()
        let other = "FEDCBA9876543210FEDCBA9876543210FEDCBA98"
        _ = try fakeTool("security", output: "  1) \(other) \"Apple Development: Someone\"\n  2) \(sha) \"Monocle Local Signing\"\n     2 valid identities found", in: dir)
        let absent = dir.appendingPathComponent("absent").path
        let r = try run("make_app.sh", ["--print-identity"], env: env(path: dir, ["MONOCLE_SIGNING_IDENTITY_FILE": absent]))
        XCTAssertEqual(r.out.trimmingCharacters(in: .whitespacesAndNewlines), sha)
        XCTAssertFalse(r.err.contains("ad hoc"))
        let variable = try run("make_app.sh", ["--print-identity"],
                               env: env(path: dir, ["MONOCLE_SIGNING_IDENTITY_FILE": absent, "MONOCLE_SIGN_IDENTITY": other]))
        XCTAssertEqual(variable.out.trimmingCharacters(in: .whitespacesAndNewlines), other, "the variable still overrides")
    }

    // MARK: make_signing_identity.sh

    func testTheDryRunPrintsEveryStepAndRunsNothing() throws {
        let dir = makeTempDir()
        let openssl = try fakeTool("openssl", output: "LibreSSL 3.3.6", in: dir)
        let security = try fakeTool("security", output: "", in: dir)
        let config = dir.appendingPathComponent("signing-identity")
        let keychain = dir.appendingPathComponent("test.keychain-db")
        let r = try run("make_signing_identity.sh", ["--dry-run", "--config", config.path, "--keychain", keychain.path],
                        env: env(path: dir, ["MONOCLE_OPENSSL": dir.appendingPathComponent("openssl").path,
                                             "MONOCLE_SECURITY": dir.appendingPathComponent("security").path]))
        XCTAssertEqual(r.status, 0, r.err)
        for step in ["req -x509", "extendedKeyUsage codeSigning", "pkcs12 -export", "import", "-T /usr/bin/codesign",
                     "add-trusted-cert -r trustRoot -p codeSign -k \(keychain.path)", "write the SHA-1 to \(config.path)",
                     "CN=Monocle Local Signing"] {
            XCTAssertTrue(r.out.contains(step), "plans \(step)")
        }
        XCTAssertEqual(try String(contentsOf: openssl, encoding: .utf8), "version\n", "openssl was only asked its version")
        XCTAssertFalse(r.out.contains("-legacy"), "LibreSSL has no -legacy and needs none")
        XCTAssertFalse(FileManager.default.fileExists(atPath: security.path), "security never ran")
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path), "nothing was written")
        XCTAssertFalse(FileManager.default.fileExists(atPath: keychain.path))
    }

    /// OpenSSL 3 writes a PKCS#12 that `security import` rejects unless asked for the legacy form.
    func testOpenSSL3GetsTheLegacyPKCS12() throws {
        let dir = makeTempDir()
        _ = try fakeTool("openssl", output: "OpenSSL 3.4.0 22 Oct 2024 (Library: OpenSSL 3.4.0 22 Oct 2024)", in: dir)
        let security = try fakeTool("security", output: "", in: dir)
        let r = try run("make_signing_identity.sh", ["--dry-run", "--config", dir.appendingPathComponent("c").path,
                                                     "--keychain", dir.appendingPathComponent("k").path],
                        env: env(path: dir, ["MONOCLE_OPENSSL": dir.appendingPathComponent("openssl").path,
                                             "MONOCLE_SECURITY": dir.appendingPathComponent("security").path]))
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertTrue(r.out.contains("pkcs12 -export -legacy -inkey"), r.out)
        XCTAssertFalse(FileManager.default.fileExists(atPath: security.path), "security never ran")
    }
}
