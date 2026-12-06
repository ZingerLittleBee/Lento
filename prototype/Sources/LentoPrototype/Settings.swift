import AppKit
import SwiftUI

struct SettingsView: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        TabView(selection: $store.settingsTab) {
            Tab("通用", systemImage: "gearshape", value: SettingsTab.general) {
                GeneralSettings()
            }
            Tab("听写", systemImage: "mic", value: SettingsTab.dictation) {
                DictationSettings()
            }
            Tab("输出", systemImage: "text.cursor", value: SettingsTab.output) {
                OutputSettings()
            }
            Tab("模型", systemImage: "cpu", value: SettingsTab.model) {
                ModelSettings()
            }
        }
        .frame(width: 520)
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
    }
}

struct DictationSettings: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsForm {
            Section("快捷键") {
                Picker("按住说话", selection: $store.trigger) {
                    ForEach(["右侧 Option ⌥", "左侧 Option ⌥", "右侧 Command ⌘", "Fn"], id: \.self) { key in
                        Text(key).tag(key)
                    }
                }
                Toggle(isOn: $store.doubleTapLock) {
                    Text("连按两下锁定")
                    Text("不用一直按着，再按一次结束")
                }
                LabeledContent("取消这一次") {
                    Text("esc")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            Section("浮窗") {
                Picker("位置", selection: $store.hudStyle) {
                    ForEach(HUDStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                Toggle(isOn: $store.livePreview) {
                    Text("实时显示文字")
                    Text("说话时在浮窗里显示识别结果")
                }
                LabeledContent("预览") {
                    Button("演示一次") {
                        store.demo?()
                    }
                }
            }
            Section("麦克风") {
                Picker("输入设备", selection: $store.inputDevice) {
                    ForEach(["MacBook Pro 麦克风", "AirPods Pro", "Studio Display 麦克风"], id: \.self) { value in
                        Text(value).tag(value)
                    }
                }
                LabeledContent("输入音量") {
                    InputLevelMeter()
                        .frame(width: 170, height: 14)
                }
            }
        }
    }
}

struct OutputSettings: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsForm {
            Section {
                Picker("风格", selection: $store.outputStyle) {
                    ForEach(OutputStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                ZStack(alignment: .leading) {
                    Text(store.outputStyle.example)
                        .foregroundStyle(.secondary)
                        .id(store.outputStyle)
                        .transition(.blurReplace)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(Motion.soft, value: store.outputStyle)
                Picker("文字去向", selection: $store.destination) {
                    ForEach(["插入到光标处", "只拷贝到剪贴板"], id: \.self) { value in
                        Text(value).tag(value)
                    }
                }
                Toggle("中英文之间自动加空格", isOn: $store.autoSpace)
                Toggle("插入后恢复剪贴板", isOn: $store.restoreClipboard)
            }
        }
    }
}

struct ModelSettings: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsForm {
            Section {
                LabeledContent {
                    trailing(for: "pro", state: .installed)
                } label: {
                    Text("Pro 1.7B")
                    Text("更准，适合长句和中英混说 · 846 MB")
                }
                LabeledContent {
                    trailing(for: "standard", state: store.standardModel)
                } label: {
                    Text("标准 0.6B")
                    Text("更快，占用内存更少 · 478 MB")
                }
                LabeledContent {
                    Text("已安装")
                        .foregroundStyle(.secondary)
                } label: {
                    Text("润色引擎")
                    Text("只有「书面润色」会用到 · 78 MB")
                }
            } header: {
                Text("模型")
            } footer: {
                Text("声音和文字都只在这台 Mac 上处理，不会上传。")
                    .foregroundStyle(.secondary)
            }
            Section("存储") {
                LabeledContent("模型位置") {
                    HStack(spacing: 8) {
                        Text("~/资源库/Application Support/Lento")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("显示", systemImage: "arrow.forward.circle.fill") {}
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                Picker("空闲后释放内存", selection: $store.releaseAfter) {
                    Text("5 分钟").tag(5)
                    Text("10 分钟").tag(10)
                    Text("30 分钟").tag(30)
                    Text("从不").tag(0)
                }
                LabeledContent("从本地文件夹导入") {
                    Button("选择文件夹…") {}
                }
            }
        }
    }

    @ViewBuilder
    private func trailing(for model: String, state: ModelState) -> some View {
        ZStack(alignment: .trailing) {
            switch state {
            case .available:
                Button("下载") {
                    store.downloadStandardModel()
                }
                .transition(.blurReplace)
            case .downloading(let progress):
                HStack(spacing: 8) {
                    Text("\(Int(progress * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText(value: progress))
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                }
                .transition(.blurReplace)
            case .installed:
                if store.activeModel == model {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                        Text("使用中")
                            .foregroundStyle(.secondary)
                    }
                    .transition(.blurReplace)
                } else {
                    Button("使用") {
                        withAnimation(Motion.soft) {
                            store.activeModel = model
                        }
                    }
                    .transition(.blurReplace)
                }
            }
        }
        .animation(Motion.soft, value: store.activeModel)
    }
}

struct GeneralSettings: View {
    @Environment(Store.self) private var store
    @State private var confirming = false

    var body: some View {
        @Bindable var store = store
        SettingsForm {
            Section {
                Toggle("登录时自动启动", isOn: $store.launchAtLogin)
                Toggle(isOn: $store.showDockIcon) {
                    Text("在程序坞显示图标")
                    Text("关闭后只留在菜单栏")
                }
                Toggle(isOn: $store.sounds) {
                    Text("提示音")
                    Text("开始和完成时各响一声")
                }
            }
            Section("记录") {
                Toggle("保存听写记录", isOn: $store.keepHistory)
                Picker("自动清理", selection: $store.cleanup) {
                    ForEach(["从不", "7 天后", "30 天后"], id: \.self) { value in
                        Text(value).tag(value)
                    }
                }
                .disabled(!store.keepHistory)
                LabeledContent {
                    Button("清空…", role: .destructive) {
                        confirming = true
                    }
                } label: {
                    Text("清空全部记录")
                    Text("现在有 \(store.entries.count) 条，清空后无法恢复")
                }
            }
            Section {
                LabeledContent("麦克风") {
                    Granted()
                }
                LabeledContent {
                    Granted()
                } label: {
                    Text("辅助功能")
                    Text("用来把文字插入到光标处")
                }
            } header: {
                Text("权限")
            } footer: {
                Text("Lento 0.1 · 语音识别基于开源项目 Chime 的本地引擎与 Qwen3-ASR 模型")
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("清空全部记录？", isPresented: $confirming) {
            Button("清空", role: .destructive) {
                withAnimation(Motion.soft) {
                    store.entries.removeAll()
                }
            }
        } message: {
            Text("这台 Mac 上保存的全部听写记录都会被删除，无法恢复。")
        }
    }
}

struct Granted: View {
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text("已允许")
                .foregroundStyle(.secondary)
        }
    }
}

struct InputLevelMeter: NSViewRepresentable {
    func makeNSView(context: Context) -> NSLevelIndicator {
        let indicator = NSLevelIndicator()
        indicator.levelIndicatorStyle = .discreteCapacity
        indicator.minValue = 0
        indicator.maxValue = 16
        indicator.warningValue = 13
        indicator.criticalValue = 15
        indicator.isEditable = false
        context.coordinator.start(indicator)
        return indicator
    }

    func updateNSView(_ nsView: NSLevelIndicator, context: Context) {}

    static func dismantleNSView(_ nsView: NSLevelIndicator, coordinator: Coordinator) {
        coordinator.stop()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator {
        private var task: Task<Void, Never>?

        func start(_ indicator: NSLevelIndicator) {
            task = Task { @MainActor [weak indicator] in
                var clock = 0.0
                while !Task.isCancelled {
                    guard let indicator else { return }
                    clock += 0.08
                    let value = 5 + 3.5 * sin(clock * 1.3) + 2.5 * sin(clock * 3.7) + Double.random(in: -0.8...0.8)
                    indicator.doubleValue = max(0, value)
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
        }

        func stop() {
            task?.cancel()
        }
    }
}
