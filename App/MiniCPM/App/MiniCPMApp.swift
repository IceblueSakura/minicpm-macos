import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import Observation
import OSLog
import SwiftUI

struct LaunchArguments {
    let arguments: [String]

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.arguments = arguments
    }

    func flagValue(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    func contains(_ flag: String) -> Bool {
        arguments.contains(flag)
    }
}

@MainActor
@Observable
final class SettingsNavigationRouter {
    var selectedPage: MacSettingsView.Page = .general
    var requestedPage: MacSettingsView.Page?
}

@MainActor
@Observable
final class AppPreferences {
    private enum Keys {
        static let legacyThemeID = "minicpm.prefs.themeID"
        static let surfaceID = "sideband.prefs.surfaceID"
        static let accentID = "sideband.prefs.accentID"
        static let appearance = "minicpm.prefs.appearance"
        static let keepInMenuBar = "minicpm.prefs.keepInMenuBar"
        static let appLanguage = "sideband.prefs.appLanguage"
        static let launchAtLogin = "sideband.prefs.launchAtLogin"
        static let replyFont = "minicpm.prefs.replyFont"
        static let customReplyFontName = "sideband.prefs.customReplyFontName"
        static let developerMode = "sidelamp.prefs.developerMode"
        /// Pre-merge 显示技术信息 switch; read once as the developer-mode default.
        static let legacyShowsTechInfo = "minicpm.prefs.showsTechInfo"
        static let showsContextRing = "sideband.prefs.showsContextRing"
        static let customContextShortcut = "sideband.prefs.customContextShortcut"
        static let defaultTemporary = "minicpm.prefs.defaultTemporary"
        static let autoLoadLastModelOnLaunch = "minicpm.prefs.autoLoadLastModelOnLaunch"
        static let autoShowCompanionInBackground = "minicpm.prefs.autoShowCompanionInBackground"
        static let preventDisplaySleepDuringLive = "minicpm.prefs.preventDisplaySleepDuringLive"
        static let idleTimeoutSeconds = "minicpm.prefs.idleTimeoutSeconds"
        static let userCallName = "minicpm.prefs.userCallName"
        static let customSystemPrompt = "minicpm.prefs.customSystemPrompt"
        static let replyLanguagePreference = "sideband.prefs.replyLanguage"
        static let selectedPresetVoice = "sideband.prefs.selectedPresetVoice"
        static let selectedPersonaID = "sideband.prefs.selectedPersonaID"
        static let personaPresets = "sideband.prefs.personaPresets"
        static let liveListenMode = "sideband.prefs.liveListenMode"
        static let interruptionMode = "sideband.prefs.interruptionMode"
        static let proactiveCooldownSeconds = "sideband.prefs.proactiveCooldownSeconds"
        static let proactivityLevel = "sidelamp.prefs.proactivityLevel"
        static let presenceSensingEnabled = "sidelamp.prefs.presenceSensingEnabled"
        static let preferredCameraDeviceID = "sidelamp.prefs.preferredCameraDeviceID"
        static let autoYieldOnMeetingContention = "sidelamp.prefs.autoYieldOnMeetingContention"
        static let ambient24hTextRecall = "sidelamp.prefs.ambient24hTextRecall"
        static let syncDurableToAppleReminders = "sidelamp.prefs.syncDurableToAppleReminders"
        static let systemAudioCoListenMode = "sideband.prefs.systemAudioCoListenMode"
        static let idleAutoUnloadMinutes = "sideband.prefs.idleAutoUnloadMinutes"
        static let batteryPowerSaveOnUnplugged = "sideband.prefs.batteryPowerSaveOnUnplugged"
        static let externalImportCopiesToManaged = "sideband.prefs.externalImportCopiesToManaged"
        static let routingMode = "sideband.prefs.routingMode"
        static let defaultDeepThinking = "sideband.prefs.defaultDeepThinking"
        static let offlineMode = "sideband.prefs.offlineMode"
        static let appLockEnabled = "sideband.prefs.appLockEnabled"
        static let appLockTimeoutMinutes = "sideband.prefs.appLockTimeoutMinutes"
        static let retainUserMicAudio = "sideband.prefs.retainUserMicAudio"
        static let retainModelVoiceAudio = "sideband.prefs.retainModelVoiceAudio"
        static let retainSystemCoListenAudio = "sideband.prefs.retainSystemCoListenAudio"
        static let privacyWindowBlacklist = "sideband.prefs.privacyWindowBlacklist"
        static let saveHistory = "sideband.prefs.saveHistory"
        static let autoCleanDays = "sideband.prefs.autoCleanDays"
        static let autoRememberPreferences = "sideband.prefs.autoRememberPreferences"
        static let globalPreferences = "sideband.prefs.globalPreferences"
        static let spotlightIndexEnabled = "sideband.prefs.spotlightIndexEnabled"
        static let iCloudSyncEnabled = "sideband.prefs.iCloudSyncEnabled"
        static let iCloudSyncScope = "sideband.prefs.iCloudSyncScope"
        static let pinnedConversationIDs = "sideband.prefs.pinnedConversationIDs"
        static let hasCompletedOnboarding = "sideband.prefs.hasCompletedOnboarding"
        static let preset = "minicpm.prefs.preset"
        static let tuningParams = "minicpm.prefs.tuningParams"
    }

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var surfaceFromLaunch = false
    @ObservationIgnored private var accentColorFromLaunch = false
    @ObservationIgnored private var appearanceFromLaunch = false
    @ObservationIgnored private var appLanguageFromLaunch = false
    @ObservationIgnored private var modelAutoloadGate = ModelLaunchAutoloadGate()

    var surfaceID: String { didSet { if !surfaceFromLaunch { defaults?.set(surfaceID, forKey: Keys.surfaceID) } } }
    var accentID: String { didSet { if !accentColorFromLaunch { defaults?.set(accentID, forKey: Keys.accentID) } } }
    var appearance: AppAppearance { didSet { if !appearanceFromLaunch { defaults?.set(appearance.rawValue, forKey: Keys.appearance) } } }
    var keepInMenuBar: Bool { didSet { defaults?.set(keepInMenuBar, forKey: Keys.keepInMenuBar) } }
    var appLanguage: AppInterfaceLanguage {
        didSet {
            CoreL10n.setLocaleOverride(appLanguage.effectiveLocale)
            guard !appLanguageFromLaunch else { return }
            defaults?.set(appLanguage.rawValue, forKey: Keys.appLanguage)
            if let defaults {
                switch appLanguage {
                case .system: defaults.removeObject(forKey: "AppleLanguages")
                case .zhHans: defaults.set(["zh-Hans"], forKey: "AppleLanguages")
                case .en: defaults.set(["en"], forKey: "AppleLanguages")
                }
            }
        }
    }
    var effectiveLocale: Locale { appLanguage.effectiveLocale }
    var launchAtLogin: Bool { didSet { defaults?.set(launchAtLogin, forKey: Keys.launchAtLogin) } }
    var replyFont: ReplyFont { didSet { defaults?.set(replyFont.rawValue, forKey: Keys.replyFont) } }
    var customReplyFontName: String { didSet { defaults?.set(customReplyFontName, forKey: Keys.customReplyFontName) } }
    var showsContextRing: Bool { didSet { defaults?.set(showsContextRing, forKey: Keys.showsContextRing) } }
    var customContextShortcut: String { didSet { defaults?.set(customContextShortcut, forKey: Keys.customContextShortcut) } }
    var defaultTemporary: Bool { didSet { defaults?.set(defaultTemporary, forKey: Keys.defaultTemporary) } }
    var autoLoadLastModelOnLaunch: Bool { didSet { defaults?.set(autoLoadLastModelOnLaunch, forKey: Keys.autoLoadLastModelOnLaunch) } }
    var autoShowCompanionInBackground: Bool { didSet { defaults?.set(autoShowCompanionInBackground, forKey: Keys.autoShowCompanionInBackground) } }
    var preventDisplaySleepDuringLive: Bool { didSet { defaults?.set(preventDisplaySleepDuringLive, forKey: Keys.preventDisplaySleepDuringLive) } }
    var idleTimeoutSeconds: Int? { didSet { defaults?.set(idleTimeoutSeconds ?? 0, forKey: Keys.idleTimeoutSeconds) } }
    var userCallName: String { didSet { defaults?.set(userCallName, forKey: Keys.userCallName) } }
    var customSystemPrompt: String { didSet { defaults?.set(customSystemPrompt, forKey: Keys.customSystemPrompt) } }
    var replyLanguagePreference: String { didSet { defaults?.set(replyLanguagePreference, forKey: Keys.replyLanguagePreference) } }
    var selectedPresetVoice: String { didSet { defaults?.set(selectedPresetVoice, forKey: Keys.selectedPresetVoice) } }
    var selectedPersonaID: String { didSet { defaults?.set(selectedPersonaID, forKey: Keys.selectedPersonaID) } }
    var personaPresets: [PersonaPresetItem] {
        didSet {
            if let data = try? JSONEncoder().encode(personaPresets) {
                defaults?.set(data, forKey: Keys.personaPresets)
            }
        }
    }
    var liveListenMode: String { didSet { defaults?.set(liveListenMode, forKey: Keys.liveListenMode) } }
    var interruptionMode: String { didSet { defaults?.set(interruptionMode, forKey: Keys.interruptionMode) } }
    var proactiveCooldownSeconds: Int { didSet { defaults?.set(proactiveCooldownSeconds, forKey: Keys.proactiveCooldownSeconds) } }
    var proactivityLevel: ProactivityLevel { didSet { defaults?.set(proactivityLevel.rawValue, forKey: Keys.proactivityLevel) } }
    var presenceSensingEnabled: Bool { didSet { defaults?.set(presenceSensingEnabled, forKey: Keys.presenceSensingEnabled) } }
    var preferredCameraDeviceID: String { didSet { defaults?.set(preferredCameraDeviceID, forKey: Keys.preferredCameraDeviceID) } }
    var autoYieldOnMeetingContention: Bool { didSet { defaults?.set(autoYieldOnMeetingContention, forKey: Keys.autoYieldOnMeetingContention) } }
    var ambient24hTextRecall: Bool { didSet { defaults?.set(ambient24hTextRecall, forKey: Keys.ambient24hTextRecall) } }
    var syncDurableToAppleReminders: Bool { didSet { defaults?.set(syncDurableToAppleReminders, forKey: Keys.syncDurableToAppleReminders) } }
    var systemAudioCoListenMode: String { didSet { defaults?.set(systemAudioCoListenMode, forKey: Keys.systemAudioCoListenMode) } }
    var idleAutoUnloadMinutes: Int { didSet { defaults?.set(idleAutoUnloadMinutes, forKey: Keys.idleAutoUnloadMinutes) } }
    var batteryPowerSaveOnUnplugged: Bool { didSet { defaults?.set(batteryPowerSaveOnUnplugged, forKey: Keys.batteryPowerSaveOnUnplugged) } }
    var externalImportCopiesToManaged: Bool { didSet { defaults?.set(externalImportCopiesToManaged, forKey: Keys.externalImportCopiesToManaged) } }
    var routingMode: String { didSet { defaults?.set(routingMode, forKey: Keys.routingMode) } }
    var defaultDeepThinking: Bool { didSet { defaults?.set(defaultDeepThinking, forKey: Keys.defaultDeepThinking) } }
    var offlineMode: Bool { didSet { defaults?.set(offlineMode, forKey: Keys.offlineMode) } }
    var appLockEnabled: Bool { didSet { defaults?.set(appLockEnabled, forKey: Keys.appLockEnabled) } }
    var appLockTimeoutMinutes: Int { didSet { defaults?.set(appLockTimeoutMinutes, forKey: Keys.appLockTimeoutMinutes) } }
    var isAppLocked: Bool = false
    var retainUserMicAudio: Bool { didSet { defaults?.set(retainUserMicAudio, forKey: Keys.retainUserMicAudio) } }
    var retainModelVoiceAudio: Bool { didSet { defaults?.set(retainModelVoiceAudio, forKey: Keys.retainModelVoiceAudio) } }
    var retainSystemCoListenAudio: Bool { didSet { defaults?.set(retainSystemCoListenAudio, forKey: Keys.retainSystemCoListenAudio) } }
    var privacyWindowBlacklist: [String] { didSet { defaults?.set(privacyWindowBlacklist, forKey: Keys.privacyWindowBlacklist) } }
    var saveHistory: Bool { didSet { defaults?.set(saveHistory, forKey: Keys.saveHistory) } }
    var autoCleanDays: Int { didSet { defaults?.set(autoCleanDays, forKey: Keys.autoCleanDays) } }
    var autoRememberPreferences: Bool { didSet { defaults?.set(autoRememberPreferences, forKey: Keys.autoRememberPreferences) } }
    var globalPreferences: [String] { didSet { defaults?.set(globalPreferences, forKey: Keys.globalPreferences) } }
    var spotlightIndexEnabled: Bool { didSet { defaults?.set(spotlightIndexEnabled, forKey: Keys.spotlightIndexEnabled) } }
    var iCloudSyncEnabled: Bool { didSet { defaults?.set(iCloudSyncEnabled, forKey: Keys.iCloudSyncEnabled) } }
    var iCloudSyncScope: String { didSet { defaults?.set(iCloudSyncScope, forKey: Keys.iCloudSyncScope) } }
    var pinnedConversationIDs: Set<UUID> {
        didSet {
            defaults?.set(pinnedConversationIDs.map(\.uuidString), forKey: Keys.pinnedConversationIDs)
        }
    }
    var hasCompletedOnboarding: Bool { didSet { defaults?.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) } }

    var preset: RunPreset { didSet { defaults?.set(preset.rawValue, forKey: Keys.preset) } }
    var tuningParams: DuplexTuningParams {
        didSet {
            if let data = try? JSONEncoder().encode(tuningParams) {
                defaults?.set(data, forKey: Keys.tuningParams)
            }
        }
    }

    var audioRetentionPolicy: AudioRetentionPolicy {
        AudioRetentionPolicy(
            userMic: retainUserMicAudio,
            modelVoice: retainModelVoiceAudio,
            systemAudio: retainSystemCoListenAudio
        )
    }

    var idleAutoUnloadPolicy: IdleAutoUnloadPolicy {
        idleAutoUnloadMinutes > 0
            ? IdleAutoUnloadPolicy(enabled: true, minutes: idleAutoUnloadMinutes)
            : .never
    }

    var activePersonaTitle: String {
        personaPresets.first { $0.id == selectedPersonaID }?.title ?? AppLS("日常伴侣")
    }

    private var activePersonaIndex: Int? {
        personaPresets.firstIndex { $0.id == selectedPersonaID } ?? personaPresets.indices.first
    }

    /// Natural-language attention notes ("可以主动开口的情况") owned by the active persona preset.
    var activeAttentionNotes: [String] {
        get {
            guard let index = activePersonaIndex else { return [] }
            return personaPresets[index].attentionNotes
        }
        set {
            guard let index = activePersonaIndex else { return }
            personaPresets[index].attentionNotes = PersonaPresetItem.normalizedNotes(newValue)
        }
    }

    func appendAttentionNoteToActivePersona(_ note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = activePersonaIndex else { return }
        personaPresets[index] = personaPresets[index].addingAttentionNote(trimmed)
    }

    func toggleAttentionNoteTemplate(_ template: AttentionNoteTemplate) {
        guard let index = activePersonaIndex else { return }
        if personaPresets[index].attentionNotes.contains(template.text) {
            personaPresets[index].attentionNotes.removeAll { $0 == template.text }
        } else {
            personaPresets[index] = personaPresets[index].addingAttentionNote(template.text)
        }
    }

    func removeAttentionNote(_ note: String) {
        guard let index = activePersonaIndex else { return }
        personaPresets[index].attentionNotes.removeAll { $0 == note }
    }

    var effectiveLiveSystemPrompt: String {
        PersonaPresetItem.composeLiveSystemPrompt(
            callName: userCallName,
            replyLanguagePreference: replyLanguagePreference,
            systemPrompt: customSystemPrompt,
            attentionNotes: activeAttentionNotes,
            proactivityLevel: proactivityLevel
        )
    }

    func applyPersonaByTitle(_ title: String) {
        guard let item = personaPresets.first(where: { $0.title == title }) else { return }
        selectedPersonaID = item.id
        customSystemPrompt = item.systemPrompt
        replyLanguagePreference = item.replyLanguage
        selectedPresetVoice = item.defaultVoice
        proactiveCooldownSeconds = item.proactiveCooldownSeconds
    }

    init(launch: LaunchArguments = LaunchArguments(), defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        let migrated = ThemeCatalog.migrateLegacyThemeID(defaults?.string(forKey: Keys.legacyThemeID))
        let savedSurface = defaults?.string(forKey: Keys.surfaceID).map { SurfaceCatalog.resolve($0).id } ?? migrated.surfaceID
        let savedAccentID = defaults?.string(forKey: Keys.accentID).map { ModelAccentCatalog.resolve($0).id } ?? migrated.accentID
        let savedAppearance = defaults?.string(forKey: Keys.appearance).flatMap(AppAppearance.init(rawValue:)) ?? .system
        let savedKeep = defaults?.object(forKey: Keys.keepInMenuBar) as? Bool ?? true
        let savedFont = defaults?.string(forKey: Keys.replyFont).map(ReplyFont.init(persistedRawValue:)) ?? .system
        let savedCustomFont = defaults?.string(forKey: Keys.customReplyFontName) ?? ""
        let savedTemporary = defaults?.object(forKey: Keys.defaultTemporary) as? Bool ?? false
        let savedAutoCompanion = defaults?.object(forKey: Keys.autoShowCompanionInBackground) as? Bool ?? true
        let savedPreventSleep = defaults?.object(forKey: Keys.preventDisplaySleepDuringLive) as? Bool ?? true
        let savedIdleTimeout: Int?
        if let rawTimeout = defaults?.object(forKey: Keys.idleTimeoutSeconds) as? Int {
            savedIdleTimeout = rawTimeout > 0 ? rawTimeout : nil
        } else {
            savedIdleTimeout = 600
        }
        let savedPreset = defaults?.string(forKey: Keys.preset).flatMap(RunPreset.init(rawValue:)) ?? .balanced
        let savedTuning = defaults?.data(forKey: Keys.tuningParams)
            .flatMap { try? JSONDecoder().decode(DuplexTuningParams.self, from: $0) }
            ?? .forPreset(savedPreset)

        if let s = launch.flagValue("-surface") ?? launch.flagValue("-theme") {
            surfaceFromLaunch = true
            let resolved = SurfaceCatalog.all.contains { $0.id == s } ? s : ThemeCatalog.migrateLegacyThemeID(s).surfaceID
            self.surfaceID = SurfaceCatalog.resolve(resolved).id
        } else {
            self.surfaceID = savedSurface
        }
        if let c = launch.flagValue("-accent-color") {
            accentColorFromLaunch = true
            self.accentID = ModelAccentCatalog.resolve(c).id
        } else {
            self.accentID = savedAccentID
        }
        if let a = launch.flagValue("-appearance").flatMap(AppAppearance.init(rawValue:)) {
            appearanceFromLaunch = true
            self.appearance = a
        } else {
            self.appearance = savedAppearance
        }

        self.keepInMenuBar = savedKeep
        let initialLanguage: AppInterfaceLanguage
        if let rawLang = launch.flagValue("-app-language") {
            appLanguageFromLaunch = true
            initialLanguage = AppInterfaceLanguage(persistedRawValue: rawLang)
        } else if defaults == nil {
            // Preview scenarios without an explicit `-app-language` flag default to the zh-Hans source locale.
            initialLanguage = .zhHans
        } else {
            initialLanguage = AppInterfaceLanguage(persistedRawValue: defaults?.string(forKey: Keys.appLanguage))
        }
        self.appLanguage = initialLanguage
        CoreL10n.setLocaleOverride(initialLanguage.effectiveLocale)
        self.launchAtLogin = defaults?.object(forKey: Keys.launchAtLogin) as? Bool ?? false
        self.replyFont = savedFont
        self.customReplyFontName = savedCustomFont
        self.showsContextRing = defaults?.object(forKey: Keys.showsContextRing) as? Bool ?? false
        self.customContextShortcut = defaults?.string(forKey: Keys.customContextShortcut) ?? ""
        self.defaultTemporary = savedTemporary
        self.autoLoadLastModelOnLaunch = defaults?.bool(forKey: Keys.autoLoadLastModelOnLaunch) ?? false
        self.autoShowCompanionInBackground = savedAutoCompanion
        self.preventDisplaySleepDuringLive = savedPreventSleep
        self.idleTimeoutSeconds = savedIdleTimeout
        self.userCallName = defaults?.string(forKey: Keys.userCallName) ?? ""
        self.customSystemPrompt = defaults?.string(forKey: Keys.customSystemPrompt) ?? ""
        self.replyLanguagePreference = defaults?.string(forKey: Keys.replyLanguagePreference) ?? "跟随输入"
        self.selectedPresetVoice = defaults?.string(forKey: Keys.selectedPresetVoice) ?? "温和自然"
        self.selectedPersonaID = defaults?.string(forKey: Keys.selectedPersonaID) ?? "companion"
        self.personaPresets = defaults?.data(forKey: Keys.personaPresets)
            .flatMap { try? JSONDecoder().decode([PersonaPresetItem].self, from: $0) }
            ?? PersonaPresetItem.defaults
        self.liveListenMode = defaults?.string(forKey: Keys.liveListenMode) ?? "freeTalk"
        self.interruptionMode = defaults?.string(forKey: Keys.interruptionMode) ?? "manual"
        self.proactiveCooldownSeconds = defaults?.object(forKey: Keys.proactiveCooldownSeconds) as? Int ?? 45
        self.proactivityLevel = defaults?.string(forKey: Keys.proactivityLevel)
            .flatMap(ProactivityLevel.init(rawValue:)) ?? .quietObserver
        self.presenceSensingEnabled = defaults?.object(forKey: Keys.presenceSensingEnabled) as? Bool ?? false
        self.preferredCameraDeviceID = defaults?.string(forKey: Keys.preferredCameraDeviceID) ?? ""
        self.autoYieldOnMeetingContention = defaults?.object(forKey: Keys.autoYieldOnMeetingContention) as? Bool ?? true
        self.ambient24hTextRecall = defaults?.object(forKey: Keys.ambient24hTextRecall) as? Bool ?? false
        self.syncDurableToAppleReminders = defaults?.object(forKey: Keys.syncDurableToAppleReminders) as? Bool ?? true
        self.systemAudioCoListenMode = defaults?.string(forKey: Keys.systemAudioCoListenMode) ?? "app"
        self.idleAutoUnloadMinutes = defaults?.object(forKey: Keys.idleAutoUnloadMinutes) as? Int ?? 30
        self.batteryPowerSaveOnUnplugged = defaults?.object(forKey: Keys.batteryPowerSaveOnUnplugged) as? Bool ?? false
        self.externalImportCopiesToManaged = defaults?.object(forKey: Keys.externalImportCopiesToManaged) as? Bool ?? true
        self.routingMode = defaults?.string(forKey: Keys.routingMode) ?? "auto"
        self.defaultDeepThinking = defaults?.object(forKey: Keys.defaultDeepThinking) as? Bool ?? false
        self.offlineMode = defaults?.object(forKey: Keys.offlineMode) as? Bool ?? false
        let savedAppLock = defaults?.object(forKey: Keys.appLockEnabled) as? Bool ?? false
        self.appLockEnabled = savedAppLock
        self.appLockTimeoutMinutes = defaults?.object(forKey: Keys.appLockTimeoutMinutes) as? Int ?? 5
        // The lock screen has no LocalAuthentication yet; never restore a persisted lock at launch.
        self.isAppLocked = false
        self.retainUserMicAudio = defaults?.object(forKey: Keys.retainUserMicAudio) as? Bool ?? true
        self.retainModelVoiceAudio = defaults?.object(forKey: Keys.retainModelVoiceAudio) as? Bool ?? true
        self.retainSystemCoListenAudio = defaults?.object(forKey: Keys.retainSystemCoListenAudio) as? Bool ?? true
        self.privacyWindowBlacklist = defaults?.stringArray(forKey: Keys.privacyWindowBlacklist) ?? ["1Password", "钥匙串访问", "系统设置"]
        self.saveHistory = defaults?.object(forKey: Keys.saveHistory) as? Bool ?? true
        self.autoCleanDays = defaults?.object(forKey: Keys.autoCleanDays) as? Int ?? 0
        self.autoRememberPreferences = defaults?.object(forKey: Keys.autoRememberPreferences) as? Bool ?? true
        self.globalPreferences = defaults?.stringArray(forKey: Keys.globalPreferences) ?? []
        self.spotlightIndexEnabled = defaults?.object(forKey: Keys.spotlightIndexEnabled) as? Bool ?? false
        // CloudKit sync is not implemented yet; never restore a persisted "on" state that would claim syncing.
        self.iCloudSyncEnabled = false
        self.iCloudSyncScope = defaults?.string(forKey: Keys.iCloudSyncScope) ?? "lightweight"
        let savedPins = defaults?.stringArray(forKey: Keys.pinnedConversationIDs) ?? []
        self.pinnedConversationIDs = Set(savedPins.compactMap(UUID.init(uuidString:)))
        self.hasCompletedOnboarding = launch.contains("-onboarding")
            ? false
            : (defaults?.bool(forKey: Keys.hasCompletedOnboarding) ?? false)
        self.preset = savedPreset
        self.tuningParams = savedTuning
    }

    func claimModelAutoloadOnLaunch(store: DuplexSessionStore, hasSavedDirectory: Bool) -> Bool {
        modelAutoloadGate.claim(enabled: autoLoadLastModelOnLaunch,
                                hasSavedDirectory: hasSavedDirectory, bundleState: store.bundleState)
    }

    func savedDeveloperMode() -> Bool {
        if let value = defaults?.object(forKey: Keys.developerMode) as? Bool { return value }
        return defaults?.object(forKey: Keys.legacyShowsTechInfo) as? Bool ?? false
    }

    func saveDeveloperMode(_ value: Bool) {
        defaults?.set(value, forKey: Keys.developerMode)
        defaults?.removeObject(forKey: Keys.legacyShowsTechInfo)
    }

    func resetToDefaults() {
        surfaceFromLaunch = false
        accentColorFromLaunch = false
        appearanceFromLaunch = false
        appLanguageFromLaunch = false
        surfaceID = SurfaceCatalog.defaultID
        accentID = ModelAccentCatalog.defaultID
        appearance = .system
        keepInMenuBar = true
        appLanguage = .system
        launchAtLogin = false
        replyFont = .system
        customReplyFontName = ""
        showsContextRing = false
        customContextShortcut = ""
        defaultTemporary = false
        autoLoadLastModelOnLaunch = false
        autoShowCompanionInBackground = true
        preventDisplaySleepDuringLive = true
        idleTimeoutSeconds = 600
        userCallName = ""
        customSystemPrompt = ""
        replyLanguagePreference = "跟随输入"
        selectedPresetVoice = "温和自然"
        selectedPersonaID = "companion"
        personaPresets = PersonaPresetItem.defaults
        liveListenMode = "freeTalk"
        interruptionMode = "manual"
        proactiveCooldownSeconds = 45
        proactivityLevel = .quietObserver
        presenceSensingEnabled = false
        preferredCameraDeviceID = ""
        autoYieldOnMeetingContention = true
        ambient24hTextRecall = false
        syncDurableToAppleReminders = true
        systemAudioCoListenMode = "app"
        idleAutoUnloadMinutes = 30
        batteryPowerSaveOnUnplugged = false
        externalImportCopiesToManaged = true
        routingMode = "auto"
        defaultDeepThinking = false
        offlineMode = false
        appLockEnabled = false
        appLockTimeoutMinutes = 5
        isAppLocked = false
        retainUserMicAudio = true
        retainModelVoiceAudio = true
        retainSystemCoListenAudio = true
        privacyWindowBlacklist = ["1Password", "钥匙串访问", "系统设置"]
        saveHistory = true
        autoCleanDays = 0
        autoRememberPreferences = true
        globalPreferences = []
        spotlightIndexEnabled = false
        iCloudSyncEnabled = false
        iCloudSyncScope = "lightweight"
        pinnedConversationIDs = []
        preset = .balanced
        tuningParams = .forPreset(.balanced)
        saveDeveloperMode(false)
    }
}

final class MiniCPMAppDelegate: NSObject, NSApplicationDelegate {
    static var keepsRunningInMenuBar = true
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !Self.keepsRunningInMenuBar
    }
}

@main
struct MiniCPMApp: App {
    @NSApplicationDelegateAdaptor(MiniCPMAppDelegate.self) private var delegate
    private let launch = LaunchArguments()
    private let logger = Logger(subsystem: "Sidelamp", category: "App")
    @State private var prefs: AppPreferences
    @State private var store: DuplexSessionStore
    @State private var savedModels: SavedModelDirectoryStore
    @State private var workspace: MacWorkspaceController
    @State private var companion = MacCompanionPanelController()
    @State private var lifecycleMonitor = MacSystemLifecycleMonitor()
    @State private var settingsRouter = SettingsNavigationRouter()
    @State private var switchGuard: GenerationSwitchGuard
    @State private var hotKeys: GlobalHotKeyCenter
    @State private var downloads: ModelDownloadCenter
    @State private var showsMenuBarItem = true
    @State private var redactionWindowPinned = true

    /// Application Support/Sidelamp directory excluded from whole-machine backups (`system-integration.md`).
    private static func sidelampSupportDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var directory = appSupport.appendingPathComponent("Sidelamp", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        return directory
    }

    init() {
        let launch = LaunchArguments()
        #if DEBUG
        // `-preview-scenario <name>`: seed the real app from the preview fixtures (in-memory store, no
        // persistence, no saved-preference writes) so window chrome, HUD and menu bar can be checked per state.
        let previewScenario = launch.flagValue("-preview-scenario").flatMap(PreviewScenario.init(rawValue:))
        let isPreviewScenario = previewScenario != nil
        #else
        let isPreviewScenario = false
        #endif
        let initialPrefs = AppPreferences(launch: launch, defaults: isPreviewScenario ? nil : .standard)
        if isPreviewScenario {
            initialPrefs.autoLoadLastModelOnLaunch = false
            if !launch.contains("-onboarding") { initialPrefs.hasCompletedOnboarding = true }
        }
        _prefs = State(initialValue: initialPrefs)
        let initialSavedModels = SavedModelDirectoryStore(defaults: .standard)
        _savedModels = State(initialValue: initialSavedModels)

        let initialCompanion = MacCompanionPanelController()
        initialCompanion.autoShowInBackground = initialPrefs.autoShowCompanionInBackground
        _companion = State(initialValue: initialCompanion)

        let initialMonitor = MacSystemLifecycleMonitor()
        initialMonitor.preventDisplaySleep = initialPrefs.preventDisplaySleepDuringLive
        _lifecycleMonitor = State(initialValue: initialMonitor)

        let omniAdapter = OmniDuplexAdapter()
        let turnBasedAdapter = TurnBasedSpecialistAdapter()
        let runtime = DualEngineRuntimeRouter(omni: omniAdapter, turnBased: turnBasedAdapter)
        let conversationsDirectory = MacDesktopActions.conversationsDirectory()
        let sidelampDirectory = Self.sidelampSupportDirectory()
        let remindersURL = sidelampDirectory.appendingPathComponent("reminders.json", isDirectory: false)
        let ambientRecallURL = sidelampDirectory.appendingPathComponent("ambient-recall.json", isDirectory: false)
        let reminderSync = EventKitReminderSync()

        let audioHost = MacAudioHost(
            recordingsDirectory: MacDesktopActions.recordingsDirectory(),
            conversationsDirectory: conversationsDirectory,
            trackRetentionPolicy: MacAudioHostAdapter.mapRetention(initialPrefs.audioRetentionPolicy)
        )
        audioHost.autoYieldAmbientOnContention = initialPrefs.autoYieldOnMeetingContention
        let mediaHostAdapter = MacAudioHostAdapter(audioHost: audioHost)

        func makeProductionStore() -> DuplexSessionStore {
            DuplexSessionStore(
                runtime: runtime,
                mediaHost: mediaHostAdapter,
                platformVerified: [
                    .liveVoice, .visionStillFrame, .screenSharing, .duplexTextInject, .voiceCloning,
                    .turnBasedText, .turnBasedVisionDocs, .localDirectoryImport
                ],
                conversationsDirectory: conversationsDirectory,
                remindersPersistenceURL: remindersURL,
                systemReminderSync: reminderSync,
                ambientRecallPersistenceURL: ambientRecallURL
            )
        }
        #if DEBUG
        let createdStore = previewScenario.map(PreviewFixtures.makeStore) ?? makeProductionStore()
        if let previewScenario {
            Task { await PreviewFixtures.seedAsync(previewScenario, into: createdStore) }
        }
        #else
        let createdStore = makeProductionStore()
        #endif
        createdStore.isDeveloperMode = initialPrefs.savedDeveloperMode()
        createdStore.idleTimeoutSeconds = initialPrefs.idleTimeoutSeconds
        createdStore.customSystemPrompt = initialPrefs.effectiveLiveSystemPrompt
        createdStore.offlineMode = initialPrefs.offlineMode
        createdStore.backupOn = initialPrefs.iCloudSyncEnabled
        createdStore.proactivityLevel = initialPrefs.proactivityLevel
        createdStore.audioRetention = initialPrefs.audioRetentionPolicy
        createdStore.idleAutoUnloadPolicy = initialPrefs.idleAutoUnloadPolicy
        createdStore.ambient24hTextRecall = initialPrefs.ambient24hTextRecall
        createdStore.reminders.syncDurableToAppleReminders = initialPrefs.syncDurableToAppleReminders
        createdStore.onAttentionNoteConfirmed = { [weak initialPrefs] note in
            initialPrefs?.appendAttentionNoteToActivePersona(note)
        }
        createdStore.onPreferenceConfirmed = { [weak initialPrefs] pref in
            guard let initialPrefs, !initialPrefs.globalPreferences.contains(pref) else { return }
            initialPrefs.globalPreferences.append(pref)
        }
        createdStore.restoreSavedTuning(preset: initialPrefs.preset, params: initialPrefs.tuningParams)
        if !isPreviewScenario, initialPrefs.presenceSensingEnabled {
            do {
                try createdStore.setPresenceSensingEnabled(true, deviceUniqueID: initialPrefs.preferredCameraDeviceID)
            } catch {
                initialPrefs.presenceSensingEnabled = false
            }
        }

        if !isPreviewScenario {
            initialMonitor.hardwareProbe.startObserving(store: createdStore)
        }
        initialMonitor.onTriggeredReminders = { [weak initialCompanion] deliveries in
            if deliveries.contains(where: { $0.route == .overlayCard }) {
                initialCompanion?.surfaceForReminderTrigger()
            }
        }
        initialMonitor.onAwayReturn = { [weak initialCompanion] summary in
            if !summary.missedReminders.isEmpty {
                initialCompanion?.surfaceForReminderTrigger()
            }
        }
        if !isPreviewScenario {
            initialMonitor.startObserving(store: createdStore, audioHost: audioHost, reminderSync: reminderSync)
        }

        runtime.onSystemPressureChanged = { [weak createdStore] level in
            Task { await createdStore?.applySystemPressure(level) }
        }
        turnBasedAdapter.weightResolver = { [weak initialSavedModels] profile in
            initialSavedModels?.peekSpecialistLocation(for: profile.id)
        }
        turnBasedAdapter.tuningParamsProvider = { [weak createdStore] in
            createdStore?.params ?? .forPreset(.balanced)
        }
        runtime.omniBundleRequestProvider = { [weak createdStore, weak initialSavedModels] in
            guard let createdStore else { return nil }
            if let initialSavedModels, let directory = try? initialSavedModels.resolveDirectoryURL() {
                if let validation = try? OmniDuplexAdapter.validateOmniDirectory(directory) {
                    return BundleLoadRequest(
                        directoryURL: directory,
                        modelFilename: validation.modelFilename,
                        params: createdStore.params,
                        enableVision: false
                    )
                }
                directory.stopAccessingSecurityScopedResource()
            }
            if let managed = MacDesktopActions.managedModelDirectory(for: ModelCatalog.omni45),
               let validation = try? OmniDuplexAdapter.validateOmniDirectory(managed) {
                return BundleLoadRequest(
                    directoryURL: managed,
                    modelFilename: validation.modelFilename,
                    params: createdStore.params,
                    enableVision: false
                )
            }
            return nil
        }
        let createdWorkspace = MacWorkspaceController(
            store: createdStore,
            audioHost: audioHost,
            reminderSync: reminderSync
        )
        turnBasedAdapter.attachmentDataProvider = { [weak createdWorkspace] attachment in
            guard let asset = attachment.asset else { return nil }
            return createdWorkspace?.loadAttachmentImageData(asset)
        }
        _workspace = State(initialValue: createdWorkspace)
        _store = State(initialValue: createdStore)
        _switchGuard = State(initialValue: GenerationSwitchGuard(
            store: createdStore, defaults: isPreviewScenario ? nil : .standard
        ))
        let initialHotKeys = GlobalHotKeyCenter(defaults: isPreviewScenario ? nil : .standard)
        initialHotKeys.onPress = { [weak initialCompanion] in initialCompanion?.toggle() }
        _hotKeys = State(initialValue: initialHotKeys)

        // Managed downloads: offline mode blocks them (`I3`); every request actually sent is logged (`I7`).
        #if DEBUG
        let previewDownloads = isPreviewScenario ? PreviewFixtures.makeDownloadCenter(store: createdStore) : nil
        if let previewDownloads { Task { await PreviewFixtures.seedDownloads(previewDownloads) } }
        #else
        let previewDownloads: ModelDownloadCenter? = nil
        #endif
        _downloads = State(initialValue: previewDownloads ?? ModelDownloadCenter(
            manifests: ModelDownloadCatalog.manifests(launch: launch),
            transport: URLSessionModelDownloadTransport(modelsRoot: MacDesktopActions.managedModelsDirectory()),
            networkLog: NetworkActivityLog(persistenceURL: sidelampDirectory.appendingPathComponent("network-log.json")),
            isOffline: { [weak createdStore] in createdStore?.offlineMode ?? true }
        ))
    }

    private var menuBarPresenceState: SidelampMenuBarIcon.PresenceState {
        // L1 invariant: show cinnabar capture dot whenever hardware is actively capturing on any channel.
        if store.hardwareCapture.isAnyCapturing {
            return .continuous(isCapturing: true)
        }
        switch store.presenceMode {
        case .standby:
            return .standby
        case .wake:
            return .wake
        case .continuousAmbient:
            return .continuous(isCapturing: false)
        }
    }

    var body: some Scene {
        Window("Sidelamp", id: "main") {
            MacMainWindowView(
                launch: launch,
                prefs: prefs,
                store: store,
                savedModels: savedModels,
                companion: companion,
                workspace: workspace,
                settingsRouter: settingsRouter
            )
            .minicpmTheme(surfaceID: prefs.surfaceID, accentID: prefs.accentID, appearance: prefs.appearance)
            .environment(\.locale, prefs.effectiveLocale)
            .generationSwitchConfirmation(switchGuard)
            .environment(\.companionHotKey, hotKeys)
            .environment(\.modelDownloads, downloads)
            .task { await downloads.refreshKeptPartials() }
            .onChange(of: prefs.appLanguage, initial: true) { _, next in
                CoreL10n.setLocaleOverride(next.effectiveLocale)
                syncCompanionTheme()
            }
            .onChange(of: prefs.keepInMenuBar, initial: true) { _, keeps in
                showsMenuBarItem = keeps
                MiniCPMAppDelegate.keepsRunningInMenuBar = keeps
            }
            .onChange(of: prefs.surfaceID, initial: true) { _, _ in syncCompanionTheme() }
            .onChange(of: prefs.accentID, initial: true) { _, _ in syncCompanionTheme() }
            .onChange(of: prefs.appearance, initial: true) { _, _ in syncCompanionTheme() }
            .onChange(of: store.isDeveloperMode) { _, next in
                prefs.saveDeveloperMode(next)
            }
            .onChange(of: prefs.autoShowCompanionInBackground, initial: true) { _, next in
                companion.autoShowInBackground = next
            }
            .onChange(of: prefs.preventDisplaySleepDuringLive, initial: true) { _, next in
                lifecycleMonitor.preventDisplaySleep = next
            }
            .onChange(of: prefs.effectiveLiveSystemPrompt, initial: true) { _, next in
                store.customSystemPrompt = next
            }
            .onChange(of: prefs.offlineMode, initial: true) { _, next in
                store.offlineMode = next
                if next { downloads.pauseAll() }
            }
            .onChange(of: prefs.iCloudSyncEnabled, initial: true) { _, next in
                store.backupOn = next
            }
            .onChange(of: prefs.proactivityLevel, initial: true) { _, next in
                store.proactivityLevel = next
            }
            .onChange(of: prefs.autoYieldOnMeetingContention, initial: true) { _, next in
                workspace.syncAutoYieldOnContention(next)
            }
            .onChange(of: prefs.audioRetentionPolicy, initial: true) { _, next in
                workspace.syncAudioRetention(next)
            }
            .onChange(of: prefs.idleAutoUnloadPolicy, initial: true) { _, next in
                store.idleAutoUnloadPolicy = next
            }
            .onChange(of: prefs.ambient24hTextRecall, initial: true) { _, next in
                store.ambient24hTextRecall = next
            }
            .onChange(of: prefs.syncDurableToAppleReminders, initial: true) { _, next in
                store.reminders.syncDurableToAppleReminders = next
            }
            .onChange(of: store.reminders.items) { _, _ in
                // Preview-seeded reminders must never schedule real user notifications.
                guard !launch.contains("-preview-scenario") else { return }
                workspace.syncReminderNotifications()
            }
            .onChange(of: store.isTemporary) { _, isTemp in
                if isTemp {
                    workspace.audioHost.clearAmbientBuffer()
                }
            }
            .onChange(of: store.idleTimeoutSeconds) { _, next in
                if prefs.idleTimeoutSeconds != next { prefs.idleTimeoutSeconds = next }
            }
            .onChange(of: store.preset) { _, next in
                if prefs.preset != next {
                    prefs.preset = next
                }
            }
            .onChange(of: store.params) { _, next in
                if prefs.tuningParams != next {
                    prefs.tuningParams = next
                }
            }
            .onChange(of: store.lifecycle, initial: true) { _, _ in
                lifecycleMonitor.syncSleepAssertion(for: store)
            }
            .onChange(of: store.presenceMode, initial: true) { _, _ in
                lifecycleMonitor.syncSleepAssertion(for: store)
            }
        }
        .defaultSize(width: 1200, height: 780)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .commands {
            MiniCPMCommands(
                companion: companion, store: store, prefs: prefs, workspace: workspace,
                switchGuard: switchGuard, hotKeys: hotKeys
            )
        }

        Window("诊断与性能", id: "performance-monitor") {
            PerformanceMonitorView(store: store)
                .id(prefs.appLanguage)
                .navigationTitle(AppLS("诊断与性能"))
                .minicpmTheme(surfaceID: prefs.surfaceID, accentID: prefs.accentID, appearance: prefs.appearance)
                .environment(\.locale, prefs.effectiveLocale)
        }
        .defaultSize(width: 860, height: 740)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("隐私脱敏", id: "local-redaction") {
            LocalRedactionStandaloneHost(isPinned: $redactionWindowPinned)
                .id(prefs.appLanguage)
                .navigationTitle(AppLS("隐私脱敏"))
                .minicpmTheme(surfaceID: prefs.surfaceID, accentID: prefs.accentID, appearance: prefs.appearance)
                .environment(\.locale, prefs.effectiveLocale)
        }
        .windowLevel(redactionWindowPinned ? .floating : .normal)
        .defaultSize(width: 680, height: 560)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            MacSettingsView(
                prefs: prefs,
                store: store,
                savedModels: savedModels,
                companion: companion,
                lifecycleMonitor: lifecycleMonitor,
                workspace: workspace,
                settingsRouter: settingsRouter
            )
            .environment(\.companionHotKey, hotKeys)
            .environment(\.modelDownloads, downloads)
            .minicpmTheme(surfaceID: prefs.surfaceID, accentID: prefs.accentID, appearance: prefs.appearance)
            .environment(\.locale, prefs.effectiveLocale)
        }

        MenuBarExtra(isInserted: $showsMenuBarItem) {
            MacMenuBarView(store: store, companion: companion, prefs: prefs, workspace: workspace)
                .id(prefs.appLanguage)
                .environment(\.generationSwitchGuard, switchGuard)
                .environment(\.companionHotKey, hotKeys)
                .minicpmTheme(surfaceID: prefs.surfaceID, accentID: prefs.accentID, appearance: prefs.appearance)
                .environment(\.locale, prefs.effectiveLocale)
        } label: {
            SidelampMenuBarIcon(state: menuBarPresenceState)
                .minicpmTheme(surfaceID: prefs.surfaceID, accentID: prefs.accentID, appearance: prefs.appearance)
                .environment(\.locale, prefs.effectiveLocale)
        }
        .menuBarExtraStyle(.window)
    }

    private func syncCompanionTheme() {
        companion.updateTheme(surfaceID: prefs.surfaceID, accentID: prefs.accentID, appearance: prefs.appearance)
    }
}

private struct LocalRedactionStandaloneHost: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @Binding var isPinned: Bool

    var body: some View {
        LocalRedactionView(
            isPinned: $isPinned,
            onClose: { dismissWindow(id: "local-redaction") }
        )
    }
}

extension FocusedValues {
    /// Main-window model panel presentation, so the low-prominence manual entry can live in the app menu (⌘K).
    @Entry var showsModelSwitcher: Binding<Bool>?
}

private struct MiniCPMCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedBinding(\.showsModelSwitcher) private var showsModelSwitcher
    let companion: MacCompanionPanelController
    let store: DuplexSessionStore
    let prefs: AppPreferences
    let workspace: MacWorkspaceController
    let switchGuard: GenerationSwitchGuard
    let hotKeys: GlobalHotKeyCenter

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("新建对话") {
                switchGuard.perform {
                    try? store.createNewConversation(
                        isTemporary: prefs.defaultTemporary && !store.isLiveNonEnded
                    )
                }
            }
            .keyboardShortcut("n", modifiers: .command)
        }

        CommandGroup(before: .sidebar) {
            Button(companion.isVisible ? AppLS("隐藏伴侣浮条") : AppLS("显示伴侣浮条")) {
                companion.configure(
                    store: store,
                    prefs: prefs,
                    workspace: workspace,
                    openMainWindow: {
                        openWindow(id: "main")
                        NSApp.activate()
                    }
                )
                companion.toggle()
            }
            // Mirrors the global hotkey so the menu shows it; the Carbon registration handles the press.
            .keyboardShortcut(hotKeys.combo.keyboardShortcut)

            Button("诊断与性能") {
                openWindow(id: "performance-monitor")
                NSApp.activate()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])

            Button("选择模型…") { showsModelSwitcher = true }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(showsModelSwitcher == nil || store.isLiveNonEnded)

            Button("隐私脱敏…") {
                openWindow(id: "local-redaction")
                NSApp.activate()
            }
        }
    }
}
