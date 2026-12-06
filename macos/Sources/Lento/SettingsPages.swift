import AppKit
import Combine
import SwiftUI

@MainActor
final class MicMonitor: ObservableObject {
    @Published private(set) var level: Float = 0

    private let capture = AudioCapture()
    private var running = false

    func start(deviceUID: String?) {
        guard Permissions.microphoneGranted else { return }
        stop()
        running = true
        capture.stream(
            deviceUID: deviceUID,
            to: { [weak self] samples in
                let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
                let value = min(1, peak * 4)
                Task { @MainActor [weak self] in
                    guard let self, self.running else { return }
                    self.level = max(value, self.level * 0.82)
                }
            },
            onError: { _ in }
        )
    }

    func stop() {
        guard running else { return }
        running = false
        capture.stop()
        level = 0
    }
}

struct DictationSettingsPage: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var dictation: DictationController
    @StateObject private var monitor = MicMonitor()
    @State private var devices: [AudioInputDevice] = []
    @State private var defaultDeviceName: String?
    @State private var microphoneGranted = Permissions.microphoneGranted

    var body: some View {
        ScrollingPage(title: "听写", subtitle: "怎么开始说、说完之后文字去哪") {
            SettingsGroup(label: "快捷键") {
                SettingRow(title: "按住说话", caption: "按住开始，松开后整理并插入文字") {
                    Picker("", selection: $settings.triggerKey) {
                        ForEach(TriggerKey.allCases) { key in
                            Text(key.title).tag(key)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                RowDivider()
                ToggleRow(
                    title: "连按两下锁定",
                    caption: "进入免按模式，说完再按一次完成",
                    isOn: $settings.doubleTapLock
                )
                RowDivider()
                SettingRow(title: "取消这一次", caption: "说错了随时按，不会留下任何文字") {
                    Keycap(text: "esc")
                }
            }

            SettingsGroup(label: "麦克风") {
                SettingRow(title: "输入设备") {
                    Picker("", selection: $settings.microphoneUID) {
                        Text(defaultDeviceName.map { "跟随系统（\($0)）" } ?? "跟随系统").tag(String?.none)
                        ForEach(devices) { device in
                            Text(device.name).tag(String?.some(device.uid))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                RowDivider()
                SettingRow(title: "输入音量", caption: microphoneGranted ? "说句话，看看指示条有没有跳动" : "还没有麦克风权限") {
                    if microphoneGranted {
                        LevelBar(level: monitor.level)
                    } else {
                        Button("去授权") {
                            requestMicrophone()
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "文字风格")
                HStack(alignment: .top, spacing: 10) {
                    ForEach(OutputStyle.allCases) { style in
                        StyleCard(style: style, selected: settings.outputStyle == style) {
                            settings.outputStyle = style
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            SettingsGroup(label: "说完之后") {
                SettingRow(title: "文字去向", caption: "找不到输入框时，会自动改为复制") {
                    Picker("", selection: $settings.insertMode) {
                        ForEach(InsertMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                RowDivider()
                ToggleRow(
                    title: "中英文之间自动加空格",
                    caption: "「用 Xcode 打开」而不是「用Xcode打开」",
                    isOn: $settings.spaceBetweenScripts
                )
                RowDivider()
                ToggleRow(
                    title: "实时显示文字",
                    caption: "边说边在浮层里预览，关掉更省电",
                    isOn: $settings.livePreview
                )
                RowDivider()
                ToggleRow(
                    title: "插入后恢复剪贴板",
                    caption: "不覆盖你之前复制的内容",
                    isOn: $settings.restoreClipboard
                )
            }
        }
        .onAppear {
            reloadDevices()
            monitor.start(deviceUID: settings.microphoneUID)
        }
        .onDisappear {
            monitor.stop()
        }
        .onChange(of: settings.microphoneUID) { _, uid in
            monitor.start(deviceUID: uid)
        }
        .onChange(of: dictation.phase.isBusy) { _, busy in
            if busy {
                monitor.stop()
            } else {
                monitor.start(deviceUID: settings.microphoneUID)
            }
        }
    }

    private func reloadDevices() {
        devices = AudioDevices.inputDevices()
        defaultDeviceName = AudioDevices.defaultInputName()
        microphoneGranted = Permissions.microphoneGranted
        if let uid = settings.microphoneUID, !devices.contains(where: { $0.uid == uid }) {
            settings.microphoneUID = nil
        }
    }

    private func requestMicrophone() {
        if Permissions.microphoneStatus == .notDetermined {
            Task {
                microphoneGranted = await Permissions.requestMicrophone()
                if microphoneGranted {
                    monitor.start(deviceUID: settings.microphoneUID)
                }
            }
        } else {
            Permissions.openSettings(.microphone)
        }
    }
}

private struct LevelBar: View {
    let level: Float

    private static let segments = 14

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<Self.segments, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Float(index) < level * Float(Self.segments) ? Theme.accent : Theme.border)
                    .frame(width: 6, height: 14)
            }
        }
        .animation(.linear(duration: 0.06), value: level)
    }
}

private struct StyleCard: View {
    let style: OutputStyle
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(style.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 4)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? Theme.accent : Theme.border)
                }
                Text(style.example)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Text(style.caption)
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? Theme.accentText : Theme.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(selected ? Theme.tint : Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Theme.accent : Theme.border, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct ModelSettingsPage: View {
    @EnvironmentObject private var models: ModelManager
    @EnvironmentObject private var settings: AppSettings
    @State private var importError: String?

    var body: some View {
        ScrollingPage(title: "模型", subtitle: "语音识别完全在这台 Mac 上运行") {
            if !models.importable.isEmpty {
                ImportBanner()
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "识别模型")
                HStack(alignment: .top, spacing: 10) {
                    ForEach(ModelTier.allCases) { tier in
                        TierCard(tier: tier)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            SettingsGroup(label: "润色引擎", footnote: "只有「书面润色」风格会用到它，其他风格不需要。") {
                SettingRow(title: "润色引擎", caption: "把口语改写得更像书面语，约 78 MB") {
                    ModelActions(item: .editTagger, compact: true)
                }
            }

            SettingsGroup(label: "存储") {
                SettingRow(title: "模型位置", caption: displayPath) {
                    Button("在访达中显示") {
                        models.revealInFinder()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                RowDivider()
                SettingRow(title: "空闲后释放内存", caption: "模型留在内存里时，按下就能说") {
                    Picker("", selection: $settings.idleMinutes) {
                        ForEach(AppSettings.idleMinuteChoices, id: \.self) { minutes in
                            Text("\(minutes) 分钟").tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                RowDivider()
                SettingRow(title: "从本地文件夹导入", caption: importError ?? "已经有模型文件时，不用重新下载") {
                    Button("选择文件夹…") {
                        importFolder()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "lock")
                    .font(.system(size: 11))
                Text("声音和文字都只在本机处理，不会上传到任何服务器。已用空间 \(Formatters.megabytes(models.diskUsage))。")
                    .font(.system(size: 11.5))
            }
            .foregroundStyle(Theme.tertiary)
        }
        .onAppear {
            models.refresh()
        }
    }

    private var displayPath: String {
        (models.root.path as NSString).abbreviatingWithTildeInPath
    }

    private func importFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try models.importFolder(url)
            importError = nil
        } catch {
            importError = error.localizedDescription
        }
    }
}

struct ImportBanner: View {
    @EnvironmentObject private var models: ModelManager

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 16))
                .foregroundStyle(Theme.accentText)
            VStack(alignment: .leading, spacing: 2) {
                Text("这台 Mac 上已经有 Chime 下载好的模型")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("可以直接复用：\(names)。不占用额外下载流量。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            if models.importing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("复用现有模型") {
                    models.importFromChime()
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(14)
        .background(Theme.tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.tintBorder, lineWidth: 1)
        )
    }

    private var names: String {
        ModelItem.allCases
            .filter { models.importable.contains($0) }
            .map(\.displayName)
            .joined(separator: "、")
    }
}

extension ModelItem {
    var displayName: String {
        switch self {
        case .standard: ModelTier.standard.title
        case .pro: ModelTier.pro.title
        case .editTagger: "润色引擎"
        }
    }
}

private struct TierCard: View {
    let tier: ModelTier

    @EnvironmentObject private var models: ModelManager

    private var item: ModelItem {
        ModelItem(tier: tier)
    }

    private var active: Bool {
        models.activeTier == tier
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(tier.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 4)
                if active {
                    Text("使用中")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accentText)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Theme.tintBorder, lineWidth: 1)
                        )
                }
            }
            .frame(height: 22)
            Text(tier.summary)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Text("下载约 \(Formatters.megabytes(item.archiveBytes))")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            ModelActions(item: item, compact: false)
                .frame(minHeight: 30, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(active ? Theme.tint : Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(active ? Theme.accent : Theme.border, lineWidth: active ? 1.5 : 1)
        )
    }
}

struct ModelActions: View {
    let item: ModelItem
    let compact: Bool

    @EnvironmentObject private var models: ModelManager
    @State private var confirmingRemoval = false

    var body: some View {
        if let state = models.downloads[item] {
            downloading(state)
        } else if models.installed.contains(item) {
            installed
        } else {
            VStack(alignment: compact ? .trailing : .leading, spacing: 6) {
                Button("下载") {
                    models.download(item)
                }
                .buttonStyle(PrimaryButtonStyle())
                if let failure = models.failures[item] {
                    Text(failure)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.danger)
                        .lineLimit(2)
                }
            }
        }
    }

    private func downloading(_ state: DownloadState) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: state.fraction)
                    .progressViewStyle(.linear)
                    .tint(Theme.accent)
                    .frame(width: compact ? 120 : nil)
                Text(caption(for: state))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
            Button("取消") {
                models.cancelDownload(item)
            }
            .buttonStyle(QuietButtonStyle())
        }
    }

    @ViewBuilder
    private var installed: some View {
        HStack(spacing: 8) {
            if let tier = item.tier {
                if models.activeTier != tier {
                    Button("使用") {
                        models.select(tier)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            } else {
                Label("已安装", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.success)
            }
            Button("删除") {
                confirmingRemoval = true
            }
            .buttonStyle(QuietButtonStyle(color: Theme.danger))
            if !compact {
                Spacer(minLength: 0)
            }
        }
        .confirmationDialog("删除「\(item.displayName)」？", isPresented: $confirmingRemoval) {
            Button("删除", role: .destructive) {
                models.remove(item)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模型文件会从这台 Mac 上移除，之后需要重新下载或导入才能使用。")
        }
    }

    private func caption(for state: DownloadState) -> String {
        switch state.stage {
        case .downloading:
            "\(Formatters.megabytes(state.received)) / \(Formatters.megabytes(state.total))"
        case .verifying:
            "正在校验…"
        case .unpacking:
            "正在解压…"
        }
    }
}

struct GeneralSettingsPage: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var history: HistoryStore
    @State private var microphoneGranted = Permissions.microphoneGranted
    @State private var accessibilityGranted = Permissions.accessibilityGranted
    @State private var confirmingClear = false

    private let refresh = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollingPage(title: "通用", subtitle: "启动方式、记录和系统权限") {
            SettingsGroup(label: "应用") {
                SettingRow(title: "登录时自动启动", caption: "开机后就在菜单栏待命") {
                    Toggle("", isOn: Binding(
                        get: { settings.launchAtLogin },
                        set: { settings.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(Theme.accent)
                }
                RowDivider()
                ToggleRow(title: "在程序坞显示图标", caption: "关闭后只留在菜单栏", isOn: $settings.showDockIcon)
                RowDivider()
                ToggleRow(title: "提示音", caption: "开始和完成时各响一声", isOn: $settings.playSounds)
            }

            SettingsGroup(label: "记录") {
                ToggleRow(title: "保存听写记录", caption: "关闭后，说过的话不会留在「记录」里", isOn: $settings.saveHistory)
                RowDivider()
                SettingRow(title: "自动清理") {
                    Picker("", selection: $settings.retentionDays) {
                        ForEach(AppSettings.retentionChoices, id: \.self) { days in
                            Text(days == 0 ? "永久保留" : "保留 \(days) 天").tag(days)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                RowDivider()
                SettingRow(title: "清空全部记录", caption: "现在有 \(history.entries.count) 条，清空后无法恢复") {
                    Button("清空…") {
                        confirmingClear = true
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(history.entries.isEmpty)
                }
            }

            SettingsGroup(label: "权限") {
                PermissionRow(
                    title: "麦克风",
                    caption: "用来听你说话",
                    granted: microphoneGranted
                ) {
                    requestMicrophone()
                }
                RowDivider()
                PermissionRow(
                    title: "辅助功能",
                    caption: "用来响应快捷键，并把文字插入到光标处",
                    granted: accessibilityGranted
                ) {
                    Permissions.promptAccessibility()
                    Permissions.openSettings(.accessibility)
                }
            }

            Text("Lento \(Self.version) · 语音识别基于开源项目 Chime 的本地引擎与 Qwen3-ASR 模型。")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.tertiary)
        }
        .onReceive(refresh) { _ in
            microphoneGranted = Permissions.microphoneGranted
            accessibilityGranted = Permissions.accessibilityGranted
        }
        .onChange(of: settings.retentionDays) { _, days in
            history.prune(retentionDays: days)
        }
        .confirmationDialog("清空全部听写记录？", isPresented: $confirmingClear) {
            Button("清空", role: .destructive) {
                history.clear()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会删除这台 Mac 上保存的全部 \(history.entries.count) 条记录，无法恢复。")
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    private func requestMicrophone() {
        if Permissions.microphoneStatus == .notDetermined {
            Task {
                microphoneGranted = await Permissions.requestMicrophone()
            }
        } else {
            Permissions.openSettings(.microphone)
        }
    }
}

struct PermissionRow: View {
    let title: String
    let caption: String
    let granted: Bool
    let request: () -> Void

    var body: some View {
        SettingRow(title: title, caption: caption) {
            if granted {
                Label("已允许", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.success)
            } else {
                Button("去授权", action: request)
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
    }
}
