import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
@testable import MiniCPMDuplexUI
import SwiftUI
import Testing

@MainActor
private final class UIStubRuntime: AssistantRuntime {
    var capabilities: Set<RuntimeCapability> = [.liveVoice, .turnBasedText, .turnBasedVisionDocs, .visionStillFrame]
    var onEvent: (@MainActor (RuntimeEvent) -> Void)?

    func loadBundle(_ request: BundleLoadRequest) async throws {}
    func unloadBundle() async throws {}
    func startLiveSession(_ request: SessionStartRequest) async throws {}
    func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {}
    func interrupt() async throws {}
    func setForceListen(_ enabled: Bool) async throws {}
    func updateLiveParams(listenProbScale: Double) async throws {}
    func suspend() async throws {}
    func resume() async throws {}
    func finish() async throws {}
    func abortAndTerminate() async {}
}

@MainActor
private final class UIStubMediaHost: MediaHost {
    var captureTruth = HardwareCaptureTruth()
    var currentOutputRoute: AudioOutputRoute = .privateHeadphones
    var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)?
    var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)?
    var onWaveSample: (@MainActor (WaveLevelSample) -> Void)?
    var onCapturedAudioUnit: (@MainActor (Data) -> Void)?
    var onPlayedFramesAdvanced: (@MainActor (_ unitSeq: UInt64, _ epoch: UInt64, _ playedFrames: UInt64) -> Void)?

    func startAudioCapture(isTemporary: Bool) throws {
        captureTruth.micCapturing = true
        onCaptureTruthChanged?(captureTruth)
    }

    func setMicMuted(_ muted: Bool) {
        captureTruth.micCapturing = !muted
        onCaptureTruthChanged?(captureTruth)
    }

    func pauseAudioCapture() {
        captureTruth = HardwareCaptureTruth()
        onCaptureTruthChanged?(captureTruth)
    }

    func resumeAudioCapture() throws {
        captureTruth.micCapturing = true
        onCaptureTruthChanged?(captureTruth)
    }

    func stopAudioCapture() {
        captureTruth = HardwareCaptureTruth()
        onCaptureTruthChanged?(captureTruth)
    }

    func enqueueModelPlayback(_ pcm24k: Data, unitSeq: UInt64, epoch: UInt64) {}
    func flushPlaybackImmediately() {}
    func finalizeRecording() -> DualTrackRecordingRef? { nil }
    func reclaimRecording(_ ref: DualTrackRecordingRef) {}
}

@Suite("Sidelamp MiniCPMDuplexUI Tests", .serialized)
struct SidelampDuplexUITests {
    private static func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, calendar: Calendar) -> Date {
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        return calendar.date(from: components)!
    }

    @Test("Time-of-day rhythm dividers map 4 warm periods and stay off outside Ambient Stream")
    func timeOfDayRhythmDividers() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = Self.makeDate(year: 2026, month: 12, day: 11, hour: 21, minute: 0, calendar: calendar)

        let msgYesterdayAfternoon = TurnMessage(
            role: .user, modelID: "omni", modelShortName: "MiniCPM-o", text: "昨天下午",
            createdAt: Self.makeDate(year: 2026, month: 12, day: 10, hour: 15, minute: 10, calendar: calendar)
        )
        let msgMorning1 = TurnMessage(
            role: .user, modelID: "omni", modelShortName: "MiniCPM-o", text: "早安",
            createdAt: Self.makeDate(year: 2026, month: 12, day: 11, hour: 9, minute: 5, calendar: calendar)
        )
        let msgMorning2 = TurnMessage(
            role: .assistant, modelID: "omni", modelShortName: "MiniCPM-o", text: "早安回复",
            createdAt: Self.makeDate(year: 2026, month: 12, day: 11, hour: 9, minute: 30, calendar: calendar)
        )
        let msgNoon = TurnMessage(
            role: .user, modelID: "omni", modelShortName: "MiniCPM-o", text: "中午好",
            createdAt: Self.makeDate(year: 2026, month: 12, day: 11, hour: 12, minute: 15, calendar: calendar)
        )
        let undatedLive = LiveTranscriptEntry(elapsedSeconds: 5, kind: .userSpeech(text: "无日期"), createdAt: nil)
        let msgEvening = TurnMessage(
            role: .user, modelID: "omni", modelShortName: "MiniCPM-o", text: "晚间复盘",
            createdAt: Self.makeDate(year: 2026, month: 12, day: 11, hour: 20, minute: 40, calendar: calendar)
        )

        let timeline: [TimelineEntry] = [
            .turnMessage(msgYesterdayAfternoon),
            .turnMessage(msgMorning1),
            .turnMessage(msgMorning2),
            .turnMessage(msgNoon),
            .liveEntry(undatedLive),
            .turnMessage(msgEvening),
        ]

        let ambientDividers = AmbientRhythmTimelineBuilder.dividers(
            for: timeline,
            isAmbientStream: true,
            now: now,
            calendar: calendar
        )
        #expect(ambientDividers[msgYesterdayAfternoon.id] == AmbientRhythmDividerModel(label: "昨天 · 下午", timeTick: "15:10"))
        #expect(ambientDividers[msgMorning1.id] == AmbientRhythmDividerModel(label: "上午", timeTick: "09:05"))
        #expect(ambientDividers[msgMorning2.id] == nil)
        #expect(ambientDividers[msgNoon.id] == AmbientRhythmDividerModel(label: "中午", timeTick: "12:15"))
        #expect(ambientDividers[undatedLive.id] == nil)
        #expect(ambientDividers[msgEvening.id] == AmbientRhythmDividerModel(label: "晚间", timeTick: "20:40"))

        let topicDividers = AmbientRhythmTimelineBuilder.dividers(
            for: timeline,
            isAmbientStream: false,
            now: now,
            calendar: calendar
        )
        #expect(topicDividers.isEmpty)
    }

    @Test("Inline reminder filter strictly enforces I5 temp chat isolation and urgency ordering")
    func reminderFilteringAndI5Isolation() {
        let ambientID = UUID()
        let topicID = UUID()
        let now = Date(timeIntervalSince1970: 1_765_440_000)

        let pendingAmbient = ReminderItem(
            title: "下午看构建",
            tier: .shortContextual,
            fireAt: now.addingTimeInterval(1800),
            status: .pending,
            conversationID: ambientID,
            conversationIsAmbientStream: true
        )
        let triggeredAmbient = ReminderItem(
            title: "吃药",
            tier: .durableRecurring,
            fireAt: now.addingTimeInterval(-60),
            status: .triggered,
            conversationID: ambientID,
            conversationIsAmbientStream: true
        )
        let topicReminder = ReminderItem(
            title: "回复评审意见",
            tier: .shortContextual,
            fireAt: now.addingTimeInterval(600),
            status: .pending,
            conversationID: topicID,
            conversationIsAmbientStream: false
        )
        let completedAmbient = ReminderItem(
            title: "已完成项",
            tier: .shortContextual,
            fireAt: now.addingTimeInterval(-300),
            status: .completed,
            conversationID: ambientID,
            conversationIsAmbientStream: true
        )

        let all = [pendingAmbient, triggeredAmbient, topicReminder, completedAmbient]

        // I5: temporary chat must NEVER surface reminders.
        let tempFiltered = AmbientReminderFilter.activeLinkedReminders(
            from: all,
            activeConversationID: ambientID,
            ambientStreamID: ambientID,
            isViewingAmbientStream: false,
            isTemporary: true
        )
        #expect(tempFiltered.isEmpty)

        // Ambient stream gets triggered ahead of pending, excluding topic & completed items.
        let ambientFiltered = AmbientReminderFilter.activeLinkedReminders(
            from: all,
            activeConversationID: ambientID,
            ambientStreamID: ambientID,
            isViewingAmbientStream: true,
            isTemporary: false
        )
        #expect(ambientFiltered.map(\.id) == [triggeredAmbient.id, pendingAmbient.id])

        // Topic chat gets only its own active reminder.
        let topicFiltered = AmbientReminderFilter.activeLinkedReminders(
            from: all,
            activeConversationID: topicID,
            ambientStreamID: ambientID,
            isViewingAmbientStream: false,
            isTemporary: false
        )
        #expect(topicFiltered.map(\.id) == [topicReminder.id])
    }

    @Test("ActionTraceGroupView maps TurnActionTrace honestly without fabricating 0 ms")
    @MainActor
    func specialistDispatchRowMapping() {
        let visionStep = SpecialistDispatchStep.forProfile(
            ModelCatalog.vision35B,
            taskDescription: "细看局部画面",
            detail: "检查右侧终端报错细节",
            readiness: .completed,
            durationMs: nil
        )
        let fallbackStep = SpecialistDispatchStep.forProfile(
            ModelCatalog.ocr10,
            taskDescription: "提取表格",
            readiness: .fallback,
            durationMs: nil
        )
        let message = TurnMessage(
            role: .assistant,
            modelID: ModelCatalog.omni45.id,
            modelShortName: ModelCatalog.omni45.shortName,
            text: "已整理完细节。",
            dispatchSteps: [visionStep, fallbackStep]
        )

        let trace = message.effectiveActionTrace
        #expect(trace != nil)
        #expect(trace?.isVisibleByDefault == true)
        #expect(message.visibleDispatchSummary?.contains("MiniCPM-OCR") == true)

        let rows = ActionTraceGroupView.stepRows(from: trace!)
        #expect(rows.count == 2)
        #expect(rows[0].label == "已请 MiniCPM-V 4.7 细看局部画面")
        #expect(rows[0].detail.contains("已完成"))
        #expect(!rows[0].detail.contains("0 ms"))
        #expect(rows[1].readiness == .fallback)
    }

    @Test("CompanionHUDView L1 capture channels track 4 channels and stay empty when not capturing")
    @MainActor
    func hudL1CaptureChannelTruth() throws {
        let runtime = UIStubRuntime()
        let media = UIStubMediaHost()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: media)

        // Standby: zero L1 channels.
        #expect(CompanionHUDView.activeCaptureChannels(for: store).isEmpty)

        // Standby + camera presence sensing -> L1 reports [.camera] honestly.
        try store.setPresenceSensingEnabled(true)
        media.captureTruth.cameraSending = true
        media.onCaptureTruthChanged?(media.captureTruth)
        #expect(CompanionHUDView.activeCaptureChannels(for: store) == [.camera])
        try store.setPresenceSensingEnabled(false)
        media.captureTruth.cameraSending = false
        media.onCaptureTruthChanged?(media.captureTruth)

        // Continuous ambient with active mic + system audio capture -> reports both cleanly.
        store.setPresenceMode(.continuousAmbient)
        media.captureTruth = HardwareCaptureTruth(micCapturing: true, screenSending: false, cameraSending: false, systemAudioCapturing: true)
        media.onCaptureTruthChanged?(media.captureTruth)
        #expect(CompanionHUDView.activeCaptureChannels(for: store) == [.microphone, .systemAudio])

        // Audio contention yield immediately extinguishes L1 capture signal.
        store.handleAudioContentionChanged(active: true, sourceName: "Zoom")
        #expect(CompanionHUDView.activeCaptureChannels(for: store).isEmpty)
    }

    @Test("Key Sidelamp views render cleanly without pinned container errors")
    @MainActor
    func viewRenderSmokeCheck() {
        _ = NSApplication.shared
        let runtime = UIStubRuntime()
        let media = UIStubMediaHost()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: media)

        let trace = TurnActionTrace(specialistDispatches: [
            SpecialistDispatchStep.forProfile(ModelCatalog.vision35B, taskDescription: "细看局部画面", readiness: .completed)
        ])
        let reminder = ReminderItem(
            title: "10 分钟后检查构建结果",
            contextSnippet: "来自今日伴随流",
            tier: .shortContextual,
            fireAt: Date().addingTimeInterval(600),
            status: .pending,
            conversationID: store.ambientStreamID,
            conversationIsAmbientStream: true
        )

        // Pure SwiftUI views render directly via ImageRenderer.
        let pureViews = VStack(alignment: .leading, spacing: 12) {
            AmbientRhythmDividerView(model: AmbientRhythmDividerModel(label: "上午", timeTick: "09:30"))
            ActionTraceGroupView(trace: trace)
        }
        .padding(16)
        .frame(width: 480)
        .minicpmTheme(surfaceID: "plain", accentID: "celadon", appearance: .light)

        let renderer = ImageRenderer(content: pureViews)
        renderer.scale = 2
        let image = renderer.cgImage
        #expect(image != nil)
        #expect((image?.width ?? 0) > 100)
        #expect((image?.height ?? 0) > 40)

        // AppKit-hosted views (NSHostingView intrinsicContentSize, matching MacCompanionPanelController) measure cleanly without pinned container frames.
        let collapsedHUDHost = NSHostingView(
            rootView: CompanionHUDView(store: store, isExpanded: .constant(false), onOpenMainWindow: {})
                .minicpmTheme(surfaceID: "plain", accentID: "celadon", appearance: .light)
        )
        collapsedHUDHost.sizingOptions = [.intrinsicContentSize]
        let collapsedSize = collapsedHUDHost.fittingSize
        #expect(collapsedSize.width > 100 && collapsedSize.width < 600)
        #expect(collapsedSize.height > 24 && collapsedSize.height < 100)

        let hudHost = NSHostingView(
            rootView: CompanionHUDView(store: store, isExpanded: .constant(true), onOpenMainWindow: {})
                .minicpmTheme(surfaceID: "plain", accentID: "celadon", appearance: .dark)
        )
        hudHost.sizingOptions = [.intrinsicContentSize]
        let hudSize = hudHost.fittingSize
        #expect(hudSize.width > 180 && hudSize.width < 640)
        #expect(hudSize.height > 60 && hudSize.height < 420)

        let reminderHost = NSHostingView(
            rootView: InlineReminderCardView(item: reminder, onSnoozeTenMinutes: {}, onComplete: {}, onCancel: {})
                .frame(width: 480)
                .minicpmTheme(surfaceID: "xuan", accentID: "celadon", appearance: .light)
        )
        let reminderSize = reminderHost.fittingSize
        #expect(reminderSize.width > 100)
        #expect(reminderSize.height > 40 && reminderSize.height < 220)

        let sidebarHost = NSHostingView(
            rootView: ConversationSidebarView(store: store, onDeleteConversation: { _ in })
                .frame(width: 240, height: 520)
                .minicpmTheme(surfaceID: "plain", accentID: "celadon", appearance: .light)
        )
        let sidebarSize = sidebarHost.fittingSize
        #expect(sidebarSize.width >= 200)
        #expect(sidebarSize.height >= 200)

        // Overlay strip + failed waiting/dispatch terminal states + retrievable collapsed confirmation strip.
        let now = Date.now
        store.presentOverlay(.attentionNoteProposal(note: "我分心刷手机时，轻声提醒我回到手头的事。"), at: now)
        _ = store.presentOverlay(
            .waitingTask(title: "正在整理要点", nextStepHint: "可以重试，或换用其他模型。"),
            timeoutSeconds: 5,
            at: now.addingTimeInterval(-10)
        )
        _ = store.presentOverlay(
            .reminderProposal(title: "提交周报", fireAt: now.addingTimeInterval(3600), tier: .shortContextual, contextSnippet: nil),
            timeoutSeconds: 5,
            at: now.addingTimeInterval(-10)
        )
        store.expireTimedOutOverlays(at: now)
        let failedTrace = TurnActionTrace(specialistDispatches: [
            SpecialistDispatchStep.forProfile(
                ModelCatalog.ocr10,
                taskDescription: "识别表格",
                detail: "等待超时，已停止等待。可以重试，或换用其他模型。",
                readiness: .failed
            )
        ])
        let overlayHost = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 10) {
                ConversationOverlayStrip(store: store, onFailure: { _ in }, onOpenModelSwitcher: {})
                ActionTraceGroupView(trace: failedTrace, onOpenModelSwitcher: {})
                RetrievableCollapsedOverlaysStrip(store: store)
            }
            .padding(16)
            .frame(width: 520)
            .minicpmTheme(surfaceID: "plain", accentID: "celadon", appearance: .light)
        )
        let overlaySize = overlayHost.fittingSize
        #expect(overlaySize.width > 200)
        #expect(overlaySize.height > 80)
    }

    @Test("MiniCPMDuplexUI bundle localizes strings live in zh-Hans and en")
    func uiBundleLocalizationSwitchesLive() {
        #expect(AmbientTimePeriod.morning.displayTitle == "上午")
        #expect(DownloadText.remaining(30) == "剩余不到 1 分钟")
        #expect(DownloadText.line(.finished) == "下载完成")

        CoreL10n.withLocale(Locale(identifier: "en")) {
            #expect(AmbientTimePeriod.morning.displayTitle == "Morning")
            #expect(AmbientTimePeriod.evening.displayTitle == "Evening")
            #expect(DownloadText.remaining(30) == "less than 1 min left")
            #expect(DownloadText.line(.finished) == "Download complete")
            #expect(DownloadText.line(.failed(.offline, received: 0, total: 100)) == "Offline mode is on, so downloads are disabled.")
            #expect(PermissionPrePromptSheet.PermissionKind.camera.displayTitle == "Camera")
        }

        #expect(AmbientTimePeriod.morning.displayTitle == "上午")
    }
}
