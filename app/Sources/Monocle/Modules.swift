import MonocleCore
import MonocleApps
import MonocleRunningApps
import MonocleFiles
import MonocleLearning
import MonocleActions
import MonocleCalc
import MonocleWebSearch
import MonocleCurrency
import MonocleClipboard
import MonocleEmoji
import MonocleSystemCommands
import MonocleSettingsPanes
import MonocleAI
import MonocleSettingsUI
import MonocleSelection
import MonocleProjects
import MonocleShortcuts

/// Every feature module, in registration order. Providers answer in this order
/// (ties in the result list are broken by score and kind, not by this order);
/// action providers with equal priority list their actions in this order.
/// A module that is still a stub registers nothing.
///
/// Instant Send (SPEC 20) is in two parts. `InstantSendModule` makes the shared state and the send
/// hook (Return on a row while a subject is live sends the subject there; the hook is outside the
/// kinds' actions, so its place here does not matter). `InstantSendTargetsModule` comes after
/// MonocleActions and MonocleAI so their actions lead the subject's own action list (Tab).
///
/// Projects and Shortcuts (wave 6) come before MonocleActions: their kinds are their own, and
/// Projects reads the file index's repository list, published by MonocleFiles, when it starts.
@MainActor let allModules: [any MonocleModule.Type] = [
    InstantSendModule.self,
    AppsModule.self,
    RunningAppsModule.self,
    FilesModule.self,
    CalcModule.self,
    CurrencyModule.self,
    WebSearchModule.self,
    ClipboardModule.self,
    EmojiModule.self,
    SystemCommandsModule.self,
    SettingsPanesModule.self,
    ProjectsModule.self,
    ShortcutsModule.self,
    ActionsModule.self,
    AIModule.self,
    InstantSendTargetsModule.self,
    LearningModule.self,
    SettingsUIModule.self,
]
