import Foundation
import Testing
@testable import MiniCPMDuplexCore

@Suite("Core Localization & Interface Language Switching", .serialized)
struct CoreLocalizationTests {
    @Test("CoreL10n resolves copy-i18n.md terminology in both zh-Hans and en")
    func switchesLiveBetweenChineseAndEnglish() {
        #expect(RuntimeCopy.turnStatus(.thinking) == "正在想…")
        #expect(RuntimeCopy.turnStatus(.away) == "离开桌前")
        #expect(RuntimeCopy.presenceModeTitle(.continuousAmbient) == "持续倾听")
        #expect(RuntimeCopy.readiness(.unloaded, hasInstalledModels: false) == "尚未安装模型")
        #expect(RuntimeCopy.liveListenModeTitle(pushToTalk: false) == "一直在听")
        #expect(RuntimeCopy.liveListenModeTitle(pushToTalk: true) == "按住说话")
        #expect(ModelCatalog.omni45.summary.contains("实时语音助手"))

        CoreL10n.withLocale(Locale(identifier: "en")) {
            #expect(RuntimeCopy.turnStatus(.thinking) == "Thinking…")
            #expect(RuntimeCopy.turnStatus(.away) == "Away")
            #expect(RuntimeCopy.turnStatus(.listening) == "Listening")
            #expect(RuntimeCopy.turnStatus(.responding) == "Replying")
            #expect(RuntimeCopy.presenceModeTitle(.standby) == "Standby")
            #expect(RuntimeCopy.presenceModeTitle(.wake) == "Wake")
            #expect(RuntimeCopy.presenceModeTitle(.continuousAmbient) == "Continuous")
            #expect(RuntimeCopy.readiness(.loaded(modelName: "o", helperFootprintBytes: nil)) == "Ready")
            #expect(RuntimeCopy.readiness(.unloaded, hasInstalledModels: false) == "No model installed")
            #expect(RuntimeCopy.readiness(.unloaded, hasInstalledModels: true) == "Model not loaded")
            #expect(RuntimeCopy.liveListenModeTitle(pushToTalk: false) == "Always listening")
            #expect(RuntimeCopy.liveListenModeTitle(pushToTalk: true) == "Push to talk")
            #expect(RuntimeCopy.proactivityLevelTitle(.quietObserver) == "Quiet observer")
            #expect(RuntimeCopy.proactivityLevelTitle(.proactive) == "Proactive")
            #expect(ModelCatalog.omni45.summary == "Real-time voice and vision companion you can interrupt naturally.")
            #expect(ModelCatalog.sala9B.availabilityNote == "Coming in a future release")
            #expect(ConversationOverlayKind.dueReminder(reminderID: UUID(), title: "Check build").primaryActionTitle == "Done")
            #expect(ConversationOverlayKind.dueReminder(reminderID: UUID(), title: "Check build").secondaryActionTitle == "Cancel reminder")
            #expect(AppInterfaceLanguage.system.nativeDisplayName == "System")
            #expect(AppInterfaceLanguage.zhHans.nativeDisplayName == "简体中文")
            #expect(AppInterfaceLanguage.en.nativeDisplayName == "English")
        }

        // Restores cleanly to zh-Hans after scoped override.
        #expect(RuntimeCopy.turnStatus(.thinking) == "正在想…")
    }

    @Test("AppInterfaceLanguage resolves system preferred languages cleanly")
    func systemLanguageResolution() {
        #expect(AppInterfaceLanguage(persistedRawValue: nil) == .system)
        #expect(AppInterfaceLanguage(persistedRawValue: "zh-Hans") == .zhHans)
        #expect(AppInterfaceLanguage(persistedRawValue: "en") == .en)
        #expect(AppInterfaceLanguage(persistedRawValue: "en-US") == .en)
        #expect(AppInterfaceLanguage.resolveSystemLocale(preferredLanguages: ["en-US", "zh-Hans-CN"]).identifier == "en")
        #expect(AppInterfaceLanguage.resolveSystemLocale(preferredLanguages: ["zh-Hans-CN", "en-US"]).identifier == "zh-Hans")
    }
}
