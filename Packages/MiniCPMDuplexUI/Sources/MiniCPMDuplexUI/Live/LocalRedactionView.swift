import AppKit
import Foundation
import MiniCPMDesign
import SwiftUI
import UniformTypeIdentifiers

/// Local privacy redaction gate ("本地隐私脱敏安检门").
/// Re-hydration mappings stay strictly in memory with zero disk writes.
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

    private let isStandaloneWindow: Bool
    private let isTemporaryContext: Bool
    private let onClose: (() -> Void)?

    @State private var mode: Mode
    @State private var sourceText: String
    @State private var redactedText = ""
    @State private var mappings: [MappingEntry] = []
    @State private var showMappingTable = false
    @State private var restoredPreview: String?
    @State private var stripEXIF = true
    @State private var selectedImage: NSImage?
    @State private var masks: [MaskRect] = [
        MaskRect(normalizedRect: CGRect(x: 0.14, y: 0.24, width: 0.34, height: 0.08)),
        MaskRect(normalizedRect: CGRect(x: 0.56, y: 0.44, width: 0.28, height: 0.07))
    ]
    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?
    @State private var showsImagePicker = false
    @State private var statusBanner: String?

    public init(
        initialMode: Mode = .text,
        initialText: String = "",
        initialImage: NSImage? = nil,
        isStandaloneWindow: Bool = false,
        isTemporaryContext: Bool = false,
        onClose: (() -> Void)? = nil
    ) {
        self._mode = State(initialValue: initialMode)
        self._sourceText = State(initialValue: initialText)
        self._selectedImage = State(initialValue: initialImage)
        self.isStandaloneWindow = isStandaloneWindow
        self.isTemporaryContext = isTemporaryContext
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
        .frame(minWidth: 640, minHeight: 500)
        .background(theme.surface)
        .foregroundStyle(theme.ink)
        .onAppear {
            if !sourceText.isEmpty && redactedText.isEmpty {
                applyLocalTextRedaction()
            }
        }
        .onDisappear {
            // Invariant I8 / I9: clear ephemeral re-hydration map when leaving.
            mappings.removeAll()
            restoredPreview = nil
        }
        .fileImporter(isPresented: $showsImagePicker, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let img = NSImage(contentsOf: url) {
                    selectedImage = img
                    masks = []
                    statusBanner = "已载入本地图片（当前仅驻留内存预览）。"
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
                Text("本地隐私脱敏安检门")
                    .font(.headline)
                Text(isStandaloneWindow
                     ? "独立轻浮窗 · 复制或另存脱敏副本后即可关闭，不拉起主对话"
                     : "纯本机处理 · 仅在当前对话内原位核对，不自动覆盖原件")
                    .font(.caption)
                    .foregroundStyle(theme.ink2)
            }
            Spacer()
            if isTemporaryContext {
                Text("临时对话模式 · 仅允许导出已脱敏副本")
                    .font(.caption2)
                    .foregroundStyle(theme.amber)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(theme.amberSoft, in: .capsule)
            }
        }
    }

    private var cautionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.amber)
            Text("自动识别可能有遗漏，请核对后再分享。Sideband 绝不代发外部请求。")
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.ink)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.amberSoft, in: .rect(cornerRadius: 8))
    }

    private var textRedactionBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("规则引擎（手机号 / 邮箱 / 证件号 / IP / 路径用户名 / 密钥）+ 本地语义占位（待接入）")
                    .font(.caption)
                    .foregroundStyle(theme.ink2)
                Spacer()
                Button("填入示例文本") {
                    sourceText = "联系人：张某 13812345678，邮箱 zhang@example.com，证件 110101199001011234，主机 192.168.10.24，路径 /Users/sakura/Documents/合同.pdf，密钥 sk-demo1234567890abcdef。"
                    applyLocalTextRedaction()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("执行本机脱敏") {
                    applyLocalTextRedaction()
                }
                .minicpmProminentPill()
                .disabled(sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("原始文本（绝不出本机）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.ink2)
                    TextEditor(text: $sourceText)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(theme.raised, in: .rect(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(theme.line, lineWidth: 1)
                        }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("脱敏结果（可安心复制/导出）")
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
                        .background(theme.sunken, in: .rect(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(theme.line, lineWidth: 1)
                        }
                }
            }

            DisclosureGroup("内存态还原对照表（仅驻留当前内存 · 绝不落盘，离开或锁屏即清）", isExpanded: $showMappingTable) {
                VStack(alignment: .leading, spacing: 6) {
                    if mappings.isEmpty {
                        Text("暂无已生成的对照条目。")
                            .font(.caption)
                            .foregroundStyle(theme.ink3)
                    } else {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(mappings) { entry in
                                    HStack(spacing: 4) {
                                        Text(entry.placeholder).fontWeight(.medium).foregroundStyle(theme.jade)
                                        Text("↔").foregroundStyle(theme.ink3)
                                        Text(entry.original).foregroundStyle(theme.ink)
                                    }
                                    .font(.caption.monospaced())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(theme.raised, in: .rect(cornerRadius: 6))
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }

                    HStack(spacing: 8) {
                        Button("粘贴并还原（本地内存演示）") {
                            restoredPreview = restoreText(redactedText)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(mappings.isEmpty || redactedText.isEmpty)

                        Button("清空内存对照") {
                            mappings.removeAll()
                            restoredPreview = nil
                            statusBanner = "已从当前内存清除还原对照表。"
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(mappings.isEmpty)
                    }

                    if let restoredPreview {
                        Text("还原结果：\(restoredPreview)")
                            .font(.caption)
                            .foregroundStyle(theme.ink2)
                            .textSelection(.enabled)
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
                Button("选取本地图片…") { showsImagePicker = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("自动生成模拟遮罩") {
                    masks = [
                        MaskRect(normalizedRect: CGRect(x: 0.14, y: 0.24, width: 0.34, height: 0.08)),
                        MaskRect(normalizedRect: CGRect(x: 0.56, y: 0.44, width: 0.28, height: 0.07))
                    ]
                    statusBanner = "已按 Apple Vision 文字框/人脸快路径模拟生成 \(masks.count) 处实心遮罩。"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("撤销最后一处") {
                    if !masks.isEmpty { masks.removeLast() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(masks.isEmpty)
                Spacer()
                Toggle("导出剥离 EXIF / GPS", isOn: $stripEXIF)
                    .font(.caption)
            }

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
                            .overlay { Rectangle().stroke(theme.cinnabar, lineWidth: 1.5) }
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.raised, in: .rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(theme.line, lineWidth: 1)
                }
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

            Text("提示：在画布中直接拖拽矩形即可手动新增不可逆实心遮罩；Apple Vision 自动定位与 ImageIO 元数据剥离待实机原生接入。")
                .font(.caption2)
                .foregroundStyle(theme.ink3)
        }
    }

    private var sampleImageCanvas: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("报销票据示例图（可在上方拖拽新增遮罩）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.ink2)
                Spacer()
                Text("EXIF: 待剥离")
                    .font(.caption2.monospaced())
                    .foregroundStyle(theme.ink3)
            }
            Divider()
            Text("收款人：李某   账号：6222 **** **** 8842")
                .font(.callout.monospaced())
            Text("开票单位：示例科技有限公司   税号：91110108MA00XXXX12")
                .font(.callout.monospaced())
            Text("金额合计：¥ 1,280.00   日期：2026-12-07")
                .font(.callout.monospaced())
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footerActions: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("关闭") { closeWindow() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)

            Button("复制脱敏内容") { copyRedacted() }
                .buttonStyle(.bordered)
                .disabled(mode == .text && redactedText.isEmpty)

            Button("另存脱敏副本…") { saveRedactedCopy() }
                .minicpmProminentPill()
                .disabled(mode == .text && redactedText.isEmpty)
        }
    }

    private func closeWindow() {
        mappings.removeAll()
        restoredPreview = nil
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
        statusBanner = generated.isEmpty ? "未匹配到高风险规则项，请继续人工复核。" : "已在纯内存生成 \(generated.count) 项匿名占位符。"
    }

    private func restoreText(_ text: String) -> String {
        var result = text
        for entry in mappings {
            result = result.replacingOccurrences(of: entry.placeholder, with: entry.original)
        }
        return result
    }

    private func copyRedacted() {
        NSPasteboard.general.clearContents()
        if mode == .text {
            NSPasteboard.general.setString(redactedText, forType: .string)
            statusBanner = "已复制脱敏文本到剪贴板。"
        } else {
            NSPasteboard.general.setString("Sideband 脱敏图片占位（已遮罩 \(masks.count) 处，\(stripEXIF ? "已剥离 EXIF" : "保留元数据")）", forType: .string)
            statusBanner = "已触发复制（原生图像合成与 EXIF 剥离待实机链路接入）。"
        }
    }

    private func saveRedactedCopy() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = mode == .text ? "redacted-copy.txt" : "redacted-preview.txt"
        panel.title = "另存已脱敏副本（不记录路径历史）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let content = mode == .text
            ? redactedText
            : "Sideband 图片脱敏预览摘要（已添加 \(masks.count) 处实心遮罩；\(stripEXIF ? "已设置剥离 EXIF/GPS" : "保留 EXIF")；完整图形渲染导出待实机接入）。"
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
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
