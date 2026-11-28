import Foundation
import Testing
@testable import SystemCommandsKit

@Suite struct CatalogueTests {
    let catalogue = SystemCommandCatalogue.standard

    @Test func idsAreUniqueStableAndComplete() {
        let ids = catalogue.commands.map(\.id.rawValue)
        #expect(Set(ids).count == ids.count)
        #expect(Set(ids) == [
            "system.lock", "system.sleep", "system.restart", "system.shut-down", "system.log-out",
            "system.screen-saver", "system.sleep-displays", "system.empty-trash",
            "system.toggle-appearance", "system.eject-all", "system.mute", "system.unmute",
            "system.show-desktop", "system.toggle-hidden-files", "system.restart-finder",
            "system.restart-dock",
        ])
        for command in catalogue.commands {
            #expect(catalogue.command(id: command.id) == command)
        }
        #expect(catalogue.command(id: "system.nope") == nil)
    }

    @Test func everyActionHasExactlyOneCommand() {
        let actions = catalogue.commands.map(\.action)
        #expect(Set(actions) == Set(SystemAction.allCases))
        #expect(actions.count == SystemAction.allCases.count)
    }

    @Test func confirmationPolicyIsExactlyTheBrief() {
        let confirming = Set(catalogue.commands.filter(\.needsConfirmation).map(\.id))
        #expect(confirming == [.restart, .shutDown, .logOut, .emptyTrash, .ejectAll])
        #expect(catalogue.command(id: .lock)?.needsConfirmation == false)
        #expect(catalogue.command(id: .sleep)?.needsConfirmation == false)
        let destructive = Set(catalogue.commands.filter(\.isDestructive).map(\.id))
        #expect(destructive == [.restart, .shutDown, .logOut, .emptyTrash])
        // Anything destructive must confirm.
        #expect(destructive.isSubset(of: confirming))
        for command in catalogue.commands {
            if let confirmation = command.confirmation {
                #expect(!confirmation.title.isEmpty)
                #expect(!confirmation.message.isEmpty)
                #expect(!confirmation.confirmButtonTitle.isEmpty)
            }
        }
    }

    @Test func onlyEjectHasARequirement() {
        let gated = catalogue.commands.filter { $0.requirement != nil }
        #expect(gated.map(\.id) == [.ejectAll])
        #expect(gated.first?.requirement == .ejectableVolumeMounted)
    }

    @Test func metadataIsWellFormed() {
        let symbolCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.")
        for command in catalogue.commands {
            #expect(!command.title.isEmpty)
            #expect(command.title == command.title.trimmingCharacters(in: .whitespaces))
            #expect(!command.symbolName.isEmpty)
            #expect(command.symbolName.unicodeScalars.allSatisfy(symbolCharacters.contains))
            for alias in command.aliases {
                #expect(!alias.isEmpty)
                #expect(alias == alias.lowercased(), "aliases are written lowercase: \(alias)")
                #expect(alias == alias.trimmingCharacters(in: .whitespaces))
            }
            #expect(command.searchTerms.first == command.title)
        }
    }

    @Test func noPhraseBelongsToTwoCommands() {
        var owner: [[UInt8]: SystemCommandID] = [:]
        for command in catalogue.commands {
            for term in command.searchTerms {
                let folded = SystemCommandCatalogue.fold(term)
                #expect(owner[folded] == nil || owner[folded] == command.id, "\(term) is shared")
                owner[folded] = command.id
            }
        }
    }

    @Test(arguments: [
        ("lock", SystemCommandID.lock), ("lock screen", .lock),
        ("sleep", .sleep),
        ("restart", .restart), ("reboot", .restart),
        ("shut down", .shutDown), ("power off", .shutDown),
        ("log out", .logOut),
        ("screen saver", .screenSaver),
        ("sleep displays", .sleepDisplays),
        ("empty trash", .emptyTrash),
        ("toggle dark mode", .toggleAppearance), ("appearance", .toggleAppearance),
        ("eject all disks", .ejectAll),
        ("mute", .mute), ("unmute", .unmute),
        ("show desktop", .showDesktop),
        ("toggle hidden files in finder", .toggleHiddenFiles),
        ("restart finder", .restartFinder),
        ("restart dock", .restartDock),
    ])
    func briefPhraseIsAnExactTopHit(phrase: String, id: SystemCommandID) {
        let hits = catalogue.search(phrase)
        #expect(hits.first?.command.id == id)
        #expect(hits.first?.tier == .exact)
    }

    @Test func duplicateIDsKeepTheFirst() {
        let a = SystemCommand(id: "x", title: "First", symbolName: "a", action: .sleep)
        let b = SystemCommand(id: "x", title: "Second", symbolName: "b", action: .restart)
        let custom = SystemCommandCatalogue(commands: [a, b])
        #expect(custom.commands == [a])
        #expect(custom.search("second").isEmpty)
    }

    @Test func emptyCatalogueIsHarmless() {
        let empty = SystemCommandCatalogue(commands: [])
        #expect(empty.commands.isEmpty)
        #expect(empty.search("anything").isEmpty)
        #expect(empty.command(id: .lock) == nil)
    }
}

@Suite struct SearchTests {
    let catalogue = SystemCommandCatalogue.standard

    @Test func emptyAndBlankQueriesMatchNothing() {
        #expect(catalogue.search("").isEmpty)
        #expect(catalogue.search("   ").isEmpty)
        #expect(catalogue.search("\t\n").isEmpty)
        #expect(catalogue.search("\u{00A0}\u{3000}").isEmpty)
    }

    @Test func caseWhitespaceAndDiacriticsAreIgnored() {
        #expect(catalogue.search("LOCK").first?.command.id == .lock)
        #expect(catalogue.search("  Lock \t  Screen  ").first?.tier == .exact)
        #expect(catalogue.search("Rébòot").first?.command.id == .restart)
        #expect(catalogue.search("ｒｅｂｏｏｔ").first?.command.id == .restart)  // full-width
        #expect(catalogue.search("shut\u{00A0}down").first?.command.id == .shutDown)
    }

    @Test func exactBeatsPrefixBeatsWordPrefix() {
        let sleep = catalogue.search("sleep")
        #expect(sleep.map(\.command.id) == [.sleep, .sleepDisplays])
        #expect(sleep.map(\.tier) == [.exact, .prefix])

        let restart = catalogue.search("restart")
        #expect(restart.map(\.command.id) == [.restart, .restartFinder, .restartDock])

        let screen = catalogue.search("screen")
        // Screen Saver matches by title, Sleep Displays only by its alias "screen off":
        // title matches come first within a tier (reviewer finding; was the other way).
        #expect(screen.map(\.command.id) == [.screenSaver, .sleepDisplays, .lock])
        #expect(screen.map(\.tier) == [.prefix, .prefix, .wordPrefix])
    }

    @Test func wordPrefixMatchesButMidWordDoesNot() {
        let dark = catalogue.search("dark")
        #expect(dark.first?.command.id == .toggleAppearance)
        #expect(dark.first?.tier == .prefix)  // via the "dark mode" alias
        #expect(dark.first?.matchedTerm == "dark mode")

        #expect(catalogue.search("finder").contains { $0.command.id == .restartFinder })
        #expect(catalogue.search("eep").isEmpty)
        // "mute" must not surface Unmute through a mid-word match.
        #expect(catalogue.search("mute").map(\.command.id) == [.mute])
        #expect(catalogue.search("unmu").map(\.command.id) == [.unmute])
        // "unm" also reaches Eject All Disks through its alias "unmount all disks", but
        // the title match (Unmute) ranks first.
        #expect(catalogue.search("unm").map(\.command.id) == [.unmute, .ejectAll])
        #expect(catalogue.search("unm").map(\.matchedAlias) == [false, true])
    }

    @Test func hyphensInTheQueryCountAsSpaces() {
        #expect(catalogue.search("shut-down").first?.command.id == .shutDown)
        #expect(catalogue.search("shut-down").first?.tier == .exact)
        #expect(catalogue.search("Log-Out").first?.command.id == .logOut)
        #expect(catalogue.search("screen-sav").first?.command.id == .screenSaver)
        #expect(catalogue.search("lockscreen").first?.command.id == .lock)
        #expect(catalogue.search("-").isEmpty)
        #expect(catalogue.search(" -- - ").isEmpty)
        // A hyphen inside a catalogue phrase is a word break too.
        let custom = SystemCommandCatalogue(commands: [
            SystemCommand(id: "x.a", title: "Wi-Fi Off", symbolName: "wifi", action: .showDesktop)
        ])
        #expect(custom.search("wi fi").first?.tier == .prefix)
        #expect(custom.search("fi").first?.tier == .wordPrefix)
        #expect(custom.search("wi-fi off").first?.tier == .exact)
        #expect(custom.search("wi-fi off").first?.matchedTerm == "Wi-Fi Off")
    }

    @Test func anAliasAtABetterTierStillBeatsATitleAtAWorseOne() {
        // "eject" is an exact alias of Eject All Disks and also its title prefix.
        let eject = catalogue.search("eject")
        #expect(eject.first?.command.id == .ejectAll)
        #expect(eject.first?.tier == .exact)
        // "dark" is an alias prefix (Toggle Dark Mode) and beats nothing by title; it must
        // still come back, and ahead of any word-prefix title match.
        #expect(catalogue.search("dark").first?.command.id == .toggleAppearance)
    }

    @Test func searchTermsAreStoredOnceAndStartWithTheTitle() {
        for command in catalogue.commands {
            #expect(command.searchTerms == [command.title] + command.aliases)
        }
    }

    @Test func matchedTermReportsTheAliasAsWritten() {
        #expect(catalogue.search("reb").first?.matchedTerm == "reboot")
        #expect(catalogue.search("rest").first?.matchedTerm == "Restart")
    }

    @Test func limitTruncatesAfterRanking() {
        #expect(catalogue.search("restart", limit: 1).map(\.command.id) == [.restart])
        #expect(catalogue.search("restart", limit: 0).isEmpty)
        #expect(catalogue.search("restart", limit: -3).isEmpty)
    }

    @Test func hostileQueriesDoNotCrashOrMatch() {
        #expect(catalogue.search(String(repeating: "restart ", count: 5_000)).isEmpty)
        #expect(catalogue.search("🙂🙂").isEmpty)
        #expect(catalogue.search("\u{0000}").isEmpty)
        _ = catalogue.search("e\u{0301}\u{0301}\u{0301}\u{0301}")  // must not crash
        #expect(catalogue.search("restart\u{0000}").isEmpty)
        #expect(catalogue.search("-").isEmpty)
        #expect(catalogue.search("restart finder now").isEmpty)
    }

    @Test func hyphenStartsAWord() {
        let custom = SystemCommandCatalogue(commands: [
            SystemCommand(id: "x", title: "Power-Off Now", symbolName: "power", action: .shutDown)
        ])
        #expect(custom.search("off").first?.tier == .wordPrefix)
        #expect(custom.search("now").first?.tier == .wordPrefix)
        #expect(custom.search("ower").isEmpty)
    }

    @Test func filteredHidesDisabledAndUnavailable() {
        var settings = SystemCommandSettings()
        settings.setEnabled(false, for: .restartDock)
        let noDisks = SystemAvailability(unsatisfied: [.ejectableVolumeMounted])

        let visible = catalogue.filtered(settings: settings, availability: noDisks)
        #expect(visible.commands.count == catalogue.commands.count - 2)
        #expect(visible.command(id: .restartDock) == nil)
        #expect(visible.command(id: .ejectAll) == nil)
        #expect(visible.search("eject").isEmpty)
        #expect(visible.search("restart").map(\.command.id) == [.restart, .restartFinder])

        let all = catalogue.filtered(settings: SystemCommandSettings())
        #expect(all.commands == catalogue.commands)
        #expect(all.search("eject").first?.command.id == .ejectAll)
    }

    @Test func availabilityCaptureAsksEachRequirementOnce() async {
        let query = FakeStateQuery(satisfied: [])
        let none = await SystemAvailability.capture(from: query)
        #expect(none.unsatisfied == [.ejectableVolumeMounted])
        #expect(await query.asked == [.ejectableVolumeMounted])

        await query.set([.ejectableVolumeMounted])
        let some = await SystemAvailability.capture(from: query)
        #expect(some == .assumeAll)

        let eject = catalogue.command(id: .ejectAll)!
        let lock = catalogue.command(id: .lock)!
        #expect(!none.isAvailable(eject))
        #expect(none.isAvailable(lock))
        #expect(some.isAvailable(eject))
        #expect(await SystemAvailability.capture(from: AlwaysAvailableStateQuery()) == .assumeAll)
    }
}
