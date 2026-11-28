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

/// Every feature module, in registration order. Providers answer in this order
/// (ties in the result list are broken by score and kind, not by this order);
/// action providers with equal priority list their actions in this order.
/// A module that is still a stub registers nothing.
@MainActor let allModules: [any MonocleModule.Type] = [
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
    LearningModule.self,
    SettingsUIModule.self,
]
