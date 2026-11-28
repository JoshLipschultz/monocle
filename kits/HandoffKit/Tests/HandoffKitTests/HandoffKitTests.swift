// HandoffKit tests. Nothing here opens a URL, launches an app, touches a
// pasteboard or reads outside a temporary directory. Expected URL strings are
// hand-written literals, never computed with the kit's own encoder.

import Foundation
import Testing
import HandoffKit

private let claudeTextPrefix = "claude://claude.ai/new?q="   // 25 bytes

private func build(
    _ intent: HandoffIntent, _ app: HandoffApp,
    limits: HandoffLimits = .default, unconfirmed: Bool = false
) throws -> HandoffResult {
    try HandoffBuilder(limits: limits, allowsUnconfirmedRoutes: unconfirmed).build(intent, for: app)
}

/// Decodes query items with Foundation, independently of the kit's encoder.
private func queryItems(_ result: HandoffResult) throws -> [URLQueryItem] {
    let url = try #require(result.plan.url)
    return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
}

private func sampleIntent(_ kind: HandoffIntentKind) -> HandoffIntent {
    switch kind {
    case .newChatWithText: return .newChat(text: "hello")
    case .newBlankChat: return .newChat(text: nil)
    case .sendItems: return .sendItems(files: ["/tmp/a.txt"], folders: ["/tmp/dir"])
    case .newCodeSession: return .newCodeSession(folder: "/tmp/dir")
    case .openApp: return .openApp
    case .newTemporaryChat: return .newTemporaryChat
    }
}

// MARK: - Claude text

@Suite("Claude: new chat with text")
struct ClaudeTextTests {
    @Test(arguments: [
        ("hello", "claude://claude.ai/new?q=hello"),
        ("hello world", "claude://claude.ai/new?q=hello%20world"),
        ("a b&c+d#e%f\né☃", "claude://claude.ai/new?q=a%20b%26c%2Bd%23e%25f%0A%C3%A9%E2%98%83"),
        ("1+1=2?", "claude://claude.ai/new?q=1%2B1%3D2%3F"),
        ("😀", "claude://claude.ai/new?q=%F0%9F%98%80"),
        ("line1\r\nline2\ttab", "claude://claude.ai/new?q=line1%0D%0Aline2%09tab"),
        ("https://example.com/a?b=c&d=e#f", "claude://claude.ai/new?q=https%3A%2F%2Fexample.com%2Fa%3Fb%3Dc%26d%3De%23f"),
        ("A-Z_a.z~09", "claude://claude.ai/new?q=A-Z_a.z~09"),
        ("%20 already", "claude://claude.ai/new?q=%2520%20already"),
        ("\"quotes\" <tags> {x} [y] |z| \\ ^ `", "claude://claude.ai/new?q=%22quotes%22%20%3Ctags%3E%20%7Bx%7D%20%5By%5D%20%7Cz%7C%20%5C%20%5E%20%60"),
        ("日本語", "claude://claude.ai/new?q=%E6%97%A5%E6%9C%AC%E8%AA%9E"),
        ("  padded  ", "claude://claude.ai/new?q=%20%20padded%20%20"),
        ("a\u{0}b", "claude://claude.ai/new?q=a%00b"),
        ("\u{FEFF}hi", "claude://claude.ai/new?q=%EF%BB%BFhi"),
        // Decomposed e + combining acute stays decomposed: no normalisation.
        ("e\u{301}", "claude://claude.ai/new?q=e%CC%81"),
    ])
    func exactURL(text: String, expected: String) throws {
        let result = try build(.newChat(text: text), .claude)
        #expect(result.urlString == expected)
        #expect(result.plan == .openURL(try #require(URL(string: expected))))
        #expect(result.route == .claudeNewChatWithText)
        #expect(result.app == .claude)
        #expect(result.truncation == nil)
        #expect(result.plan.clipboardText == nil)
        // Round trip through Foundation's own decoder.
        let items = try queryItems(result)
        #expect(items.count == 1)
        #expect(items.first?.name == "q")
        // Foundation's percent-decoder drops a leading BOM, so compare without it;
        // the exact string above already pins the BOM in the URL.
        func withoutBOM(_ s: String) -> [Unicode.Scalar] { s.unicodeScalars.filter { $0 != "\u{FEFF}" } }
        #expect(withoutBOM(try #require(items.first?.value)) == withoutBOM(text))
    }

    @Test(arguments: ["", " ", "\n\t  \r\n", "\u{00A0}\u{2003}", "\u{0}", "\u{200B}\u{FEFF}", "\u{1}\u{7F}"])
    func emptyOrInvisibleTextIsRefused(text: String) {
        #expect(throws: HandoffError.emptyText) { try build(.newChat(text: text), .claude) }
        #expect(throws: HandoffError.emptyText) { try build(.newChat(text: text), .gemini) }
    }

    @Test func singleVisibleCharacterAmongInvisiblesIsAccepted() throws {
        #expect(try build(.newChat(text: " \u{200B}x"), .claude).urlString == "claude://claude.ai/new?q=%20%E2%80%8Bx")
        // An emoji with a variation selector is visible content.
        #expect(try build(.newChat(text: "\u{2764}\u{FE0F}"), .claude).urlString
                == "claude://claude.ai/new?q=%E2%9D%A4%EF%B8%8F")
    }
}

// MARK: - Truncation

@Suite("Truncation and limits")
struct TruncationTests {
    @Test func exactlyAtLimitIsNotTruncated() throws {
        let result = try build(.newChat(text: String(repeating: "a", count: 14_000)), .claude)
        #expect(result.truncation == nil)
        #expect(result.urlString?.utf8.count == 25 + 14_000)
    }

    @Test func oneOverLimitIsTruncatedAndReported() throws {
        let result = try build(.newChat(text: String(repeating: "a", count: 14_000) + "b"), .claude)
        #expect(result.truncation == HandoffTruncation(originalLength: 14_001, keptLength: 14_000, reason: .textLength))
        #expect(result.truncation?.droppedLength == 1)
        #expect(result.urlString == claudeTextPrefix + String(repeating: "a", count: 14_000))
    }

    /// The limit counts UTF-16 units, not bytes: 14,000 two-byte characters fit.
    @Test func limitCountsUTF16UnitsNotBytes() throws {
        let fits = try build(.newChat(text: String(repeating: "é", count: 14_000)), .claude)
        #expect(fits.truncation == nil)
        #expect(fits.urlString?.utf8.count == 25 + 14_000 * 6)

        let over = try build(.newChat(text: String(repeating: "é", count: 14_001)), .claude)
        #expect(over.truncation == HandoffTruncation(originalLength: 14_001, keptLength: 14_000, reason: .textLength))
        #expect(over.urlString?.utf8.count == 25 + 14_000 * 6)
    }

    @Test func emojiStraddlingTheLimitIsDroppedWhole() throws {
        let text = String(repeating: "a", count: 13_999) + "😀"   // 14,001 units
        let result = try build(.newChat(text: text), .claude)
        #expect(result.truncation == HandoffTruncation(originalLength: 14_001, keptLength: 13_999, reason: .textLength))
        #expect(result.truncation?.droppedLength == 2)
        #expect(result.urlString == claudeTextPrefix + String(repeating: "a", count: 13_999))
    }

    @Test func emojiEndingExactlyAtTheLimitIsKept() throws {
        let text = String(repeating: "a", count: 13_998) + "😀"   // 14,000 units
        let result = try build(.newChat(text: text), .claude)
        #expect(result.truncation == nil)
        #expect(result.urlString == claudeTextPrefix + String(repeating: "a", count: 13_998) + "%F0%9F%98%80")
    }

    @Test func carriageReturnLineFeedIsNotSplit() throws {
        let text = String(repeating: "a", count: 13_999) + "\r\nb"   // 14,002 units
        let result = try build(.newChat(text: text), .claude)
        #expect(result.truncation == HandoffTruncation(originalLength: 14_002, keptLength: 13_999, reason: .textLength))
        #expect(result.urlString?.hasSuffix("a") == true)
        #expect(result.urlString?.contains("%0D") == false)
    }

    @Test func familyEmojiClusterIsNotSplit() throws {
        let family = "👨‍👩‍👧"   // 3 emoji joined by 2 ZWJ: 8 UTF-16 units, one grapheme
        #expect(family.utf16.count == 8)
        let limits = HandoffLimits(maxTextLength: 5, maxURLLength: nil)
        let result = try build(.newChat(text: "ab" + family + "c"), .claude, limits: limits)
        #expect(result.urlString == "claude://claude.ai/new?q=ab")
        #expect(result.truncation == HandoffTruncation(originalLength: 11, keptLength: 2, reason: .textLength))
    }

    @Test func urlLengthLimitCutsBetweenCharactersNeverInsideAnEscape() throws {
        // Budget for the encoded text is maxURLLength - 25.
        let six = try build(.newChat(text: "ab cd"), .claude, limits: HandoffLimits(maxTextLength: nil, maxURLLength: 31))
        #expect(six.urlString == "claude://claude.ai/new?q=ab%20c")
        #expect(six.truncation == HandoffTruncation(originalLength: 5, keptLength: 4, reason: .urlLength))

        // Budgets 2, 3 and 4 all stop before the 3-byte "%20".
        for max in [27, 28, 29] {
            let cut = try build(.newChat(text: "ab cd"), .claude, limits: HandoffLimits(maxTextLength: nil, maxURLLength: max))
            #expect(cut.urlString == "claude://claude.ai/new?q=ab")
            #expect(cut.truncation == HandoffTruncation(originalLength: 5, keptLength: 2, reason: .urlLength))
        }

        let exact = try build(.newChat(text: "ab cd"), .claude, limits: HandoffLimits(maxTextLength: nil, maxURLLength: 32))
        #expect(exact.urlString == "claude://claude.ai/new?q=ab%20cd")
        #expect(exact.truncation == nil)
    }

    @Test func urlLimitIsNeverExceeded() throws {
        let text = String(repeating: "né 😀&", count: 200)
        for max in [26, 40, 99, 100, 101, 500, 2_000] {
            let result = try build(.newChat(text: text), .claude, limits: HandoffLimits(maxTextLength: nil, maxURLLength: max))
            let string = try #require(result.urlString)
            #expect(string.utf8.count <= max)
            let kept = try #require(try queryItems(result).first?.value)
            #expect(text.hasPrefix(kept))
            #expect(result.truncation?.keptLength == kept.utf16.count)
            #expect(result.truncation?.originalLength == text.utf16.count)
        }
    }

    @Test func whicheverLimitBitesFirstIsReported() throws {
        let text = String(repeating: "a", count: 10)
        let byText = try build(.newChat(text: text), .claude, limits: HandoffLimits(maxTextLength: 3, maxURLLength: 25 + 5))
        #expect(byText.truncation?.reason == .textLength)
        #expect(byText.urlString == "claude://claude.ai/new?q=aaa")
        let byURL = try build(.newChat(text: text), .claude, limits: HandoffLimits(maxTextLength: 5, maxURLLength: 25 + 3))
        #expect(byURL.truncation?.reason == .urlLength)
        #expect(byURL.urlString == "claude://claude.ai/new?q=aaa")
    }

    @Test(arguments: [
        HandoffLimits(maxTextLength: 0, maxURLLength: nil),
        HandoffLimits(maxTextLength: -5, maxURLLength: nil),
        HandoffLimits(maxTextLength: .min, maxURLLength: nil),
        HandoffLimits(maxTextLength: nil, maxURLLength: 25),
        HandoffLimits(maxTextLength: nil, maxURLLength: 24),
        HandoffLimits(maxTextLength: nil, maxURLLength: 0),
        HandoffLimits(maxTextLength: nil, maxURLLength: -1),
        HandoffLimits(maxTextLength: nil, maxURLLength: .min),
        HandoffLimits(maxTextLength: .min, maxURLLength: .min),
        HandoffLimits(maxTextLength: 1, maxURLLength: 27),   // "é" is 1 unit but 6 encoded bytes
    ])
    func limitsTooSmallThrowInsteadOfTrapping(limits: HandoffLimits) {
        #expect(throws: HandoffError.textDoesNotFit) { try build(.newChat(text: "é!"), .claude, limits: limits) }
    }

    @Test func hugeAndAbsentLimitsBuild() throws {
        let text = String(repeating: "x", count: 20_000)
        for limits in [HandoffLimits.unlimited, HandoffLimits(maxTextLength: .max, maxURLLength: .max)] {
            let result = try build(.newChat(text: text), .claude, limits: limits)
            #expect(result.truncation == nil)
            #expect(result.urlString?.utf8.count == 25 + 20_000)
        }
    }

    @Test func defaultLimitsAre14000UnitsAndNoURLCap() {
        #expect(HandoffLimits.default == HandoffLimits(maxTextLength: 14_000, maxURLLength: nil))
        #expect(HandoffBuilder().limits == .default)
        #expect(HandoffBuilder().allowsUnconfirmedRoutes == false)
    }

    @Test func truncationThatLeavesOnlyWhitespaceIsRefused() {
        let text = String(repeating: "\n", count: 14_000) + "question"
        #expect(throws: HandoffError.emptyText) { try build(.newChat(text: text), .claude) }
        // The same text survives when the content is inside the limit.
        let ok = String(repeating: " ", count: 13_999) + "q" + String(repeating: "z", count: 50)
        #expect((try? build(.newChat(text: ok), .claude))?.truncation?.keptLength == 14_000)
    }

    @Test func aFirstCharacterLongerThanTheLimitIsRefused() {
        let monster = "a" + String(repeating: "\u{301}", count: 14_001)
        #expect(throws: HandoffError.textDoesNotFit) { try build(.newChat(text: monster), .claude) }
    }
}

// MARK: - Claude files, folders, code

@Suite("Claude: files, folders and code sessions")
struct ClaudePathTests {
    @Test func oneFile() throws {
        let result = try build(.sendItems(files: ["/Users/me/notes.txt"], folders: []), .claude)
        #expect(result.urlString == "claude://cowork/new?file=%2FUsers%2Fme%2Fnotes.txt")
        #expect(result.route == .claudeSendItems)
        #expect(result.truncation == nil)
    }

    @Test func oneFolder() throws {
        let result = try build(.sendItems(files: [], folders: ["/Users/me/Project"]), .claude)
        #expect(result.urlString == "claude://cowork/new?folder=%2FUsers%2Fme%2FProject")
    }

    @Test func repeatedParametersKeepOrderFilesFirst() throws {
        let result = try build(
            .sendItems(files: ["/a/1.txt", "/a/2.txt", "/a/1.txt"], folders: ["/b", "/c d"]), .claude)
        #expect(result.urlString
                == "claude://cowork/new?file=%2Fa%2F1.txt&file=%2Fa%2F2.txt&file=%2Fa%2F1.txt&folder=%2Fb&folder=%2Fc%20d")
        let items = try queryItems(result)
        #expect(items == [
            URLQueryItem(name: "file", value: "/a/1.txt"),
            URLQueryItem(name: "file", value: "/a/2.txt"),
            URLQueryItem(name: "file", value: "/a/1.txt"),
            URLQueryItem(name: "folder", value: "/b"),
            URLQueryItem(name: "folder", value: "/c d"),
        ])
    }

    @Test(arguments: [
        ("/Users/me/My File.txt", "%2FUsers%2Fme%2FMy%20File.txt"),
        ("/Users/me/Résumé – 履歴書.pdf", "%2FUsers%2Fme%2FR%C3%A9sum%C3%A9%20%E2%80%93%20%E5%B1%A5%E6%AD%B4%E6%9B%B8.pdf"),
        ("/tmp/a&b=c+d#e%20f?.txt", "%2Ftmp%2Fa%26b%3Dc%2Bd%23e%2520f%3F.txt"),
        ("/tmp/~not-home/x", "%2Ftmp%2F~not-home%2Fx"),
        ("/tmp/trailing/", "%2Ftmp%2Ftrailing%2F"),
        ("/", "%2F"),
        ("/tmp/new\nline", "%2Ftmp%2Fnew%0Aline"),
        // Decomposed form, as HFS-era file names use, is not normalised.
        ("/tmp/cafe\u{301}", "%2Ftmp%2Fcafe%CC%81"),
        ("/tmp/../etc/./x", "%2Ftmp%2F..%2Fetc%2F.%2Fx"),
    ])
    func pathEncoding(path: String, encoded: String) throws {
        let file = try build(.sendItems(files: [path], folders: []), .claude)
        #expect(file.urlString == "claude://cowork/new?file=" + encoded)
        #expect(try queryItems(file).first?.value?.unicodeScalars.elementsEqual(path.unicodeScalars) == true)

        let code = try build(.newCodeSession(folder: path), .claude)
        #expect(code.urlString == "claude://code/new?folder=" + encoded)
        #expect(code.route == .claudeCodeSession)
        #expect(try queryItems(code) .first?.name == "folder")
    }

    @Test func codeSession() throws {
        let result = try build(.newCodeSession(folder: "/Users/me/dev/my app"), .claude)
        #expect(result.urlString == "claude://code/new?folder=%2FUsers%2Fme%2Fdev%2Fmy%20app")
        #expect(result.plan == .openURL(try #require(URL(string: "claude://code/new?folder=%2FUsers%2Fme%2Fdev%2Fmy%20app"))))
    }

    @Test(arguments: [
        ("", HandoffPathProblem.empty),
        ("~", .tildeNotExpanded),
        ("~/Documents/a.txt", .tildeNotExpanded),
        ("~other/a.txt", .tildeNotExpanded),
        ("relative/path", .relative),
        ("./a", .relative),
        ("../a", .relative),
        (" /leading-space", .relative),
        ("file:///tmp/a", .relative),
        ("/tmp/a\u{0}b", .containsNUL),
        ("\u{0}", .containsNUL),
    ])
    func badPathsAreRefused(path: String, problem: HandoffPathProblem) {
        let expected = HandoffError.invalidPath(path, problem)
        #expect(throws: expected) { try build(.sendItems(files: [path], folders: []), .claude) }
        #expect(throws: expected) { try build(.sendItems(files: [], folders: [path]), .claude) }
        #expect(throws: expected) { try build(.newCodeSession(folder: path), .claude) }
    }

    @Test func oneBadPathAmongGoodOnesRefusesTheWholeHandoff() {
        #expect(throws: HandoffError.invalidPath("~/b", .tildeNotExpanded)) {
            try build(.sendItems(files: ["/a", "~/b", "/c"], folders: ["/d"]), .claude)
        }
        #expect(throws: HandoffError.invalidPath("d", .relative)) {
            try build(.sendItems(files: ["/a"], folders: ["d"]), .claude)
        }
    }

    @Test func noItemsIsRefused() {
        #expect(throws: HandoffError.noItems) { try build(.sendItems(files: [], folders: []), .claude) }
    }

    @Test func pathsAreNeverTruncated() throws {
        let long = "/" + String(repeating: "x", count: 30_000)
        let limits = HandoffLimits(maxTextLength: 10, maxURLLength: 40)
        let result = try build(.newCodeSession(folder: long), .claude, limits: limits)
        #expect(result.urlString?.utf8.count == "claude://code/new?folder=".utf8.count + 3 + 30_000)
        #expect(result.truncation == nil)
    }
}

// MARK: - App-level routes and Gemini

@Suite("App-level routes and Gemini")
struct AppRouteTests {
    @Test func geminiNewChat() throws {
        let result = try build(.newChat(text: nil), .gemini)
        #expect(result.urlString == "googlegemini://newchat")
        #expect(result.plan == .openURL(try #require(URL(string: "googlegemini://newchat"))))
        #expect(result.route == .geminiNewChat)
    }

    @Test func geminiTemporaryChat() throws {
        let result = try build(.newTemporaryChat, .gemini)
        #expect(result.urlString == "googlegemini://newtempchat")
        #expect(result.route == .geminiNewTemporaryChat)
    }

    @Test func geminiTextIsATwoStepPlanAndTheURLCarriesNoText() throws {
        let text = "What is 2+2 & why?\n#tag é"
        let result = try build(.newChat(text: text), .gemini)
        #expect(result.plan == .openURLThenPaste(
            url: try #require(URL(string: "googlegemini://newchat")), clipboardText: text))
        #expect(result.urlString == "googlegemini://newchat")
        #expect(result.plan.clipboardText == text)
        #expect(result.route == .geminiTextViaClipboard)
        #expect(result.truncation == nil)
        #expect(try queryItems(result).isEmpty)
    }

    @Test func geminiClipboardTextIsNeverTruncated() throws {
        let text = String(repeating: "é ", count: 20_000)
        let limits = HandoffLimits(maxTextLength: 5, maxURLLength: 30)
        let result = try build(.newChat(text: text), .gemini, limits: limits)
        #expect(result.plan.clipboardText == text)
        #expect(result.truncation == nil)
        #expect(result.urlString == "googlegemini://newchat")
    }

    @Test func openAppIsALaunchByBundleIdentifierWithNoURL() throws {
        let claude = try build(.openApp, .claude)
        #expect(claude.plan == .launchApp(bundleIdentifier: "com.anthropic.claudefordesktop"))
        #expect(claude.urlString == nil)
        #expect(claude.plan.url == nil)
        #expect(claude.route == .claudeLaunch)
        let gemini = try build(.openApp, .gemini)
        #expect(gemini.plan == .launchApp(bundleIdentifier: "com.google.GeminiMacOS"))
        #expect(gemini.route == .geminiLaunch)
    }

    @Test func claudeBlankChatIsUnconfirmedAndOptIn() throws {
        #expect(throws: HandoffError.unconfirmedRoute(.claudeNewBlankChat)) { try build(.newChat(text: nil), .claude) }
        let result = try build(.newChat(text: nil), .claude, unconfirmed: true)
        #expect(result.urlString == "claude://claude.ai/new")
        #expect(result.route == .claudeNewBlankChat)
    }

    @Test func unsupportedAndUnbuildableCombinations() {
        #expect(throws: HandoffError.unsupported(app: .claude, intent: .newTemporaryChat)) {
            try build(.newTemporaryChat, .claude, unconfirmed: true)
        }
        #expect(throws: HandoffError.unsupported(app: .gemini, intent: .newCodeSession)) {
            try build(.newCodeSession(folder: "/tmp"), .gemini, unconfirmed: true)
        }
        // attachfile exists but its parameters are unknown: never built, even on opt-in.
        for allow in [false, true] {
            #expect(throws: HandoffError.unconfirmedRoute(.geminiAttachFile)) {
                try build(.sendItems(files: ["/tmp/a"], folders: []), .gemini, unconfirmed: allow)
            }
        }
    }

    /// Every (app, intent) pair either builds or throws one of the two typed
    /// "no route" errors; nothing traps.
    @Test func everyPairBuildsOrThrowsATypedError() {
        for app in HandoffApp.allCases {
            for kind in HandoffIntentKind.allCases {
                for allow in [false, true] {
                    do {
                        let result = try build(sampleIntent(kind), app, unconfirmed: allow)
                        #expect(result.app == app)
                        let capability = HandoffCapabilities.capability(for: result.route)
                        #expect(capability.app == app)
                        #expect(capability.intent == kind)
                        #expect(capability.isBuildable)
                        #expect(allow || capability.isConfirmed)
                        #expect(HandoffCapabilities.route(for: kind, app: app) == result.route)
                    } catch HandoffError.unsupported(let a, let k) {
                        #expect(a == app && k == kind)
                        #expect(HandoffCapabilities.route(for: kind, app: app) == nil)
                    } catch HandoffError.unconfirmedRoute(let route) {
                        #expect(!HandoffCapabilities.capability(for: route).isOfferable)
                    } catch {
                        Issue.record("unexpected error \(error) for \(app) \(kind)")
                    }
                }
            }
        }
    }

    @Test func appConstants() {
        #expect(HandoffApp.claude.bundleIdentifier == "com.anthropic.claudefordesktop")
        #expect(HandoffApp.gemini.bundleIdentifier == "com.google.GeminiMacOS")
        #expect(HandoffApp.claude.displayName == "Claude")
        #expect(HandoffApp.gemini.displayName == "Gemini")
    }

    @Test func intentKinds() {
        #expect(HandoffIntent.newChat(text: nil).kind == .newBlankChat)
        #expect(HandoffIntent.newChat(text: "").kind == .newChatWithText)
        #expect(HandoffIntent.sendItems(files: [], folders: []).kind == .sendItems)
        #expect(HandoffIntent.newCodeSession(folder: "").kind == .newCodeSession)
        #expect(HandoffIntent.openApp.kind == .openApp)
        #expect(HandoffIntent.newTemporaryChat.kind == .newTemporaryChat)
    }

    /// The kit only ever emits these schemes and hosts.
    @Test func onlyKnownSchemesAreEmitted() throws {
        for app in HandoffApp.allCases {
            for kind in HandoffIntentKind.allCases {
                guard let url = (try? build(sampleIntent(kind), app, unconfirmed: true))?.plan.url else { continue }
                switch app {
                case .claude:
                    #expect(url.scheme == "claude")
                    #expect(["claude.ai", "cowork", "code"].contains(try #require(url.host())))
                    #expect(url.path() == "/new")
                case .gemini:
                    #expect(url.scheme == "googlegemini")
                    #expect(["newchat", "newtempchat"].contains(try #require(url.host())))
                }
            }
        }
    }
}

// MARK: - Percent-encoding

@Suite("Percent-encoding")
struct PercentEncodingTests {
    @Test func everyASCIIByte() {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        let hex = Array("0123456789ABCDEF")
        for byte in UInt8(0)...UInt8(127) {
            let input = String(UnicodeScalar(byte))
            let expected = unreserved.contains(byte)
                ? input
                : "%" + String(hex[Int(byte >> 4)]) + String(hex[Int(byte & 15)])
            #expect(PercentEncoding.encode(input) == expected)
            #expect(PercentEncoding.encodedLength(input) == expected.utf8.count)
        }
    }

    @Test(arguments: [
        ("", ""),
        (" ", "%20"),
        ("+", "%2B"), ("&", "%26"), ("#", "%23"), ("%", "%25"), ("=", "%3D"), ("/", "%2F"), ("?", "%3F"),
        ("\n", "%0A"), ("\r\n", "%0D%0A"),
        ("é", "%C3%A9"), ("€", "%E2%82%AC"), ("😀", "%F0%9F%98%80"),
        ("\u{FFFD}", "%EF%BF%BD"), ("\u{10FFFF}", "%F4%8F%BF%BF"),
    ])
    func knownValues(input: String, expected: String) {
        #expect(PercentEncoding.encode(input) == expected)
        #expect(PercentEncoding.encodedLength(input) == expected.utf8.count)
        #expect(expected.removingPercentEncoding == input)
    }

    @Test func substringsAndBridgedStringsEncodeTheSame() {
        let whole = "xx a&b é yy"
        let middle = whole.dropFirst(3).dropLast(3)
        #expect(PercentEncoding.encode(middle) == "a%26b%20%C3%A9")
        let bridged = NSString(string: "a&b é") as String
        #expect(PercentEncoding.encode(bridged) == "a%26b%20%C3%A9")
    }

    /// A lone surrogate cannot exist in a Swift String: it arrives as U+FFFD.
    @Test func malformedUTF16BecomesReplacementCharacter() {
        let broken = String(decoding: [0x0061, 0xD800, 0x0062] as [UInt16], as: UTF16.self)
        #expect(PercentEncoding.encode(broken) == "a%EF%BF%BDb")
        let brokenBytes = String(decoding: [0x61, 0xFF, 0x62] as [UInt8], as: UTF8.self)
        #expect(PercentEncoding.encode(brokenBytes) == "a%EF%BF%BDb")
    }

    @Test func outputIsAcceptedUnchangedByURL() throws {
        let nasty = "a b&c+d#e%f\n\"<>{}|\\^`[]é😀\u{0}\u{7F}"
        let string = "claude://claude.ai/new?q=" + PercentEncoding.encode(nasty)
        #expect(try #require(URL(string: string)).absoluteString == string)
    }
}

// MARK: - Capability table

@Suite("Capability table")
struct CapabilityTests {
    @Test func exactlyOneRowPerRoute() {
        #expect(HandoffCapabilities.all.count == HandoffRoute.allCases.count)
        #expect(Set(HandoffCapabilities.all.map(\.route)) == Set(HandoffRoute.allCases))
        for route in HandoffRoute.allCases {
            #expect(HandoffCapabilities.capability(for: route).route == route)
        }
    }

    @Test func statuses() {
        func status(_ route: HandoffRoute) -> HandoffRouteStatus { HandoffCapabilities.capability(for: route).status }
        #expect(status(.claudeNewChatWithText) == .confirmedByStaticInspection)
        #expect(status(.claudeSendItems) == .confirmedByStaticInspection)
        #expect(status(.claudeCodeSession) == .confirmedByStaticInspection)
        #expect(status(.claudeNewBlankChat) == .unconfirmed)
        #expect(status(.claudeLaunch) == .systemLaunch)
        #expect(status(.geminiNewChat) == .confirmedByStaticInspection)
        #expect(status(.geminiNewTemporaryChat) == .confirmedByStaticInspection)
        #expect(status(.geminiTextViaClipboard) == .confirmedByStaticInspection)
        #expect(status(.geminiLaunch) == .systemLaunch)
        #expect(status(.geminiPromptByURL) == .unconfirmed)
        #expect(status(.geminiAttachFile) == .unconfirmed)
        #expect(status(.geminiConversation) == .confirmedByStaticInspection)
        #expect(status(.geminiTarget) == .confirmedByStaticInspection)
    }

    /// `isConfirmed` alone is not "show it": two confirmed Gemini navigation
    /// routes cannot be built. `isOfferable` is the filter for hosts.
    @Test func offerableIsConfirmedAndBuildable() {
        let offerable = Set(HandoffCapabilities.all.filter(\.isOfferable).map(\.route))
        #expect(offerable == [
            .claudeNewChatWithText, .claudeSendItems, .claudeCodeSession, .claudeLaunch,
            .geminiNewChat, .geminiNewTemporaryChat, .geminiTextViaClipboard, .geminiLaunch,
        ])
        for row in HandoffCapabilities.all {
            #expect(row.isOfferable == (row.isConfirmed && row.isBuildable))
            #expect(row.isConfirmed == (row.status != .unconfirmed))
        }
        let conversation = HandoffCapabilities.capability(for: .geminiConversation)
        #expect(conversation.isConfirmed && !conversation.isBuildable && !conversation.isOfferable)
        let target = HandoffCapabilities.capability(for: .geminiTarget)
        #expect(target.isConfirmed && !target.isOfferable)
    }

    @Test func rowsAreSelfConsistent() {
        for row in HandoffCapabilities.all {
            #expect(!row.pattern.isEmpty)
            #expect(!row.note.isEmpty)
            #expect(row.route.rawValue.hasPrefix(row.app.rawValue))
            if row.intent == nil { #expect(!row.isBuildable) }
        }
        // At most one buildable route per (app, intent), so route(for:) is unambiguous.
        var seen = Set<String>()
        for row in HandoffCapabilities.all where row.isBuildable {
            let key = "\(row.app.rawValue)/\(row.intent?.rawValue ?? "-")"
            #expect(seen.insert(key).inserted, "two buildable routes for \(key)")
        }
    }

    @Test func routeLookup() {
        #expect(HandoffCapabilities.route(for: .newChatWithText, app: .claude) == .claudeNewChatWithText)
        #expect(HandoffCapabilities.route(for: .newChatWithText, app: .gemini) == .geminiTextViaClipboard)
        #expect(HandoffCapabilities.route(for: .sendItems, app: .gemini) == .geminiAttachFile)
        #expect(HandoffCapabilities.route(for: .newTemporaryChat, app: .claude) == nil)
        #expect(HandoffCapabilities.route(for: .newCodeSession, app: .gemini) == nil)
    }
}

// MARK: - Action catalogue

@Suite("Action catalogue")
struct CatalogTests {
    private func ids(_ subject: HandoffSubject, _ availability: HandoffAvailability, unconfirmed: Bool = false) -> [String] {
        HandoffCatalog.actions(for: subject, availability: availability, includeUnconfirmed: unconfirmed).map(\.id)
    }

    @Test func titlesAndSubtitles() {
        let expected: [String: (String, String)] = [
            "handoff.claude.ask": ("Ask Claude…", "Opens a new chat with your text filled in. Press Return in Claude to send it."),
            "handoff.gemini.ask": ("Ask Gemini…", "Copies your text, replacing the clipboard, and opens a new chat. Press ⌘V, then Return."),
            "handoff.claude.send": ("Send to Claude", "Hands the selection to a new Cowork task in Claude."),
            "handoff.claude.code": ("Open in Claude Code", "Starts a new Code session on this folder in Claude."),
            "handoff.claude.newchat": ("New Claude chat", "Opens a new, empty chat in Claude."),
            "handoff.claude.open": ("Open Claude", "Brings Claude to the front."),
            "handoff.gemini.newchat": ("New Gemini chat", "Opens a new, empty chat in Gemini."),
            "handoff.gemini.tempchat": ("New temporary Gemini chat", "Opens a temporary chat in Gemini."),
            "handoff.gemini.open": ("Open Gemini", "Brings Gemini to the front."),
        ]
        #expect(HandoffCatalog.allActions.count == expected.count)
        for action in HandoffCatalog.allActions {
            let pair = expected[action.id]
            #expect(pair?.0 == action.title, "title of \(action.id)")
            #expect(pair?.1 == action.subtitle, "subtitle of \(action.id)")
        }
        #expect(Set(HandoffCatalog.allActions.map(\.id)).count == expected.count)
    }

    @Test func subjectsWithEverythingInstalled() {
        #expect(ids(.text, .all) == ["handoff.claude.ask", "handoff.gemini.ask"])
        #expect(ids(.files, .all) == ["handoff.claude.send"])
        #expect(ids(.folder, .all) == ["handoff.claude.send", "handoff.claude.code"])
        // "New Claude chat" is unconfirmed, so hidden by default.
        #expect(ids(.none, .all) == ["handoff.claude.open", "handoff.gemini.newchat", "handoff.gemini.tempchat", "handoff.gemini.open"])
        #expect(ids(.none, .all, unconfirmed: true)
                == ["handoff.claude.newchat", "handoff.claude.open", "handoff.gemini.newchat", "handoff.gemini.tempchat", "handoff.gemini.open"])
    }

    @Test func availabilityFilters() {
        let claudeOnly = HandoffAvailability(claude: true, gemini: false)
        let geminiOnly = HandoffAvailability(claude: false, gemini: true)
        #expect(ids(.text, claudeOnly) == ["handoff.claude.ask"])
        #expect(ids(.text, geminiOnly) == ["handoff.gemini.ask"])
        #expect(ids(.files, geminiOnly) == [])
        #expect(ids(.folder, geminiOnly) == [])
        #expect(ids(.none, claudeOnly) == ["handoff.claude.open"])
        #expect(ids(.none, geminiOnly) == ["handoff.gemini.newchat", "handoff.gemini.tempchat", "handoff.gemini.open"])
        for subject in HandoffSubject.allCases {
            #expect(ids(subject, .none, unconfirmed: true) == [])
        }
    }

    /// Every action builds, on its own app, through the route it names; and
    /// nothing the catalogue shows by default is unbuildable.
    @Test func everyActionBuildsThroughItsRoute() throws {
        for action in HandoffCatalog.allActions {
            let capability = HandoffCapabilities.capability(for: action.route)
            #expect(capability.app == action.app)
            #expect(capability.intent == action.intent)
            #expect(capability.isBuildable)
            let result = try build(sampleIntent(action.intent), action.app, unconfirmed: true)
            #expect(result.route == action.route, "\(action.id)")
        }
        for subject in HandoffSubject.allCases {
            for action in HandoffCatalog.actions(for: subject, availability: .all) {
                #expect(HandoffCapabilities.capability(for: action.route).isOfferable)
                // Shown by default means buildable without opting in.
                #expect((try? build(sampleIntent(action.intent), action.app)) != nil, "\(action.id)")
            }
        }
    }

    @Test func everyActionIsReachableFromSomeSubject() {
        var reachable = Set<String>()
        for subject in HandoffSubject.allCases {
            reachable.formUnion(ids(subject, .all, unconfirmed: true))
        }
        #expect(reachable == Set(HandoffCatalog.allActions.map(\.id)))
    }
}

// MARK: - App locators

@Suite("App locators and availability")
struct LocatorTests {
    /// A fresh temporary directory, removed when the body returns.
    private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HandoffKitTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func makeApp(
        _ name: String, in directory: URL, plist: Any?, format: PropertyListSerialization.PropertyListFormat = .xml
    ) throws {
        let contents = directory.appendingPathComponent(name, isDirectory: true)
            .appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        guard let plist else { return }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    @Test func staticLocator() {
        let locator = StaticAppLocator(installed: ["com.anthropic.claudefordesktop"])
        #expect(locator.isInstalled(bundleIdentifier: "com.anthropic.claudefordesktop"))
        #expect(!locator.isInstalled(bundleIdentifier: "com.google.GeminiMacOS"))
        #expect(!locator.isInstalled(bundleIdentifier: "COM.ANTHROPIC.CLAUDEFORDESKTOP"))
        #expect(!locator.isInstalled(bundleIdentifier: ""))
        #expect(HandoffAvailability(locator: locator) == HandoffAvailability(claude: true, gemini: false))
        #expect(HandoffAvailability(locator: StaticAppLocator(installed: [])) == .none)
        #expect(HandoffAvailability(locator: StaticAppLocator(
            installed: ["com.anthropic.claudefordesktop", "com.google.GeminiMacOS"])) == .all)
    }

    @Test func availabilityLookup() {
        let availability = HandoffAvailability(claude: false, gemini: true)
        #expect(!availability.isAvailable(.claude))
        #expect(availability.isAvailable(.gemini))
    }

    @Test func directoryLocatorFindsXMLAndBinaryPlists() throws {
        try withTemporaryDirectory { root in
            try makeApp("Claude.app", in: root, plist: ["CFBundleIdentifier": "com.anthropic.claudefordesktop"])
            try makeApp("Gemini.app", in: root, plist: ["CFBundleIdentifier": "com.google.GeminiMacOS", "Other": 1], format: .binary)
            let locator = DirectoryAppLocator(searchDirectories: [root])
            #expect(locator.isInstalled(bundleIdentifier: "com.anthropic.claudefordesktop"))
            #expect(locator.isInstalled(bundleIdentifier: "com.google.GeminiMacOS"))
            #expect(!locator.isInstalled(bundleIdentifier: "com.example.absent"))
            #expect(!locator.isInstalled(bundleIdentifier: "com.google.geminimacos"))
            #expect(!locator.isInstalled(bundleIdentifier: ""))
            #expect(HandoffAvailability(locator: locator) == .all)
        }
    }

    @Test func directoryLocatorIgnoresBrokenBundles() throws {
        try withTemporaryDirectory { root in
            let wanted = "com.anthropic.claudefordesktop"
            try makeApp("NoPlist.app", in: root, plist: nil)
            try makeApp("NumberID.app", in: root, plist: ["CFBundleIdentifier": 42])
            try makeApp("EmptyID.app", in: root, plist: ["CFBundleIdentifier": ""])
            try makeApp("NoID.app", in: root, plist: ["CFBundleName": wanted])
            try makeApp("ArrayRoot.app", in: root, plist: [wanted])
            try makeApp("Garbage.app", in: root, plist: nil)
            try Data("<plist><dict><key>CFBundleIdentifier</key><string>\(wanted)".utf8)
                .write(to: root.appendingPathComponent("Garbage.app/Contents/Info.plist"))
            try makeApp("Empty.app", in: root, plist: nil)
            try Data().write(to: root.appendingPathComponent("Empty.app/Contents/Info.plist"))
            // A plain file with an .app name, and a bundle without the .app suffix.
            try Data("not a bundle".utf8).write(to: root.appendingPathComponent("File.app"))
            try makeApp("NotAnApp.bundle", in: root, plist: ["CFBundleIdentifier": wanted])
            // Info.plist is a directory.
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("DirPlist.app/Contents/Info.plist"), withIntermediateDirectories: true)

            let locator = DirectoryAppLocator(searchDirectories: [root])
            #expect(!locator.isInstalled(bundleIdentifier: wanted))
            #expect(!locator.isInstalled(bundleIdentifier: ""))
            #expect(HandoffAvailability(locator: locator) == .none)

            // A good bundle among the broken ones is still found.
            try makeApp("Good.app", in: root, plist: ["CFBundleIdentifier": wanted])
            #expect(locator.isInstalled(bundleIdentifier: wanted))
        }
    }

    @Test func directoryLocatorSearchesOneLevelOfSubfoldersOnly() throws {
        try withTemporaryDirectory { root in
            let utilities = root.appendingPathComponent("Utilities", isDirectory: true)
            let deep = utilities.appendingPathComponent("Deeper", isDirectory: true)
            try makeApp("One.app", in: utilities, plist: ["CFBundleIdentifier": "com.example.one"])
            try makeApp("Two.app", in: deep, plist: ["CFBundleIdentifier": "com.example.two"])
            // An app nested inside another app bundle is not looked at.
            try makeApp("Outer.app", in: root, plist: ["CFBundleIdentifier": "com.example.outer"])
            try makeApp("Inner.app", in: root.appendingPathComponent("Outer.app"), plist: ["CFBundleIdentifier": "com.example.inner"])
            // Hidden entries are skipped.
            try makeApp(".Hidden.app", in: root, plist: ["CFBundleIdentifier": "com.example.hidden"])

            let locator = DirectoryAppLocator(searchDirectories: [root])
            #expect(locator.isInstalled(bundleIdentifier: "com.example.one"))
            #expect(!locator.isInstalled(bundleIdentifier: "com.example.two"))
            #expect(locator.isInstalled(bundleIdentifier: "com.example.outer"))
            #expect(!locator.isInstalled(bundleIdentifier: "com.example.inner"))
            #expect(!locator.isInstalled(bundleIdentifier: "com.example.hidden"))
        }
    }

    @Test func directoryLocatorHandlesMissingAndMultipleDirectories() throws {
        try withTemporaryDirectory { root in
            let first = root.appendingPathComponent("first", isDirectory: true)
            let second = root.appendingPathComponent("second dir é", isDirectory: true)
            let missing = root.appendingPathComponent("does-not-exist", isDirectory: true)
            try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
            try makeApp("My App.app", in: second, plist: ["CFBundleIdentifier": "com.example.second"])
            let file = root.appendingPathComponent("plain-file")
            try Data().write(to: file)

            #expect(DirectoryAppLocator(searchDirectories: [missing, file, first, second])
                .isInstalled(bundleIdentifier: "com.example.second"))
            #expect(!DirectoryAppLocator(searchDirectories: [missing, file, first])
                .isInstalled(bundleIdentifier: "com.example.second"))
            #expect(!DirectoryAppLocator(searchDirectories: [])
                .isInstalled(bundleIdentifier: "com.example.second"))
        }
    }

    /// Paths only: the real directories are never scanned by the tests.
    @Test func standardDirectoriesArePathsOnly() {
        let paths = DirectoryAppLocator.standardDirectories.map(\.path)
        #expect(paths.count == 3)
        #expect(paths[0] == "/Applications")
        #expect(paths[1] == "/System/Applications")
        #expect(paths[2].hasSuffix("/Applications") && paths[2] != "/Applications")
    }
}

// MARK: - Timing (measured and printed, no thresholds)

@Suite("Timing", .serialized)
struct TimingTests {
    private func measure(_ label: String, iterations: Int, _ body: () -> Int) {
        var sink = 0
        for _ in 0..<min(iterations, 100) { sink &+= body() }   // warm up
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<iterations { sink &+= body() }
        }
        let nanoseconds = Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
        print("[HandoffKit timing] \(label): \(String(format: "%.0f", nanoseconds / Double(iterations))) ns/call over \(iterations) calls (sink \(sink))")
    }

    @Test func printTimings() {
        measure("HandoffCatalog.actions(.text) [per keystroke]", iterations: 100_000) {
            HandoffCatalog.actions(for: .text, availability: .all).count
        }
        measure("HandoffCatalog.actions(.none) [per keystroke]", iterations: 100_000) {
            HandoffCatalog.actions(for: .none, availability: .all).count
        }
        let builder = HandoffBuilder()
        let short = HandoffIntent.newChat(text: "what is the capital of France?")
        measure("build Claude text, 30 chars [on commit]", iterations: 20_000) {
            (try? builder.build(short, for: .claude))?.urlString?.utf8.count ?? 0
        }
        let long = HandoffIntent.newChat(text: String(repeating: "héllo wörld & more\n", count: 800))  // 15,200 units
        measure("build Claude text, 15,200 chars truncated to 14,000 [on commit]", iterations: 200) {
            (try? builder.build(long, for: .claude))?.urlString?.utf8.count ?? 0
        }
        let files = HandoffIntent.sendItems(
            files: (0..<20).map { "/Users/me/Some Folder/file \($0).txt" }, folders: ["/Users/me/Some Folder"])
        measure("build Claude send, 21 paths [on commit]", iterations: 20_000) {
            (try? builder.build(files, for: .claude))?.urlString?.utf8.count ?? 0
        }
        let gemini = HandoffIntent.newChat(text: String(repeating: "x", count: 14_000))
        measure("build Gemini two-step plan, 14,000 chars [on commit]", iterations: 20_000) {
            (try? builder.build(gemini, for: .gemini))?.plan.clipboardText?.utf8.count ?? 0
        }
    }
}
