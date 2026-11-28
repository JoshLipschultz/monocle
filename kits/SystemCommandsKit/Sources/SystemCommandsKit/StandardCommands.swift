import Foundation

extension SystemCommandCatalogue {
    /// The built-in commands, in display order.
    ///
    /// Confirmation policy: restart, shut down, log out, empty trash and eject confirm;
    /// everything else (including lock, sleep, restart Finder and restart Dock) runs at
    /// once. Restart, shut down, log out and empty trash are also marked destructive.
    public static let standard = SystemCommandCatalogue(commands: [
        SystemCommand(
            id: .lock, title: "Lock Screen",
            aliases: ["lock", "lockscreen"],
            symbolName: "lock",
            action: .lockScreen),
        SystemCommand(
            id: .sleep, title: "Sleep",
            aliases: ["sleep mac"],
            symbolName: "moon.zzz",
            action: .sleep),
        SystemCommand(
            id: .sleepDisplays, title: "Sleep Displays",
            aliases: ["display sleep", "turn off displays", "screen off"],
            symbolName: "display",
            action: .sleepDisplays),
        SystemCommand(
            id: .screenSaver, title: "Screen Saver",
            aliases: ["start screen saver", "screensaver"],
            symbolName: "sparkles.tv",
            action: .startScreenSaver),
        SystemCommand(
            id: .restart, title: "Restart",
            aliases: ["reboot", "restart mac"],
            symbolName: "restart",
            isDestructive: true,
            confirmation: SystemCommandConfirmation(
                title: "Restart this Mac?",
                message: "Open apps will quit and unsaved changes may be lost.",
                confirmButtonTitle: "Restart"),
            action: .restart),
        SystemCommand(
            id: .shutDown, title: "Shut Down",
            aliases: ["power off", "shutdown", "turn off mac"],
            symbolName: "power",
            isDestructive: true,
            confirmation: SystemCommandConfirmation(
                title: "Shut down this Mac?",
                message: "Open apps will quit and unsaved changes may be lost.",
                confirmButtonTitle: "Shut Down"),
            action: .shutDown),
        SystemCommand(
            id: .logOut, title: "Log Out",
            aliases: ["logout", "sign out"],
            symbolName: "rectangle.portrait.and.arrow.right",
            isDestructive: true,
            confirmation: SystemCommandConfirmation(
                title: "Log out?",
                message: "Open apps will quit and unsaved changes may be lost.",
                confirmButtonTitle: "Log Out"),
            action: .logOut),
        SystemCommand(
            id: .emptyTrash, title: "Empty Trash",
            aliases: ["empty bin"],
            symbolName: "trash",
            isDestructive: true,
            confirmation: SystemCommandConfirmation(
                title: "Empty the Trash?",
                message: "Items in the Trash will be deleted permanently. This cannot be undone.",
                confirmButtonTitle: "Empty Trash"),
            action: .emptyTrash),
        SystemCommand(
            id: .ejectAll, title: "Eject All Disks",
            aliases: ["eject", "unmount all disks"],
            symbolName: "eject",
            confirmation: SystemCommandConfirmation(
                title: "Eject all disks?",
                message: "Every ejectable volume and disk image will be unmounted.",
                confirmButtonTitle: "Eject All"),
            requirement: .ejectableVolumeMounted,
            action: .ejectAllDisks),
        SystemCommand(
            id: .toggleAppearance, title: "Toggle Dark Mode",
            aliases: ["appearance", "dark mode", "light mode", "toggle appearance"],
            symbolName: "circle.lefthalf.filled",
            action: .toggleAppearance),
        SystemCommand(
            id: .mute, title: "Mute",
            aliases: ["mute sound", "silence"],
            symbolName: "speaker.slash",
            action: .setMuted(true)),
        SystemCommand(
            id: .unmute, title: "Unmute",
            aliases: ["unmute sound"],
            symbolName: "speaker.wave.2",
            action: .setMuted(false)),
        SystemCommand(
            id: .showDesktop, title: "Show Desktop",
            aliases: ["desktop", "hide all windows"],
            symbolName: "menubar.dock.rectangle",
            action: .showDesktop),
        SystemCommand(
            id: .toggleHiddenFiles, title: "Toggle Hidden Files in Finder",
            aliases: ["hidden files", "show hidden files", "hide hidden files"],
            symbolName: "eye",
            action: .toggleFinderHiddenFiles),
        SystemCommand(
            id: .restartFinder, title: "Restart Finder",
            aliases: ["relaunch finder", "finder restart"],
            symbolName: "arrow.clockwise",
            action: .restartFinder),
        SystemCommand(
            id: .restartDock, title: "Restart Dock",
            aliases: ["relaunch dock", "dock restart"],
            symbolName: "dock.rectangle",
            action: .restartDock),
    ])
}
