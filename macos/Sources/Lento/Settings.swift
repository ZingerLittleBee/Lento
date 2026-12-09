import AppKit
import Combine
import SwiftUI

enum SettingsTab: Int, CaseIterable {
    case general
    case dictation
    case output
    case styles
    case model
    case api

    static let width: CGFloat = 520

    var title: String {
        switch self {
        case .general: "通用"
        case .dictation: "听写"
        case .output: "输出"
        case .styles: "风格"
        case .model: "模型"
        case .api: "接口"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .dictation: "mic"
        case .output: "text.cursor"
        case .styles: "wand.and.stars"
        case .model: "cpu"
        case .api: "network"
        }
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let context: AppContext
    private var window: NSWindow?
    private var tabs: SettingsTabController?

    init(context: AppContext) {
        self.context = context
        super.init()
    }

    func show(_ tab: SettingsTab? = nil) {
        let created = window == nil
        if created {
            makeWindow()
        }
        guard let window, let tabs else { return }
        if let tab, tabs.selectedTabViewItemIndex != tab.rawValue {
            tabs.selectedTabViewItemIndex = tab.rawValue
        }
        if created {
            tabs.fitWindow(animated: false)
            window.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window?.delegate = nil
        window = nil
        tabs = nil
    }

    private func makeWindow() {
        let tabs = SettingsTabController()
        tabs.tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            let controller = NSHostingController(rootView: SettingsPage(tab: tab).appContext(context))
            controller.sizingOptions = [.preferredContentSize]
            controller.title = tab.title
            tabs.measures[tab.rawValue] = { [weak controller] in
                controller?.sizeThatFits(in: CGSize(width: SettingsTab.width, height: 0)).height ?? 0
            }
            let item = NSTabViewItem(viewController: controller)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        self.tabs = tabs
    }
}

final class SettingsTabController: NSTabViewController {
    var measures: [Int: () -> CGFloat] = [:]

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        fitWindow(animated: view.window?.isVisible == true)
    }

    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        super.preferredContentSizeDidChange(for: viewController)
        guard selectedTabViewItemIndex >= 0, tabViewItems[selectedTabViewItemIndex].viewController === viewController else { return }
        fitWindow(animated: view.window?.isVisible == true)
    }

    func fitWindow(animated: Bool) {
        guard let window = view.window,
              let contentView = window.contentView,
              let height = measures[selectedTabViewItemIndex]?(),
              height > 0
        else { return }
        let deltaWidth = SettingsTab.width - contentView.frame.width
        let deltaHeight = ceil(height) - contentView.frame.height
        guard abs(deltaWidth) > 0.5 || abs(deltaHeight) > 0.5 else { return }
        var frame = window.frame
        frame.size.width += deltaWidth
        frame.size.height += deltaHeight
        frame.origin.y -= deltaHeight
        window.setFrame(frame, display: true, animate: animated && !Motion.reduce)
    }
}

struct SettingsPage: View {
    let tab: SettingsTab

    var body: some View {
        Group {
            switch tab {
            case .general:
                GeneralSettings()
            case .dictation:
                DictationSettings()
            case .output:
                OutputSettings()
            case .styles:
                StyleSettings()
            case .model:
                ModelSettings()
            case .api:
                APISettings()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

extension View {
    func formFooter() -> some View {
        foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form {
            content
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: SettingsTab.width)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var updates: UpdateController
    @State private var microphoneGranted = Permissions.microphoneGranted
    @State private var accessibilityGranted = Permissions.accessibilityGranted
    @State private var confirmingClear = false

    var body: some View {
        SettingsForm {
            Section {
                Toggle(isOn: Binding(get: { settings.launchAtLogin }, set: { settings.setLaunchAtLogin($0) })) {
                    Text("登录时自动启动")
                    Text("开机后就在菜单栏待命")
                }
                Toggle(isOn: $settings.showDockIcon) {
                    Text("在程序坞显示图标")
                    Text("关闭后只留在菜单栏")
                }
                Toggle(isOn: $settings.playSounds) {
                    Text("提示音")
                    Text("开始和完成时各响一声")
                }
            }
            Section("记录") {
                Toggle(isOn: $settings.saveHistory) {
                    Text("保存听写记录")
                    Text("关闭后，说过的话不会留在「记录」里")
                }
                Picker("自动清理", selection: $settings.retentionDays) {
                    ForEach(AppSettings.retentionChoices, id: \.self) { days in
                        Text(days == 0 ? "永不" : "\(days) 天后").tag(days)
                    }
                }
                .disabled(!settings.saveHistory)
                LabeledContent {
                    Button("清空…", role: .destructive) {
                        confirmingClear = true
                    }
                    .disabled(history.entries.isEmpty)
                } label: {
                    Text("清空全部记录")
                    Text("现在有 \(history.entries.count) 条，清空后无法恢复")
                }
            }
            Section {
                LabeledContent {
                    PermissionStatus(granted: microphoneGranted) {
                        requestMicrophone()
                    }
                } label: {
                    Text("麦克风")
                    Text("用来听你说话")
                }
                LabeledContent {
                    PermissionStatus(granted: accessibilityGranted) {
                        Permissions.promptAccessibility()
                        Permissions.openSettings(.accessibility)
                    }
                } label: {
                    Text("辅助功能")
                    Text("用来响应快捷键，并把文字插入到光标处")
                }
            } header: {
                Text("权限")
            }
            Section {
                Toggle(isOn: Binding(get: { updates.automaticChecks }, set: { updates.automaticChecks = $0 })) {
                    Text("自动检查更新")
                    Text("每天在后台看一次有没有新版本")
                }
                if updates.allowsAutomaticInstalls {
                    Toggle(isOn: Binding(get: { updates.automaticInstalls }, set: { updates.automaticInstalls = $0 })) {
                        Text("自动下载并安装")
                        Text("新版本会在退出 Lento 时装好")
                    }
                    .disabled(!updates.automaticChecks)
                }
                LabeledContent {
                    Button("检查更新…") {
                        updates.checkForUpdates()
                    }
                    .disabled(!updates.canCheck)
                } label: {
                    if let version = updates.pendingVersion {
                        Text("新版本 \(version) 可以安装")
                    } else {
                        Text("Lento \(UpdateController.currentVersion)")
                    }
                    if let lastCheck = updates.lastCheck {
                        Text("上次检查：\(lastCheck.formatted(.relative(presentation: .named)))")
                    } else {
                        Text("还没有检查过")
                    }
                }
            } header: {
                Text("更新")
            } footer: {
                Text("语音识别基于开源项目 Chime 的本地引擎与 Qwen3-ASR 模型")
                    .formFooter()
            }
        }
        .task {
            while !Task.isCancelled {
                microphoneGranted = Permissions.microphoneGranted
                accessibilityGranted = Permissions.accessibilityGranted
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
        .onChange(of: settings.retentionDays) { _, days in
            history.prune(retentionDays: days)
        }
        .confirmationDialog("清空全部听写记录？", isPresented: $confirmingClear) {
            Button("清空", role: .destructive) {
                history.clear()
            }
        } message: {
            Text("这台 Mac 上保存的 \(history.entries.count) 条记录都会被删除，无法恢复。")
        }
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

struct PermissionStatus: View {
    let granted: Bool
    let request: () -> Void

    var body: some View {
        ZStack(alignment: .trailing) {
            if granted {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("已允许")
                        .foregroundStyle(.secondary)
                }
                .transition(.blurReplace)
            } else {
                Button("去授权", action: request)
                    .transition(.blurReplace)
            }
        }
        .animation(Motion.soft, value: granted)
    }
}

struct DictationSettings: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var dictation: DictationController
    @StateObject private var monitor = MicMonitor()
    @State private var devices: [AudioInputDevice] = []
    @State private var defaultDeviceName: String?
    @State private var microphoneGranted = Permissions.microphoneGranted

    var body: some View {
        SettingsForm {
            Section("快捷键") {
                Picker(selection: $settings.triggerKey) {
                    ForEach(TriggerKey.allCases) { key in
                        Text(key.title).tag(key)
                    }
                } label: {
                    Text("按住说话")
                    Text("按住开始，松开后整理并插入文字")
                }
                Toggle(isOn: $settings.doubleTapLock) {
                    Text("连按两下锁定")
                    Text("不用一直按着，说完再按一次结束")
                }
                LabeledContent {
                    Text("esc")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                } label: {
                    Text("取消这一次")
                    Text("说错了随时按，不会留下任何文字")
                }
            }
            Section("浮窗") {
                Toggle(isOn: $settings.livePreview) {
                    Text("实时显示文字")
                    Text("说话时在屏幕底部的浮窗里显示识别结果")
                }
            }
            Section("麦克风") {
                Picker("输入设备", selection: microphoneSelection) {
                    Text(defaultDeviceName.map { "跟随系统（\($0)）" } ?? "跟随系统")
                        .tag(String?.none)
                    ForEach(devices) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                    if let title = settings.disconnectedMicrophoneTitle(among: devices) {
                        Text(title).tag(settings.microphoneUID)
                    }
                }
                LabeledContent("输入音量") {
                    if microphoneGranted {
                        InputLevelMeter(level: monitor.level)
                            .frame(width: 170, height: 14)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    } else {
                        Button("去授权") {
                            requestMicrophone()
                        }
                    }
                }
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

    private var microphoneSelection: Binding<String?> {
        Binding(
            get: { settings.microphoneUID },
            set: { uid in
                guard uid != settings.microphoneUID else { return }
                settings.selectMicrophone(devices.first { $0.uid == uid })
            }
        )
    }

    private func reloadDevices() {
        devices = AudioDevices.inputDevices()
        defaultDeviceName = AudioDevices.defaultInputName()
        microphoneGranted = Permissions.microphoneGranted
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

struct InputLevelMeter: NSViewRepresentable {
    let level: Float

    func makeNSView(context: Context) -> NSLevelIndicator {
        let indicator = NSLevelIndicator()
        indicator.levelIndicatorStyle = .discreteCapacity
        indicator.minValue = 0
        indicator.maxValue = 16
        indicator.warningValue = 13
        indicator.criticalValue = 15
        indicator.isEditable = false
        return indicator
    }

    func updateNSView(_ indicator: NSLevelIndicator, context: Context) {
        indicator.doubleValue = Double(level) * 16
    }
}

struct OutputSettings: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelManager
    @EnvironmentObject private var styles: StyleStore
    @EnvironmentObject private var rewriter: Rewriter
    @EnvironmentObject private var navigation: Navigation

    private var needsPolisher: Bool {
        settings.style == .builtIn(.writtenPolish) && !models.installed.contains(.editTagger)
    }

    private var needsRewriter: Bool {
        styles.custom(for: settings.style) != nil && rewriter.readiness != .ready
    }

    var body: some View {
        SettingsForm {
            Section {
                Picker(selection: $settings.style) {
                    styleOptions(styles.styles)
                } label: {
                    Text("默认风格")
                    Text("没有按 App 单独设置时都用它")
                }
                ZStack(alignment: .topLeading) {
                    stylePreview
                        .id(settings.style)
                        .transition(.blurReplace)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if needsRewriter {
                    LabeledContent {
                        Button("去设置") {
                            navigation.openSettings?(.model)
                        }
                    } label: {
                        Text("需要改写模型")
                        Text("\(rewriter.readinessMessage)，现在会插入未改写的文字")
                    }
                    .transition(.opacity)
                }
                if needsPolisher {
                    LabeledContent {
                        Button("去下载") {
                            navigation.openSettings?(.model)
                        }
                    } label: {
                        Text("需要润色引擎")
                        Text("书面润色要用到它，下载约 \(Formatters.megabytes(ModelItem.editTagger.archiveBytes))")
                    }
                    .transition(.opacity)
                }
            }
            .animation(Motion.soft, value: settings.style)
            Section {
                Picker(selection: $settings.insertMode) {
                    ForEach(InsertMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                } label: {
                    Text("文字去向")
                    Text("找不到输入框时，会自动改为复制")
                }
                Toggle(isOn: $settings.spaceBetweenScripts) {
                    Text("中英文之间自动加空格")
                    Text("「用 Xcode 打开」而不是「用Xcode打开」")
                }
                Toggle(isOn: $settings.restoreClipboard) {
                    Text("插入后恢复剪贴板")
                    Text("不覆盖你之前复制的内容")
                }
            }
        }
    }

    @ViewBuilder
    private var stylePreview: some View {
        if case let .builtIn(style) = settings.style {
            VStack(alignment: .leading, spacing: 4) {
                Text(style.example)
                    .foregroundStyle(.secondary)
                Text(style.caption)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        } else if let custom = styles.custom(for: settings.style) {
            VStack(alignment: .leading, spacing: 4) {
                Text(custom.prompt)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                Text("听写结束后按这段要求改写")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

@ViewBuilder
func styleOptions(_ custom: [WritingStyle]) -> some View {
    ForEach(OutputStyle.allCases) { style in
        Text(style.title).tag(StyleChoice.builtIn(style))
    }
    if !custom.isEmpty {
        Divider()
        ForEach(custom) { style in
            Text(style.name).tag(StyleChoice.custom(style.id))
        }
    }
}

struct ModelSettings: View {
    @EnvironmentObject private var models: ModelManager
    @EnvironmentObject private var settings: AppSettings
    @State private var importError: String?
    @State private var importing = false
    @State private var removing: ModelItem?

    var body: some View {
        SettingsForm {
            if !models.importable.isEmpty {
                Section {
                    LabeledContent {
                        ZStack(alignment: .trailing) {
                            if models.importing {
                                ProgressView()
                                    .controlSize(.small)
                                    .transition(.blurReplace)
                            } else {
                                Button("直接使用") {
                                    models.importFromChime()
                                }
                                .transition(.blurReplace)
                            }
                        }
                        .animation(Motion.soft, value: models.importing)
                    } label: {
                        Text("发现 Chime 已下载的模型")
                        Text("\(importableNames)，不用再下载")
                    }
                }
            }
            Section {
                ForEach([ModelItem.pro, .standard, .editTagger]) { item in
                    ModelRow(item: item) {
                        removing = item
                    }
                }
            } header: {
                Text("语音模型")
            } footer: {
                Text("声音只在这台 Mac 上识别，不会上传。已用空间 \(Formatters.megabytes(models.diskUsage))。")
                    .formFooter()
            }
            RewriteEngineSection()
            Section("存储") {
                LabeledContent("模型位置") {
                    HStack(spacing: 6) {
                        Text((models.root.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("在访达中显示", systemImage: "arrow.forward.circle.fill") {
                            models.revealInFinder()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("在访达中显示")
                    }
                }
                Picker(selection: $settings.idleMinutes) {
                    ForEach(AppSettings.idleMinuteChoices, id: \.self) { minutes in
                        Text("\(minutes) 分钟").tag(minutes)
                    }
                } label: {
                    Text("空闲后释放内存")
                    Text("模型留在内存里时，按下就能说")
                }
                LabeledContent {
                    Button("选择文件夹…") {
                        importing = true
                    }
                } label: {
                    Text("从本地文件夹导入")
                    if let importError {
                        Text(importError)
                            .foregroundStyle(.red)
                    } else {
                        Text("已经有模型文件时，不用重新下载")
                    }
                }
            }
        }
        .onAppear {
            models.refresh()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            guard case let .success(url) = result else { return }
            do {
                try models.importFolder(url)
                importError = nil
            } catch {
                importError = error.localizedDescription
            }
        }
        .confirmationDialog(
            "删除「\(removing?.displayName ?? "")」？",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { item in
            Button("删除", role: .destructive) {
                models.remove(item)
            }
        } message: { _ in
            Text("模型文件会从这台 Mac 上移除，之后需要重新下载或导入才能使用。")
        }
    }

    private var importableNames: String {
        ModelItem.allCases
            .filter { models.importable.contains($0) }
            .map(\.displayName)
            .joined(separator: "、")
    }
}

struct ModelRow: View {
    let item: ModelItem
    let remove: () -> Void
    @EnvironmentObject private var models: ModelManager

    private var installed: Bool {
        models.installed.contains(item)
    }

    private var state: String {
        if let download = models.downloads[item] {
            return "download-\(download.stage)"
        }
        if installed {
            return item.tier.map { models.activeTier == $0 ? "active" : "installed" } ?? "installed"
        }
        return "available"
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                trailing
                if installed, models.downloads[item] == nil {
                    Menu {
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([models.directory(for: item)])
                        }
                        Divider()
                        Button("删除…", role: .destructive, action: remove)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(.secondary)
                    .help("更多")
                }
            }
            .animation(Motion.soft, value: state)
        } label: {
            Text(item.displayName)
            if let failure = models.failures[item] {
                Text(failure)
                    .foregroundStyle(.red)
            } else {
                Text(item.caption)
            }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        ZStack(alignment: .trailing) {
            if let download = models.downloads[item] {
                HStack(spacing: 8) {
                    Text(download.label)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                    ProgressView(value: download.fraction)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    Button("取消下载", systemImage: "xmark.circle.fill") {
                        models.cancelDownload(item)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("取消下载")
                }
                .transition(.blurReplace)
            } else if installed {
                if let tier = item.tier {
                    if models.activeTier == tier {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.tint)
                            Text("使用中")
                                .foregroundStyle(.secondary)
                        }
                        .transition(.blurReplace)
                    } else {
                        Button("使用") {
                            models.select(tier)
                        }
                        .transition(.blurReplace)
                    }
                } else {
                    Text("已安装")
                        .foregroundStyle(.secondary)
                        .transition(.blurReplace)
                }
            } else {
                Button("下载") {
                    models.download(item)
                }
                .transition(.blurReplace)
            }
        }
    }

}

extension DownloadState {
    var label: String {
        switch stage {
        case .downloading: "\(Int((fraction * 100).rounded()))%"
        case .verifying: "正在校验"
        case .unpacking: "正在解压"
        }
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

    var caption: String {
        let size = Formatters.megabytes(archiveBytes)
        return switch self {
        case .pro: "更准，适合长句和中英混说 · \(size)"
        case .standard: "更快，占用内存更少 · \(size)"
        case .editTagger: "只有「书面润色」会用到 · \(size)"
        }
    }
}
