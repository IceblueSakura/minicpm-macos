import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MiniCPMDesign
import SwiftUI
import UniformTypeIdentifiers

/// Local privacy redaction gate ("本地隐私脱敏安检门").
/// Re-hydration mappings stay strictly in memory with zero disk writes, cleared on close/lock/exit (I8/I9/I10).
public struct LocalRedactionView: View {
    public enum Mode: String, CaseIterable, Identifiable {
        case text = "文本 / 日志脱敏"
        case image = "图片 / 截屏遮罩"
        public var id: String { rawValue }
    }

    private struct MappingEntry: Identifiable, Hashable {
        let id = UUID()
        let placeholder: String
        let original: String
        let category: String
    }

    private struct MaskRect: Identifiable {
        let id = UUID()
        var normalizedRect: CGRect
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.displayScale) private var displayScale

    private let onClose: (() -> Void)?
    private let isPinned: Binding<Bool>?

    private static let defaultSampleMasks: [MaskRect] = [
        MaskRect(normalizedRect: CGRect(x: 0.24, y: 0.205, width: 0.34, height: 0.085)),
        MaskRect(normalizedRect: CGRect(x: 0.36, y: 0.315, width: 0.27, height: 0.085))
    ]

    @State private var mode: Mode
    @State private var sourceText: String
    @State private var redactedText = ""
    @State private var mappings: [MappingEntry] = []
    @State private var showMappingTable = false
    @State private var externalReplyToRestore = ""
    @State private var restoredPreview: String?
    @State private var stripEXIF = true
    @State private var selectedImage: NSImage?
    @State private var masks: [MaskRect] = LocalRedactionView.defaultSampleMasks
    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?
    @State private var showsImagePicker = false
    @State private var statusBanner: String?

    public init(
        initialMode: Mode = .text,
        initialText: String = "",
        initialImage: NSImage? = nil,
        isPinned: Binding<Bool>? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self._mode = State(initialValue: initialMode)
        self._sourceText = State(initialValue: initialText)
        self._selectedImage = State(initialValue: initialImage)
        self.isPinned = isPinned
        self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar
            cautionBanner
            Picker("脱敏类型", selection: $mode) {
                ForEach(Mode.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch mode {
                case .text:
                    textRedactionBody
                case .image:
                    imageRedactionBody
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(theme.jade)
            }

            footerActions
        }
        .padding(18)
        .frame(minWidth: 660, minHeight: 540)
        .background(theme.surface)
        .foregroundStyle(theme.ink)
        .onChange(of: mode) { _, _ in
            statusBanner = nil
        }
        .onAppear {
            if !sourceText.isEmpty && redactedText.isEmpty {
                applyLocalTextRedaction()
            }
        }
        .onDisappear {
            clearEphemeralMappings()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            clearEphemeralMappings()
        }
        .fileImporter(isPresented: $showsImagePicker, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let img = NSImage(contentsOf: url) {
                    selectedImage = img
                    masks = []
                    statusBanner = "已载入图片，导出前不会改动原图。"
                }
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.shield")
                .font(.title3)
                .foregroundStyle(theme.jade)
            VStack(alignment: .leading, spacing: 2) {
                Text("隐私脱敏")
                    .font(.headline)
                Text("一次性独立浮动工具，始终纯内存工作（关闭或锁屏即清），不覆盖原文件")
                    .font(.caption)
                    .foregroundStyle(theme.ink2)
            }
            Spacer()
            if let isPinned {
                Button {
                    isPinned.wrappedValue.toggle()
                } label: {
                    Label(isPinned.wrappedValue ? "已置顶" : "置顶",
                          systemImage: isPinned.wrappedValue ? "pin.fill" : "pin")
                }
                .minicpmSecondaryPill(highlighted: isPinned.wrappedValue)
                .controlSize(.small)
                .help("始终置顶以提醒当前处于纯内存脱敏工作态，关闭或锁屏即清空")
            }
        }
    }

    private var cautionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.amber)
            Text("自动识别可能有遗漏，分享前请核对。这里只生成脱敏副本，不会代发外部请求。")
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.ink)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .sidebandCard(cornerRadius: 8, fill: theme.amberSoft, borderColor: theme.amber.opacity(0.4))
    }

    private var textRedactionBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("自动识别手机号、邮箱、证件号、IP、路径用户名和密钥")
                    .font(.caption)
                    .foregroundStyle(theme.ink2)
                Spacer()
                Button("填入示例") {
                    sourceText = "联系人：张某 13812345678，邮箱 zhang@example.com，证件 110101199001011234，主机 192.168.10.24，路径 /Users/sakura/Documents/合同.pdf，密钥 sk-demo1234567890abcdef。"
                    applyLocalTextRedaction()
                }
                .minicpmSecondaryPill()
                Button("执行脱敏") {
                    applyLocalTextRedaction()
                }
                .minicpmProminentPill()
                .disabled(sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .controlSize(.small)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("原始文本")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.ink2)
                    TextEditor(text: $sourceText)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .sidebandCard(cornerRadius: 8)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("脱敏结果")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.ink2)
                        Spacer()
                        if !mappings.isEmpty {
                            Text("已识别 \(mappings.count) 处")
                                .font(.caption2)
                                .foregroundStyle(theme.jade)
                        }
                    }
                    TextEditor(text: .constant(redactedText))
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .sidebandCard(cornerRadius: 8, fill: theme.sunken)
                }
            }

            DisclosureGroup("对照表与还原（关闭窗口即清空，不保存到硬盘）", isExpanded: $showMappingTable) {
                VStack(alignment: .leading, spacing: 8) {
                    if mappings.isEmpty {
                        Text("脱敏后会在这里生成临时对照表，关闭窗口自动清空。")
                            .font(.caption)
                            .foregroundStyle(theme.ink3)
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                            alignment: .leading,
                            spacing: 6
                        ) {
                            ForEach(mappings) { entry in
                                HStack(spacing: 4) {
                                    Text(entry.placeholder).fontWeight(.medium).foregroundStyle(theme.jade)
                                    Text("↔").foregroundStyle(theme.ink3)
                                    Text(entry.original).foregroundStyle(theme.ink).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }
                                .font(.caption.monospaced())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(theme.raised, in: .rect(cornerRadius: 6, style: .continuous))
                            }
                        }

                        HStack(spacing: 8) {
                            TextField("粘贴含 [手机号1] 等脱敏标签的外部回复…", text: $externalReplyToRestore)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                            Button("粘贴并还原") {
                                if externalReplyToRestore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                   let clip = NSPasteboard.general.string(forType: .string), !clip.isEmpty {
                                    externalReplyToRestore = clip
                                }
                                let target = externalReplyToRestore.isEmpty ? redactedText : externalReplyToRestore
                                restoredPreview = restoreText(target)
                            }
                            .minicpmProminentPill()
                            Button("清空对照") {
                                mappings.removeAll()
                                externalReplyToRestore = ""
                                restoredPreview = nil
                                statusBanner = "已清空还原对照表。"
                            }
                            .minicpmSecondaryPill()
                        }
                        .controlSize(.small)

                        if let restoredPreview {
                            Text("还原结果：\(restoredPreview)")
                                .font(.caption)
                                .foregroundStyle(theme.ink)
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .sidebandCard(cornerRadius: 7, fill: theme.jadeSoft.opacity(0.65), borderColor: theme.jade.opacity(0.35))
                        }
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)
            .foregroundStyle(theme.ink2)
        }
    }

    private var imageRedactionBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button("选取图片") { showsImagePicker = true }
                    .buttonStyle(.bordered)
                Button("模拟 Vision 识别遮罩") {
                    masks = Self.defaultSampleMasks
                    statusBanner = "已按 Apple Vision 文字框/人脸快路径生成 \(masks.count) 处实心遮罩（模拟）。"
                }
                .buttonStyle(.bordered)
                Button("撤销") {
                    if !masks.isEmpty { masks.removeLast() }
                }
                .buttonStyle(.bordered)
                .disabled(masks.isEmpty)
                Spacer()
                Toggle("导出时剥离 EXIF / GPS", isOn: $stripEXIF)
                    .font(.caption)
            }
            .controlSize(.small)

            GeometryReader { proxy in
                ZStack {
                    if let selectedImage {
                        Image(nsImage: selectedImage)
                            .resizable()
                            .scaledToFit()
                    } else {
                        sampleImageCanvas
                    }

                    ForEach(masks) { item in
                        let rect = denormalize(item.normalizedRect, in: proxy.size)
                        Rectangle()
                            .fill(Color.black)
                            .frame(width: rect.width, height: rect.height)
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    masks.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.white, Color.black.opacity(0.75))
                                }
                                .buttonStyle(.plain)
                                .padding(3)
                            }
                            .position(x: rect.midX, y: rect.midY)
                    }

                    if let start = dragStart, let current = dragCurrent {
                        let rect = CGRect(x: min(start.x, current.x),
                                          y: min(start.y, current.y),
                                          width: abs(current.x - start.x),
                                          height: abs(current.y - start.y))
                        Rectangle()
                            .fill(Color.black.opacity(0.6))
                            .overlay {
                                Rectangle().strokeBorder(theme.cinnabar, lineWidth: max(1, 1 / max(displayScale, 1)))
                            }
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .sidebandCard(cornerRadius: 10)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            if dragStart == nil { dragStart = value.startLocation }
                            dragCurrent = value.location
                        }
                        .onEnded { value in
                            let rect = CGRect(
                                x: min(value.startLocation.x, value.location.x),
                                y: min(value.startLocation.y, value.location.y),
                                width: abs(value.location.x - value.startLocation.x),
                                height: abs(value.location.y - value.startLocation.y)
                            )
                            dragStart = nil
                            dragCurrent = nil
                            guard rect.width >= 10, rect.height >= 10, proxy.size.width > 0, proxy.size.height > 0 else { return }
                            let normalized = CGRect(
                                x: max(0, rect.minX / proxy.size.width),
                                y: max(0, rect.minY / proxy.size.height),
                                width: min(1, rect.width / proxy.size.width),
                                height: min(1, rect.height / proxy.size.height)
                            )
                            masks.append(MaskRect(normalizedRect: normalized))
                        }
                )
            }

            Text("拖拽矩形可手动增删实心遮罩；导出时自动合成遮罩并剥离 EXIF / GPS 元数据。")
                .font(.caption2)
                .foregroundStyle(theme.ink3)
        }
    }

    private var sampleImageCanvas: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("报销票据示例图（可在上方拖拽新增实心遮罩）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.ink2)
                Spacer()
                Text("EXIF: 待剥离")
                    .font(.caption2.monospaced())
                    .foregroundStyle(theme.ink3)
            }
            SidebandHairline()
            Text("收款人：李某   账号：6222 **** **** 8842")
                .font(.callout.monospaced())
            Text("开票单位：示例科技有限公司   税号：91110108MA00XXXX12")
                .font(.callout.monospaced())
            Text("金额合计：¥ 1,280.00   日期：2026-12-08")
                .font(.callout.monospaced())
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footerActions: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("关闭") { closeWindow() }
                .minicpmSecondaryPill()
                .keyboardShortcut(.cancelAction)

            Button(mode == .text ? "复制脱敏内容" : "复制脱敏图片") { copyRedacted() }
                .minicpmSecondaryPill()
                .disabled(mode == .text && redactedText.isEmpty)

            Button("另存脱敏副本") { saveRedactedCopy() }
                .minicpmProminentPill()
                .disabled(mode == .text && redactedText.isEmpty)
        }
        .controlSize(.regular)
    }

    private func clearEphemeralMappings() {
        mappings.removeAll()
        externalReplyToRestore = ""
        restoredPreview = nil
    }

    private func closeWindow() {
        clearEphemeralMappings()
        if let onClose { onClose() }
        else { dismiss() }
    }

    private func applyLocalTextRedaction() {
        let patterns: [(regex: String, category: String, label: String)] = [
            (#"(?<!\d)1[3-9]\d{9}(?!\d)"#, "手机号", "手机号"),
            (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "邮箱", "邮箱"),
            (#"(?<!\d)\d{17}[\dXx](?!\d)"#, "证件号", "证件号"),
            (#"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, "IP", "IP"),
            (#"(?<=/Users/)[A-Za-z0-9._-]+"#, "路径用户", "路径用户"),
            (#"\b(?:sk-[A-Za-z0-9]{8,}|ghp_[A-Za-z0-9]{12,}|AKIA[0-9A-Z]{16})\b"#, "密钥", "密钥")
        ]

        var working = sourceText
        var generated: [MappingEntry] = []
        var byValue: [String: String] = [:]
        var categoryCounts: [String: Int] = [:]

        for spec in patterns {
            guard let regex = try? NSRegularExpression(pattern: spec.regex) else { continue }
            let ns = working as NSString
            let matches = regex.matches(in: working, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let raw = ns.substring(with: match.range)
                let placeholder: String
                if let existing = byValue[raw] {
                    placeholder = existing
                } else {
                    let next = (categoryCounts[spec.label] ?? 0) + 1
                    categoryCounts[spec.label] = next
                    placeholder = "[\(spec.label)\(next)]"
                    byValue[raw] = placeholder
                    generated.insert(MappingEntry(placeholder: placeholder, original: raw, category: spec.category), at: 0)
                }
                working = (working as NSString).replacingCharacters(in: match.range, with: placeholder)
            }
        }

        mappings = generated
        redactedText = working
        restoredPreview = nil
        statusBanner = generated.isEmpty ? "未识别到敏感项，请继续人工核对。" : "已替换 \(generated.count) 处敏感信息，对照表关闭即清。"
    }

    private func restoreText(_ text: String) -> String {
        var result = text
        for entry in mappings {
            result = result.replacingOccurrences(of: entry.placeholder, with: entry.original)
        }
        return result
    }

    private func renderRedactedPNGData() -> Data? {
        let size = selectedImage?.size ?? NSSize(width: 960, height: 540)
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        if let selectedImage, let cg = selectedImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        } else {
            ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }

        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        for mask in masks {
            let r = mask.normalizedRect
            let rect = CGRect(
                x: r.minX * CGFloat(width),
                y: (1 - r.maxY) * CGFloat(height),
                width: r.width * CGFloat(width),
                height: r.height * CGFloat(height)
            )
            ctx.fill(rect)
        }

        guard let outputImage = ctx.makeImage() else { return nil }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        // Omitting source EXIF/GPS dictionaries produces a clean metadata-stripped PNG copy.
        CGImageDestinationAddImage(dest, outputImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    private func copyRedacted() {
        NSPasteboard.general.clearContents()
        if mode == .text {
            NSPasteboard.general.setString(redactedText, forType: .string)
            statusBanner = "已复制脱敏文本到剪贴板。"
        } else if let png = renderRedactedPNGData() {
            NSPasteboard.general.setData(png, forType: .png)
            statusBanner = "已复制实心遮罩 PNG 到剪贴板（已剥离 EXIF / GPS）。"
        }
    }

    private func saveRedactedCopy() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = mode == .text ? "redacted-copy.txt" : "redacted-copy.png"
        panel.title = "另存已脱敏副本（不记录路径历史）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if mode == .text {
                try redactedText.write(to: url, atomically: true, encoding: .utf8)
            } else if let png = renderRedactedPNGData() {
                try png.write(to: url, options: .atomic)
            }
            statusBanner = "已按用户显式选择保存脱敏副本（应用未记录导出路径）。"
        } catch {
            statusBanner = "保存失败：\(error.localizedDescription)"
        }
    }

    private func denormalize(_ normalized: CGRect, in size: CGSize) -> CGRect {
        CGRect(
            x: normalized.minX * size.width,
            y: normalized.minY * size.height,
            width: normalized.width * size.width,
            height: normalized.height * size.height
        )
    }
}
