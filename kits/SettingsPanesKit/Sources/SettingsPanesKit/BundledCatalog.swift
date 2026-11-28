import Foundation

// The bundled macOS 27 table.
//
// Every pane identifier below is the CFBundleIdentifier of a settings
// extension read from this Mac (macOS 27.2.1) with
// allowsXAppleSystemPreferencesURLScheme = true. Every anchor is a key of that
// extension's en.lproj .searchTerms file. Legacy identifiers, "hosted in
// General" and graphic-icon types are from the same Info.plists. Titles of
// panes are the English names in InfoPlist.loctable (or the Info.plist where
// there is no table), with two exceptions: Battery's is the sidebar name its
// Info.plist points to in Localizable.loctable, and Headphones has no English
// name anywhere in its bundle, so that title is curated. Titles of sections,
// keywords and SF Symbol names are curated. Nothing was opened: see README,
// "Not verified".

extension SettingsPaneCatalog {
    /// The static macOS 27 catalogue. Built once, on first use, with no file
    /// access.
    public static let bundled = SettingsPaneCatalog(destinations: BundledTable.destinations())

    /// Identifiers of settings extensions that exist but are deliberately not
    /// offered: follow-up prompts and the Home privacy helper. A refresh does
    /// not add them.
    public static let hiddenPaneIdentifiers: Set<String> = [
        "com.apple.FollowUpSettings.FollowUpSettingsExtension",
        "com.apple.Home.PrivacySettingsExtension",
    ]

    /// The pane that hosts others in its own list (General).
    static let generalIdentifier = "com.apple.systempreferences.GeneralSettings"
}

/// A section row of the bundled table.
struct BundledSection {
    var key: String
    var title: String
    var symbol: String
    var keywords: [String]
    var scene = false

    init(_ key: String, _ title: String, _ symbol: String, _ keywords: [String] = [], scene: Bool = false) {
        self.key = key
        self.title = title
        self.symbol = symbol
        self.keywords = keywords
        self.scene = scene
    }
}

/// A pane row of the bundled table.
struct BundledPane {
    var id: String
    var title: String
    var symbol: String
    var graphic: String?
    var inGeneral = false
    var legacy: [String] = []
    var keywords: [String] = []
    var note: String?
    var sections: [BundledSection] = []
}

enum BundledTable {
    static func destinations() -> [SettingsDestination] {
        var out: [SettingsDestination] = []
        let root = SettingsDestination.rootSubtitle
        for pane in panes {
            let paneSubtitle = pane.inGeneral ? root + " › General" : root
            guard let destination = SettingsDestination(
                paneIdentifier: pane.id, title: pane.title, subtitle: paneSubtitle,
                keywords: pane.keywords, symbolName: pane.symbol, graphicIconType: pane.graphic,
                legacyPaneIdentifier: pane.legacy.first, provenance: .extensionIdentifier,
                availabilityNote: pane.note)
            else { preconditionFailure("bundled pane \(pane.id) cannot form a URL") }
            out.append(destination)
            for section in pane.sections {
                guard let destination = SettingsDestination(
                    paneIdentifier: pane.id, anchor: section.key, anchorIsScene: section.scene,
                    title: section.title, subtitle: paneSubtitle + " › " + pane.title,
                    keywords: section.keywords, symbolName: section.symbol, graphicIconType: nil,
                    legacyPaneIdentifier: section.scene ? nil : pane.legacy.first,
                    provenance: section.scene ? .sidebarScene : .searchTermsAnchor,
                    availabilityNote: pane.note)
                else { preconditionFailure("bundled section \(pane.id) \(section.key) cannot form a URL") }
                out.append(destination)
            }
        }
        return out
    }

    private typealias S = BundledSection

    static let panes: [BundledPane] = [
        // Account
        BundledPane(
            id: "com.apple.systempreferences.AppleIDSettings", title: "Apple Account",
            symbol: "person.crop.circle",
            legacy: ["com.apple.preferences.AppleIDPrefPane"],
            keywords: ["Apple ID", "Sign In", "Media & Purchases", "Account"],
            sections: [S("icloud", "iCloud", "icloud", ["iCloud Drive", "iCloud Storage"], scene: true)]),
        BundledPane(
            id: "com.apple.Family-Settings.extension", title: "Family",
            symbol: "figure.2.and.child.holdinghands",
            legacy: ["com.apple.preferences.FamilySharingPrefPane"],
            keywords: ["Family Sharing"]),

        // Network
        BundledPane(
            id: "com.apple.wifi-settings-extension", title: "Wi-Fi", symbol: "wifi",
            legacy: ["com.apple.preference.network"],
            keywords: ["Wireless", "WLAN", "AirPort", "Hotspot"]),
        BundledPane(
            id: "com.apple.BluetoothSettings", title: "Bluetooth",
            symbol: "dot.radiowaves.left.and.right", graphic: "com.apple.graphic-icon.bluetooth",
            legacy: ["com.apple.preferences.Bluetooth"],
            keywords: ["BT", "AirPods", "Pair Device"]),
        BundledPane(
            id: "com.apple.Network-Settings.extension", title: "Network", symbol: "network",
            legacy: ["com.apple.preference.network"],
            keywords: ["Ethernet", "Internet", "IP Address", "Thunderbolt Bridge"],
            sections: [
                S("Firewall", "Firewall", "shield.lefthalf.filled", ["Block Incoming Connections", "Stealth Mode"]),
                S("DNS", "DNS", "server.rack", ["DNS Servers", "Search Domains"]),
                S("Proxies", "Proxies", "network", ["Proxy", "HTTP Proxy", "SOCKS"]),
            ]),
        BundledPane(
            id: "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension", title: "VPN",
            symbol: "network.badge.shield.half.filled",
            keywords: ["Virtual Private Network", "Filters & Proxies"]),
        BundledPane(
            id: "com.apple.Battery-Settings.extension", title: "Battery",
            symbol: "battery.100percent", graphic: "com.apple.graphic-icon.battery",
            legacy: ["com.apple.preference.battery", "com.apple.preferences.EnergySaverPrefPane"],
            keywords: ["Energy Saver", "Energy", "Power", "Low Power Mode", "Power Adapter", "Sleep"],
            note: "Named Energy on Macs without a battery.",
            sections: [
                S("batteryhealth", "Battery Health", "battery.75percent", ["Optimized Battery Charging", "Charge Limit"]),
                S("options", "Battery Options", "switch.2", ["Power Nap", "Wake for Network Access"]),
            ]),

        // General and the panes it hosts
        BundledPane(
            id: "com.apple.systempreferences.GeneralSettings", title: "General", symbol: "gearshape",
            keywords: ["System Settings", "System Preferences", "Settings", "Preferences", "Prefs", "Sys Prefs"]),
        BundledPane(
            id: "com.apple.SystemProfiler.AboutExtension", title: "About", symbol: "info.circle",
            inGeneral: true,
            keywords: ["About This Mac", "Serial Number", "System Report", "macOS Version", "Computer Name"]),
        BundledPane(
            id: "com.apple.Software-Update-Settings.extension", title: "Software Update",
            symbol: "arrow.triangle.2.circlepath", inGeneral: true,
            legacy: ["com.apple.preferences.softwareupdate"],
            keywords: ["Update macOS", "Automatic Updates", "Upgrade", "Beta Updates"]),
        BundledPane(
            id: "com.apple.settings.Storage", title: "Storage", symbol: "internaldrive",
            inGeneral: true, keywords: ["Disk Space", "Manage Storage", "Free Space"]),
        BundledPane(
            id: "com.apple.Coverage-Settings.extension", title: "AppleCare & Warranty",
            symbol: "applelogo", inGeneral: true, keywords: ["Coverage", "AppleCare+", "Warranty"]),
        BundledPane(
            id: "com.apple.AirDrop-Handoff-Settings.extension", title: "AirDrop & Continuity",
            symbol: "dot.radiowaves.left.and.right", graphic: "com.apple.graphic-icon.airdrop",
            inGeneral: true,
            keywords: ["AirDrop & Handoff", "Handoff", "AirPlay", "Continuity Camera"],
            sections: [
                S("AirDrop_Handoff", "AirDrop & Handoff", "dot.radiowaves.left.and.right", ["AirDrop", "Handoff"]),
                S("AirPlay_Receiver", "AirPlay Receiver", "airplayvideo", ["AirPlay"]),
                S("iPhone_Mirroring", "iPhone Mirroring", "iphone"),
                S("Widgets", "iPhone Widgets", "widget.small"),
            ]),
        BundledPane(
            id: "com.apple.LoginItems-Settings.extension", title: "Login Items & Extensions",
            symbol: "list.bullet.rectangle", inGeneral: true,
            keywords: ["Login Items", "Startup Items", "Background Items",
                       "Allow in the Background"],
            sections: [
                S("startupItemsPref", "Open at Login", "list.bullet.rectangle",
                  ["Login Items", "App Background Activity"]),
                S("ExtensionItems", "Extensions", "puzzlepiece.extension",
                  ["Share Menu", "Finder Extensions", "Quick Look Extensions", "Actions"]),
            ]),
        BundledPane(
            id: "com.apple.Localization-Settings.extension", title: "Language & Region",
            symbol: "globe", inGeneral: true, legacy: ["com.apple.Localization"],
            keywords: ["International", "Locale", "Preferred Languages", "Temperature", "First Day of Week",
                       "Number Format"]),
        BundledPane(
            id: "com.apple.Date-Time-Settings.extension", title: "Date & Time", symbol: "clock",
            inGeneral: true, legacy: ["com.apple.preference.datetime"],
            keywords: ["Clock", "Time", "24-Hour Time"],
            sections: [S("TimeZonePref", "Time Zone", "globe.americas", ["Timezone"])]),
        BundledPane(
            id: "com.apple.Sharing-Settings.extension", title: "Sharing",
            symbol: "square.and.arrow.up", inGeneral: true, legacy: ["com.apple.preferences.sharing"],
            keywords: ["Computer Name"],
            sections: [
                S("Services_ScreenSharing", "Screen Sharing", "rectangle.on.rectangle", ["VNC"]),
                S("Services_PersonalFileSharing", "File Sharing", "folder", ["SMB", "AFP"]),
                S("Services_MediaSharing", "Media Sharing", "music.note", ["Home Sharing"]),
                S("Services_PrinterSharing", "Printer Sharing", "printer"),
                S("Services_RemoteLogin", "Remote Login", "apple.terminal", ["SSH", "SFTP"]),
                S("Services_ARDService", "Remote Management", "desktopcomputer", ["Apple Remote Desktop", "ARD"]),
                S("Services_RemoteAppleEvent", "Remote Application Scripting", "applescript",
                  ["Remote Apple Events"]),
                S("Internet", "Internet Sharing", "network", ["Share Connection", "Personal Hotspot"]),
                S("Services_ContentCaching", "Content Caching", "internaldrive"),
                S("Services_BluetoothSharing", "Bluetooth Sharing", "dot.radiowaves.left.and.right"),
                S("Hostname", "Local Hostname", "desktopcomputer", ["Hostname", "Bonjour Name"]),
            ]),
        BundledPane(
            id: "com.apple.Time-Machine-Settings.extension", title: "Time Machine",
            symbol: "clock.arrow.circlepath", inGeneral: true, legacy: ["com.apple.prefs.backup"],
            keywords: ["Backup", "Back Up"]),
        BundledPane(
            id: "com.apple.Transfer-Reset-Settings.extension", title: "Transfer or Reset",
            symbol: "arrow.counterclockwise", inGeneral: true,
            keywords: ["Erase All Content and Settings", "Migration Assistant", "Factory Reset"]),
        BundledPane(
            id: "com.apple.Startup-Disk-Settings.extension", title: "Startup Disk",
            symbol: "internaldrive.fill", inGeneral: true, legacy: ["com.apple.preference.startupdisk"],
            keywords: ["Boot Disk", "Boot Volume"]),
        BundledPane(
            id: "com.apple.Profiles-Settings.extension", title: "Device Management",
            symbol: "checkmark.seal", inGeneral: true,
            legacy: ["com.apple.preferences.configurationprofiles"],
            keywords: ["Profiles", "Configuration Profiles", "MDM"]),
        BundledPane(
            id: "com.apple.Passwords-Settings.extension", title: "AutoFill & Passwords",
            symbol: "key.fill", inGeneral: true, legacy: ["com.apple.Passwords"],
            keywords: ["Passwords", "Passkeys", "Verification Codes", "Keychain"]),

        // Look and feel
        BundledPane(
            id: "com.apple.Accessibility-Settings.extension", title: "Accessibility",
            symbol: "accessibility", graphic: "com.apple.graphic-icon.accessibility",
            legacy: ["com.apple.preference.universalaccess"],
            keywords: ["Universal Access", "A11y"],
            sections: [
                S("AX_VOICEOVER_ENABLED", "VoiceOver", "voiceover", ["Screen Reader"]),
                S("AX_FEATURE_ZOOM", "Zoom", "plus.magnifyingglass", ["Magnify Screen"]),
                S("AX_HOVER_TEXT_ENABLE", "Hover Text", "textformat.size"),
                S("display", "Display", "display",
                  ["Reduce Motion", "Increase Contrast", "Reduce Transparency", "Color Filters", "Invert Colors",
                   "Pointer Size"]),
                S("AX_FEATURE_SPOKENCONTENT", "Read & Speak", "speaker.wave.2", ["Spoken Content", "Speak Selection"]),
                S("AX_FEATURE_DESCRIPTIONS", "Audio Descriptions", "captions.bubble"),
                S("AX_FEATURE_HEARINGAIDS", "Hearing Devices", "ear", ["Hearing Aids"]),
                S("AX_FEATURE_AUDIO", "Audio", "speaker.wave.2", ["Mono Audio", "Flash Screen", "Background Sounds"]),
                S("AX_FEATURE_CAPTIONS", "Captions", "captions.bubble", ["Subtitles", "Closed Captions"]),
                S("AX_SYSTEM_TRANSCRIPTION_ENABLED", "Live Captions", "captions.bubble"),
                S("AX_VOICE_CONTROL_ENABLED", "Voice Control", "mic"),
                S("AX_FEATURE_KEYBOARD", "Keyboard", "keyboard",
                  ["Sticky Keys", "Slow Keys", "Full Keyboard Access", "Accessibility Keyboard"]),
                S("AX_FEATURE_POINTERCONTROL", "Pointer Control", "cursorarrow",
                  ["Mouse Keys", "Double-Click Speed", "Head Pointer", "Spring Loading"]),
                S("AX_SWITCH_CONTROL_ENABLE", "Switch Control", "switch.2"),
                S("AX_LIVE_SPEECH_ENABLED", "Live Speech", "waveform", ["Type to Speak"]),
                S("AX_FEATURE_PERSONALVOICE", "Personal Voice", "waveform"),
                S("AX_FEATURE_AVS", "Vocal Shortcuts", "waveform"),
                S("AX_FEATURE_READER", "Accessibility Reader", "textformat.size"),
                S("AX_FEATURE_SIRI", "Siri", "siri", ["Type to Siri"]),
                S("AX_FEATURE_SHORTCUT", "Accessibility Shortcut", "accessibility", ["Triple-Press Touch ID"]),
            ]),
        BundledPane(
            id: "com.apple.Appearance-Settings.extension", title: "Appearance",
            symbol: "circle.lefthalf.filled", legacy: ["com.apple.preference.general"],
            keywords: ["Dark Mode", "Light Mode", "Accent Color", "Highlight Color", "Theme", "Liquid Glass",
                       "Scroll Bars", "Sidebar Icon Size", "Icon & Widget Style"]),
        BundledPane(
            id: "com.apple.ControlCenter-Settings.extension", title: "Menu Bar",
            symbol: "menubar.rectangle",
            keywords: ["Control Center", "Menu Bar Icons", "Dock & Menu Bar", "Clock Options", "Menu Extras"]),
        BundledPane(
            id: "com.apple.Desktop-Settings.extension", title: "Desktop & Dock",
            symbol: "dock.rectangle", graphic: "com.apple.graphic-icon.desktop",
            legacy: ["com.apple.preference.dock"],
            keywords: ["Dock", "Dock & Menu Bar", "Mission Control", "Stage Manager", "Hot Corners", "Spaces",
                       "Widgets", "Window Tiling", "Default Web Browser", "Expose"]),
        BundledPane(
            id: "com.apple.Displays-Settings.extension", title: "Displays", symbol: "display",
            graphic: "com.apple.graphic-icon.display", legacy: ["com.apple.preference.displays"],
            keywords: ["Display", "Monitor", "Screen", "Brightness", "True Tone", "Refresh Rate", "External Display",
                       "Mirroring"],
            sections: [
                S("nightShiftSection", "Night Shift", "moon.stars", ["Blue Light"]),
                S("arrangementSection", "Arrange Displays", "rectangle.on.rectangle",
                  ["Arrangement", "Mirror Displays", "Main Display"]),
                S("resolutionSection", "Resolution", "display", ["Scaled", "More Space", "Larger Text"]),
                S("sidecarSection", "Sidecar", "ipad.landscape", ["iPad as Display"]),
                S("advancedSection", "Advanced Display Settings", "display", ["Universal Control"]),
            ]),
        BundledPane(
            id: "com.apple.Siri-Settings.extension", title: "Siri", symbol: "siri",
            legacy: ["com.apple.preference.speech"],
            keywords: ["Apple Intelligence & Siri", "Apple Intelligence", "Hey Siri", "Voice Assistant", "ChatGPT"]),
        BundledPane(
            id: "com.apple.Spotlight-Settings.extension", title: "Spotlight", symbol: "magnifyingglass",
            legacy: ["com.apple.preference.spotlight"],
            keywords: ["Search", "Search Results", "Indexing", "Search Privacy"]),
        BundledPane(
            id: "com.apple.Wallpaper-Settings.extension", title: "Wallpaper", symbol: "photo",
            legacy: ["com.apple.preference.desktopscreeneffect"],
            keywords: ["Desktop & Screen Saver", "Desktop Picture", "Background", "Screen Saver", "Screensaver"]),

        // Attention
        BundledPane(
            id: "com.apple.Notifications-Settings.extension", title: "Notifications", symbol: "bell.badge",
            graphic: "com.apple.graphic-icon.notifications", legacy: ["com.apple.preference.notifications"],
            keywords: ["Alerts", "Banners", "Badges", "Notification Center", "Notification Summary"]),
        BundledPane(
            id: "com.apple.Sound-Settings.extension", title: "Sound", symbol: "speaker.wave.3",
            graphic: "com.apple.graphic-icon.sound", legacy: ["com.apple.preference.sound"],
            keywords: ["Audio", "Volume", "Speakers", "Alert Sound"],
            sections: [
                S("output", "Sound Output", "hifispeaker", ["Speakers", "Headphones", "Output Device"]),
                S("input", "Sound Input", "mic", ["Microphone", "Input Device", "Input Level"]),
                S("effects", "Sound Effects", "speaker.wave.2", ["Alert Sound", "Startup Sound"]),
            ]),
        BundledPane(
            id: "com.apple.Focus-Settings.extension", title: "Focus", symbol: "moon",
            graphic: "com.apple.graphic-icon.focus",
            keywords: ["Do Not Disturb", "DND", "Sleep Focus", "Work Focus", "Focus Status"]),
        BundledPane(
            id: "com.apple.Screen-Time-Settings.extension", title: "Screen Time", symbol: "hourglass",
            graphic: "com.apple.graphic-icon.screen-time", legacy: ["com.apple.preference.screentime"],
            keywords: ["Parental Controls", "Usage"],
            sections: [
                S("path=app-usage", "App & Website Activity", "chart.bar", ["App Usage"]),
                S("path=downtime", "Downtime", "moon"),
                S("path=app-limits", "App Limits", "hourglass"),
                S("path=always-allowed", "Always Allowed", "checkmark.seal"),
                S("path=communication-limits", "Communication Limits", "person.2"),
                S("path=content-and-privacy", "Content & Privacy", "hand.raised", ["Restrictions", "Explicit Content"]),
            ]),

        // Security
        BundledPane(
            id: "com.apple.Lock-Screen-Settings.extension", title: "Lock Screen", symbol: "lock.display",
            keywords: ["Require Password", "Screen Saver Delay", "Turn Display Off", "Login Window", "Lock Message"]),
        BundledPane(
            id: "com.apple.settings.PrivacySecurity.extension", title: "Privacy & Security",
            symbol: "hand.raised", graphic: "com.apple.graphic-icon.privacy",
            legacy: ["com.apple.preference.security"],
            keywords: ["Security & Privacy", "Security", "Privacy", "Permissions", "TCC"],
            sections: [
                S("Privacy_LocationServices", "Location Services", "location", ["Location", "GPS"]),
                S("Privacy_Calendars", "Calendars", "calendar", ["Calendar Access"]),
                S("Privacy_Contacts", "Contacts", "person.crop.circle", ["Address Book", "Contacts Access"]),
                S("Privacy_Reminders", "Reminders", "checklist", ["Reminders Access"]),
                S("Privacy_Photos", "Photos", "photo.on.rectangle", ["Photo Library Access"]),
                S("Privacy_Bluetooth", "Bluetooth", "dot.radiowaves.left.and.right", ["Bluetooth Access"]),
                S("Privacy_Microphone", "Microphone", "mic", ["Mic Access", "Microphone Access"]),
                S("Privacy_Camera", "Camera", "camera", ["Webcam", "Camera Access"]),
                S("Privacy_Motion", "Motion & Fitness", "figure.walk"),
                S("Privacy_HomeKit", "HomeKit", "house", ["Home Data"]),
                S("Privacy_SpeechRecognition", "Speech Recognition", "waveform"),
                S("Privacy_Media", "Media & Apple Music", "music.note", ["Media Library"]),
                S("Privacy_FilesAndFolders", "Files and Folders", "folder",
                  ["Files & Folders", "Folder Access", "Desktop Folder", "Documents Folder", "Downloads Folder"]),
                S("Privacy_AllFiles", "Full Disk Access", "internaldrive", ["FDA", "All Files"]),
                S("Privacy_Focus", "Focus", "moon", ["Focus Status Access"]),
                S("Privacy_Accessibility", "Accessibility", "accessibility",
                  ["Accessibility Access", "Accessibility Permission", "Control Your Computer", "Assistive Access"]),
                S("Privacy_ListenEvent", "Input Monitoring", "keyboard", ["Monitor Keyboard", "Keystrokes", "Event Tap"]),
                S("Privacy_RemoteDesktop", "Remote Desktop", "desktopcomputer"),
                S("Privacy_ScreenCapture", "Screen & System Audio Recording", "record.circle",
                  ["Screen Recording", "Screen Capture", "Screen Sharing Permission"]),
                S("Privacy_AudioCapture", "System Audio Recording Only", "waveform", ["Audio Capture"]),
                S("Privacy_PasskeyAccess", "Passkeys Access for Web Browsers", "person.badge.key", ["Passkeys"]),
                S("Privacy_Automation", "Automation", "gearshape.2",
                  ["Apple Events", "AppleScript", "Automation Permission", "Control Other Apps"]),
                S("Privacy_AppBundles", "App Management", "app.badge", ["Update or Delete Apps"]),
                S("Privacy_DevTools", "Developer Tools", "hammer", ["Terminal Developer Tool"]),
                S("Privacy_NudityDetection", "Sensitive Content Warning", "eye.slash", ["Communication Safety"]),
                S("Privacy_Analytics", "Analytics & Improvements", "chart.bar.xaxis", ["Diagnostics", "Share Mac Analytics"]),
                S("Privacy_Advertising", "Apple Advertising", "megaphone.fill", ["Personalized Ads"]),
                S("Security", "Security", "lock", ["Gatekeeper", "Allow Applications From", "App Store and Known Developers", "Open Anyway"]),
                S("FileVault", "FileVault", "lock.fill", ["Disk Encryption", "Recovery Key"]),
                S("LockdownMode", "Lockdown Mode", "hand.raised.fill"),
            ]),
        BundledPane(
            id: "com.apple.SecurityImprovements-Settings.extension", title: "Background Security Improvements",
            symbol: "lock.shield", graphic: "com.apple.graphic-icon.background-security-improvements",
            keywords: ["Rapid Security Response", "Security Updates"]),
        BundledPane(
            id: "com.apple.Touch-ID-Settings.extension", title: "Touch ID & Password", symbol: "touchid",
            legacy: ["com.apple.preferences.password"],
            keywords: ["Login Password", "Fingerprint", "Change Password", "Apple Watch Unlock"],
            note: "Named Login Password on Macs without Touch ID."),
        BundledPane(
            id: "com.apple.Users-Groups-Settings.extension", title: "Users & Groups", symbol: "person.2",
            legacy: ["com.apple.preferences.users"],
            keywords: ["Accounts", "Add User", "Guest User", "Automatic Login", "Administrator"]),

        // Services
        BundledPane(
            id: "com.apple.Internet-Accounts-Settings.extension", title: "Internet Accounts", symbol: "at",
            legacy: ["com.apple.preferences.internetaccounts"],
            keywords: ["Mail Accounts", "Google Account", "Exchange", "CalDAV", "Mail, Contacts & Calendars"]),
        BundledPane(
            id: "com.apple.Game-Center-Settings.extension", title: "Game Center", symbol: "gamecontroller",
            keywords: ["Games", "Game Friends"]),
        BundledPane(
            id: "com.apple.WalletSettingsExtension", title: "Wallet & Apple Pay", symbol: "creditcard",
            keywords: ["Apple Pay", "Cards", "Payment"]),

        // Hardware
        // The extension has no English name of its own (the sidebar shows the
        // connected device's name); "Headphones" is its searchTerms file name.
        BundledPane(
            id: "com.apple.HeadphoneSettings", title: "Headphones", symbol: "headphones",
            keywords: ["AirPods", "Beats", "Noise Cancellation", "Transparency", "Listening Mode", "Spatial Audio"],
            note: "Shown only while AirPods or Beats headphones are connected, under the device's own name."),
        BundledPane(
            id: "com.apple.Keyboard-Settings.extension", title: "Keyboard", symbol: "keyboard",
            graphic: "com.apple.graphic-icon.keyboard", legacy: ["com.apple.preference.keyboard"],
            keywords: ["Key Repeat", "Keyboard Brightness", "Typing", "Globe Key", "Hotkeys"],
            sections: [
                S("Shortcuts", "Keyboard Shortcuts", "command", ["Shortcuts", "Hotkeys", "App Shortcuts"]),
                S("InputSources", "Input Sources", "globe", ["Keyboard Layouts", "Input Menu", "Layout"]),
                S("TextReplacements", "Text Replacements", "character.bubble", ["Text Substitution", "Snippets"]),
                S("Dictation", "Dictation", "mic", ["Voice Typing"]),
                S("FunctionKeys", "Function Keys", "keyboard", ["F Keys", "Fn Keys"]),
                S("CustomizeModifierKeys", "Modifier Keys", "command", ["Caps Lock", "Remap Keys"]),
            ]),
        BundledPane(
            id: "com.apple.Mouse-Settings.extension", title: "Mouse", symbol: "computermouse",
            legacy: ["com.apple.preference.mouse"],
            keywords: ["Tracking Speed", "Natural Scrolling", "Secondary Click", "Pointer Speed"],
            note: "Shown only while a mouse is connected."),
        BundledPane(
            id: "com.apple.Trackpad-Settings.extension", title: "Trackpad",
            symbol: "rectangle.and.hand.point.up.left", legacy: ["com.apple.preference.trackpad"],
            keywords: ["Gestures", "Tap to Click", "Tracking Speed", "Natural Scrolling", "Force Click"],
            note: "Shown only when a trackpad is present."),
        BundledPane(
            id: "com.apple.Game-Controller-Settings.extension", title: "Game Controllers",
            symbol: "gamecontroller.fill", keywords: ["Controller", "Gamepad"],
            note: "Shown only after a game controller has been connected."),
        BundledPane(
            id: "com.apple.CD-DVD-Settings.extension", title: "CDs & DVDs", symbol: "opticaldisc",
            legacy: ["com.apple.preference.digihub.discs"], keywords: ["Optical Drive", "Discs"],
            note: "Shown only when an optical drive is connected."),
        BundledPane(
            id: "com.apple.Print-Scan-Settings.extension", title: "Printers & Scanners", symbol: "printer",
            legacy: ["com.apple.preference.printfax"],
            keywords: ["Print & Fax", "Print & Scan", "Printer", "Scanner", "Add Printer"]),

        // Education
        BundledPane(
            id: "com.apple.Classroom-Settings.extension", title: "Classroom", symbol: "graduationcap",
            legacy: ["com.apple.ClassroomSettings"], keywords: ["Classes", "Teacher"]),
        BundledPane(
            id: "com.apple.ClassKit-Settings.extension", title: "Class Progress", symbol: "chart.bar",
            keywords: ["ClassKit", "Schoolwork"],
            note: "Shown only on Macs set up for Schoolwork."),
    ]
}
