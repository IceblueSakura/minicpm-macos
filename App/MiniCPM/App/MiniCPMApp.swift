import AppKit
import CoreGraphics
import ImageIO
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppPreferences {
    var themeID: String = ThemeCatalog.defaultID
    var appearance: AppAppearance = .system
    var accentPreference: AccentPreference = .system
    var keepInMenuBar: Bool = true
    var replyFont: ReplyFont = .system

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        func arg(_ flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), arguments.indices.contains(i + 1) else { return nil }
            return arguments[i + 1]
        }
        if let t = arg("-theme") { themeID = ThemeCatalog.resolve(t).id }
        if let a = arg("-appearance").flatMap(AppAppearance.init(rawValue:)) { appearance = a }
        if let acc = arg("-accent").flatMap(AccentPreference.init(rawValue:)) { accentPreference = acc }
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
    @State private var prefs = AppPreferences()
    @State private var store: DuplexSessionStore
    @State private var companion = MacCompanionPanelController()
    @State private var showsMenuBarItem = true

    init() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-sim") || args.contains("-fake") {
            let sim = SimulationRuntime()
            if let index = args.firstIndex(of: "-model"), args.indices.contains(index + 1) {
                let name = args[index + 1]
                sim.selectedModel = ModelCatalog.all.first { $0.id == name } ?? Self.simulationModelAlias(name)
            }
            let createdStore = DuplexSessionStore(
                runtime: sim,
                mediaHost: FakeMediaHost(),
                simulatedMemoryCapGiB: args.contains("-cap16") ? 16 : nil
            )
            sim.seedShowcaseHistory(into: createdStore)
            _store = State(initialValue: createdStore)
            return
        }

        let adapter = OmniDuplexAdapter()
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let recordingsDir = appSupport.appendingPathComponent("MiniCPM/Recordings", isDirectory: true)
        let mediaHost = MacAudioHost(recordingsDirectory: recordingsDir)
        let createdStore = DuplexSessionStore(
            runtime: adapter,
            mediaHost: mediaHost,
            platformVerified: [.liveVoice, .visionStillFrame, .screenSharing, .duplexTextInject, .voiceCloning, .localDirectoryImport]
        )
        adapter.onSystemPressureChanged = { [weak createdStore] level in
            Task { await createdStore?.applySystemPressure(level) }
        }
        _store = State(initialValue: createdStore)
    }

    private static func simulationModelAlias(_ name: String) -> ModelProfile {
        switch name.lowercased() {
        case "omni": ModelCatalog.omni45
        case "text", "15b": ModelCatalog.text15B
        case "vision1b", "1b": ModelCatalog.vision1B
        case "vision35b", "35b": ModelCatalog.vision35B
        default: ModelCatalog.omni45
        }
    }

    var body: some Scene {
        Window("MiniCPM", id: "main") {
            MacMainWindowView(prefs: prefs, store: store, companion: companion)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
                .onChange(of: prefs.keepInMenuBar, initial: true) { _, keeps in
                    showsMenuBarItem = keeps
                    MiniCPMAppDelegate.keepsRunningInMenuBar = keeps
                }
                .onChange(of: prefs.themeID, initial: true) { _, _ in syncCompanionTheme() }
                .onChange(of: prefs.appearance, initial: true) { _, _ in syncCompanionTheme() }
                .onChange(of: prefs.accentPreference, initial: true) { _, _ in syncCompanionTheme() }
        }
        .defaultSize(width: 1200, height: 780)
        .defaultLaunchBehavior(.presented)
        .commands { MiniCPMCommands(companion: companion, store: store, prefs: prefs) }

        Window("性能监测", id: "performance-monitor") {
            PerformanceMonitorView(store: store)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
        }
        .defaultSize(width: 780, height: 760)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            MacSettingsView(prefs: prefs, store: store)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
        }

        MenuBarExtra("MiniCPM", systemImage: "waveform", isInserted: $showsMenuBarItem) {
            MacMenuBarView(store: store, companion: companion)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
        }
        .menuBarExtraStyle(.window)
    }

    private func syncCompanionTheme() {
        companion.updateTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
    }
}

private struct MiniCPMCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let companion: MacCompanionPanelController
    let store: DuplexSessionStore
    let prefs: AppPreferences

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button(companion.isVisible ? "隐藏桌面伴侣" : "显示桌面伴侣") {
                companion.configure(
                    store: store,
                    themeID: prefs.themeID,
                    appearance: prefs.appearance,
                    accentPreference: prefs.accentPreference
                ) {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                companion.toggle()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])

            Button("性能监测") {
                openWindow(id: "performance-monitor")
                NSApp.activate()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
        }
    }
}

private struct MacMainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @SceneStorage("mac.showsInspector") private var showsInspector = false
    @State private var actionErrorMessage: String?
    @State private var isPerformingVoiceAction = false
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore
    let companion: MacCompanionPanelController

    var body: some View {
        LiveWorkspaceView(
            store: store,
            onChooseModelDirectory: { Task { await pickModelDirectory() } },
            onToggleCompanionHUD: toggleCompanion,
            onOpenPerformanceMonitor: openPerformanceMonitor,
            onCaptureHDScreenFrame: captureHDScreenFrame,
            onChooseHDImageFrame: chooseHDImageFrame
        )
        .frame(minWidth: 680, minHeight: 520)
        .inspector(isPresented: $showsInspector) {
            DuplexInspectorView(
                store: store,
                onOpenPerformanceMonitor: openPerformanceMonitor,
                onChooseVoiceFile: { Task { await pickVoiceFile() } },
                onResetDefaultVoice: { Task { await resetDefaultVoice() } }
            )
            .inspectorColumnWidth(min: 260, ideal: 296, max: 360)
        }
        .toolbar {
            ToolbarItemGroup {
                Button("临时对话", systemImage: "eye.slash") {
                    if !store.isLiveNonEnded { store.isTemporary.toggle() }
                }
                .symbolVariant(store.isTemporary ? .fill : .none)
                .disabled(store.isLiveNonEnded)

                Button(companion.isVisible ? "隐藏伴侣" : "桌面伴侣", systemImage: "macwindow.on.rectangle", action: toggleCompanion)
                    .help("显示或隐藏非抢焦桌面伴侣浮条 (⇧⌘L)")

                Button("运行详情", systemImage: "sidebar.right") { showsInspector.toggle() }
                    .keyboardShortcut("i")
            }
        }
        .alert("操作未完成", isPresented: Binding(
            get: { actionErrorMessage != nil },
            set: { if !$0 { actionErrorMessage = nil } }
        ), presenting: actionErrorMessage) { _ in
            Button("好", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .task {
            companion.configure(
                store: store,
                themeID: prefs.themeID,
                appearance: prefs.appearance,
                accentPreference: prefs.accentPreference
            ) {
                openWindow(id: "main")
                NSApp.activate()
            }
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-inspector") { showsInspector = true }
            if args.contains("-perf") { openPerformanceMonitor() }
            if let idx = args.firstIndex(of: "-companion"), args.indices.contains(idx + 1) {
                if args[idx + 1] == "collapsed" { companion.show(expanded: false, summonedByUser: true) }
                if args[idx + 1] == "expanded" { companion.show(expanded: true, summonedByUser: true) }
            }
            if store.runtime is SimulationRuntime, store.bundleState == .unloaded {
                try? await store.loadModel(simulationLoadRequest(directory: URL(fileURLWithPath: "/tmp/minicpm-sim")))
            }
        }
    }

    private func openPerformanceMonitor() {
        openWindow(id: "performance-monitor")
        NSApp.activate()
    }

    private func toggleCompanion() {
        companion.configure(
            store: store,
            themeID: prefs.themeID,
            appearance: prefs.appearance,
            accentPreference: prefs.accentPreference
        ) {
            openWindow(id: "main")
            NSApp.activate()
        }
        companion.toggle()
    }

    private func captureHDScreenFrame() async throws -> Data {
        guard store.runtime is SimulationRuntime else {
            return try await ScreenFrameCapture.captureDisplayJPEG()
        }
        guard let context = CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ScreenFrameCapture.CaptureError.encodingFailed
        }
        context.setFillColor(red: 0.15, green: 0.19, blue: 0.20, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        context.setFillColor(red: 0.81, green: 0.77, blue: 0.65, alpha: 1)
        for (row, width) in [240, 180, 210].enumerated() {
            context.fill(CGRect(x: 32, y: 122 - row * 32, width: width, height: 12))
        }
        guard let image = context.makeImage() else { throw ScreenFrameCapture.CaptureError.encodingFailed }
        return try ScreenFrameCapture.encodeBoundedJPEG(image)
    }

    private func chooseHDImageFrame() async throws -> Data {
        let url = try await chooseFile(title: "选取高清图片", allowedContentTypes: [.png, .jpeg])
        defer { url.stopAccessingSecurityScopedResource() }
        try Task.checkCancellation()
        return try await Self.loadHDImage(url)
    }

    @concurrent
    private nonisolated static func loadHDImage(_ url: URL) async throws -> Data {
        let data = try Data(contentsOf: url)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), CGImageSourceGetCount(source) > 0,
              type == UTType.jpeg.identifier as CFString || type == UTType.png.identifier as CFString else {
            throw WindowActionError.invalidImage
        }
        let ext = url.pathExtension.lowercased()
        if (ext == "jpg" || ext == "jpeg"), type == UTType.jpeg.identifier as CFString, data.count <= 4 * 1024 * 1024 {
            return data
        }
        // Match the capture encoder's long edge without decoding an oversized image at full resolution.
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            throw WindowActionError.invalidImage
        }
        return try ScreenFrameCapture.encodeBoundedJPEG(image)
    }

    private func chooseFile(title: String, allowedContentTypes: [UTType]) async throws -> URL {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowedContentTypes = allowedContentTypes
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { throw CancellationError() }
        return url
    }

    private func pickVoiceFile() async {
        await runVoiceAction {
            let isSimulation = store.runtime is SimulationRuntime
            guard isSimulation || !store.isTemporary else { throw WindowActionError.temporaryVoiceCache }
            let url = try await chooseFile(title: "选择参考音色 WAV", allowedContentTypes: [.wav])
            defer { url.stopAccessingSecurityScopedResource() }
            try requireVoiceSwitchAvailable()
            let displayName = url.deletingPathExtension().lastPathComponent
            let referenceURL: URL
            if isSimulation {
                referenceURL = url
            } else {
                // The toolbar can change temporary mode while the open panel is awaiting a selection.
                guard !store.isTemporary else { throw WindowActionError.temporaryVoiceCache }
                referenceURL = try Self.cacheVoiceFile(url, named: displayName)
            }
            try await store.setVoiceProfile(VoiceProfileRequest(displayName: displayName, referenceAudioURL: referenceURL))
        }
    }

    private func resetDefaultVoice() async {
        await runVoiceAction {
            let url: URL
            if store.runtime is SimulationRuntime {
                url = URL(fileURLWithPath: "/tmp/minicpm-sim/default_ref_audio.wav")
            } else {
                guard let bundled = Bundle.main.url(forResource: "default_ref_audio", withExtension: "wav") else {
                    throw OmniDuplexAdapter.AdapterError.missingReferenceAudio
                }
                url = bundled
            }
            try await store.setVoiceProfile(VoiceProfileRequest(displayName: "默认参考音色", referenceAudioURL: url))
        }
    }

    private func runVoiceAction(_ action: () async throws -> Void) async {
        guard !isPerformingVoiceAction else { return }
        isPerformingVoiceAction = true
        defer { isPerformingVoiceAction = false }
        do {
            try requireVoiceSwitchAvailable()
            try await action()
        } catch is CancellationError {
            // Dismissing the file picker is not a failure.
        } catch let rejection as StoreActionRejection {
            actionErrorMessage = Self.actionMessage(rejection)
        } catch {
            actionErrorMessage = error.localizedDescription
        }
    }

    private func requireVoiceSwitchAvailable() throws {
        guard !store.isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard case .loaded = store.bundleState, !store.isGeneratingTurn, store.canReloadOrStartModel else {
            throw StoreActionRejection.invalidState
        }
        guard store.capabilities.allows(.voiceCloning) else { throw StoreActionRejection.capabilityUnavailable(.voiceCloning) }
    }

    private static func cacheVoiceFile(_ url: URL, named displayName: String) throws -> URL {
        let source = url.resolvingSymlinksInPath()
        guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw WindowActionError.invalidVoiceFile
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let sanitized = displayName.components(separatedBy: allowed.inverted).joined(separator: "_")
        let name = String(sanitized.unicodeScalars.prefix(60)).trimmingCharacters(in: .whitespaces)
        let manager = FileManager.default
        let directory = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                        appropriateFor: nil, create: true)
            .appendingPathComponent("MiniCPM/Voices", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let filename = "\(name.isEmpty ? "voice" : name).wav"
        let destination = directory.appendingPathComponent(filename)
        // Stage the copy on the same volume before making it visible to the inherited sandbox helper.
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: directory, create: true)
        defer { try? manager.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(filename)
        try manager.copyItem(at: source, to: staged)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staged, backupItemName: nil, options: .usingNewMetadataOnly)
        } else {
            try manager.moveItem(at: staged, to: destination)
        }
        return destination
    }

    private enum WindowActionError: LocalizedError {
        case invalidImage, invalidVoiceFile, temporaryVoiceCache

        var errorDescription: String? {
            switch self {
            case .invalidImage: "无法读取图片，请选择有效的 PNG 或 JPEG 文件。"
            case .invalidVoiceFile: "无法读取参考音色，请选择可读取的 WAV 文件。"
            case .temporaryVoiceCache: "临时对话禁止写入本地音色缓存，请先关闭临时对话模式。"
            }
        }
    }

    private func pickModelDirectory() async {
        let panel = NSOpenPanel()
        panel.title = "选择本地模型目录"
        panel.prompt = "导入"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let directory = panel.url else { return }
        if store.runtime is OmniDuplexAdapter {
            let validation: OmniModelDirectoryValidation
            do {
                validation = try OmniDuplexAdapter.validateOmniDirectory(directory)
            } catch {
                directory.stopAccessingSecurityScopedResource()
                actionErrorMessage = error.localizedDescription
                return
            }
            do {
                try await store.loadModel(BundleLoadRequest(
                    directoryURL: directory,
                    modelFilename: validation.modelFilename,
                    params: store.params,
                    enableVision: false
                ))
            } catch let rejection as StoreActionRejection {
                // The store rejected before calling the adapter, so it did not consume the grant.
                directory.stopAccessingSecurityScopedResource()
                actionErrorMessage = Self.actionMessage(rejection)
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        } else if store.runtime is SimulationRuntime {
            defer { directory.stopAccessingSecurityScopedResource() }
            do {
                try await store.loadModel(simulationLoadRequest(directory: directory))
            } catch let rejection as StoreActionRejection {
                actionErrorMessage = Self.actionMessage(rejection)
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        } else {
            directory.stopAccessingSecurityScopedResource()
            actionErrorMessage = "当前推理引擎不支持导入本地模型。"
        }
    }

    private func simulationLoadRequest(directory: URL) -> BundleLoadRequest {
        BundleLoadRequest(
            directoryURL: directory,
            modelFilename: store.selectedModel.id,
            params: store.params,
            enableVision: store.selectedModel.capabilities.contains(.visionStillFrame)
        )
    }

    private static func actionMessage(_ rejection: StoreActionRejection) -> String {
        switch rejection {
        case .liveSessionBlocksGlobalSwitch: "请先结束实时会话。"
        case .waitingForHelperReap: "本机推理进程正在回收，请稍后重试。"
        case .manualResumeRequired: "请先手动恢复会话。"
        case .capabilityUnavailable: "当前模型、推理引擎或设备不支持此操作。"
        case .insufficientMemory(.contextTooLong): "请缩短上下文长度以满足模型限制与内存预算。"
        case .insufficientMemory: "当前模型超出安全内存预算。"
        case .invalidState: "当前运行状态不允许此操作，请等待正在进行的操作结束后重试。"
        }
    }
}

private struct MacMenuBarView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController

    private var canUnload: Bool {
        guard case .loaded = store.bundleState else { return false }
        return store.canReloadOrStartModel && !store.isGeneratingTurn
    }

    private var modelStatus: String {
        if store.isActivelyCapturing { return "采集中" }
        if case .loaded = store.bundleState { return "已驻留" }
        return "未加载"
    }

    private func memorySize(_ bytes: UInt64) -> String {
        let mib = Double(bytes) / (1024 * 1024)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        return mib >= 1024 ? "\((mib / 1024).formatted(format)) GiB" : "\(mib.formatted(format)) MiB"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                BrandMark().frame(width: 20, height: 20)
                Text(store.selectedModel.displayName).font(.headline)
                Spacer(minLength: 4)
                Text(modelStatus).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)

            let footprint = store.footprint
            if footprint.appBytes != nil || footprint.helperBytes != nil {
                HStack(spacing: 8) {
                    if let bytes = footprint.appBytes { Text("App \(memorySize(bytes))") }
                    if let bytes = footprint.helperBytes {
                        let label = store.runtime is SimulationRuntime ? "模拟 Helper" : "Helper"
                        Text("\(label) \(memorySize(bytes))")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
            }

            Divider()

            Button(companion.isVisible ? "隐藏桌面伴侣" : "显示桌面伴侣") { companion.toggle() }
                .padding(.horizontal, 12)
            Button("打开主对话窗") { openWindow(id: "main"); NSApp.activate() }
                .padding(.horizontal, 12)
            Button("性能监测器 (⌥⌘P)") { openWindow(id: "performance-monitor"); NSApp.activate() }
                .padding(.horizontal, 12)
            Button("释放模型内存") { Task { try? await store.unloadModel() } }
                .disabled(!canUnload)
                .padding(.horizontal, 12)

            Divider()

            Button("设置…") { openSettings(); NSApp.activate() }
                .padding(.horizontal, 12)
            Button("退出 MiniCPM") { NSApp.terminate(nil) }
                .padding(.horizontal, 12)
        }
        .padding(.vertical, 10)
        .frame(width: 260)
    }
}

private struct MacSettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case appearance = "外观与主题"
        case general = "通用"
        var id: String { rawValue }
    }

    @State private var page: Page = .appearance
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $page) { item in
                Text(item.rawValue).tag(item)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            Form {
                switch page {
                case .appearance:
                    Section("外观") {
                        Picker("外观", selection: $prefs.appearance) {
                            ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Picker("界面强调色", selection: $prefs.accentPreference) {
                            Text("跟随系统").tag(AccentPreference.system)
                            Text("跟随主题").tag(AccentPreference.theme)
                        }
                    }
                    Section("主题（纸与器）") {
                        ThemeSwatchGrid(selection: $prefs.themeID)
                    }
                case .general:
                    Section("桌面常驻与信息披露") {
                        Toggle("在菜单栏保留图标", isOn: $prefs.keepInMenuBar)
                        Toggle("显示技术信息", isOn: $store.showsTechInfo)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 680, height: 460)
    }
}
