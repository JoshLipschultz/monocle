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

/// Every feature module, in registration order. Providers answer in this order
/// (ties in the result list are broken by score and kind, not by this order);
/// action providers with equal priority list their actions in this order.
/// A module that is still a stub registers nothing.
///
/// Instant Send (SPEC 20) is in two parts. `InstantSendModule` comes first so that, while a
/// subject is live, its Return on an app or folder row (open the subject with the app, move or
/// copy it into the folder) replaces the row's own Open; with no subject it offers nothing.
/// `InstantSendTargetsModule` comes after MonocleActions and MonocleAI so their actions lead the
/// subject's action list.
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
    ActionsModule.self,
    AIModule.self,
    InstantSendTargetsModule.self,
    LearningModule.self,
    SettingsUIModule.self,
]
