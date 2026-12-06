import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct StyleSettings: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var styles: StyleStore
    @EnvironmentObject private var rewriter: Rewriter
    @EnvironmentObject private var navigation: Navigation
    @State private var editing: WritingStyle?
    @State private var pickingApp = false

    var body: some View {
        SettingsForm {
            if rewriter.readiness != .ready {
                Section {
                    LabeledContent {
                        Button("去设置") {
                            navigation.openSettings?(.model)
                        }
                    } label: {
                        Text("还没有改写模型")
                        Text("自定义风格靠它改写文字，可以在「模型」里下载一个，或者填写接口")
                    }
                }
            }
            Section {
                ForEach(styles.styles) { style in
                    StyleRow(style: style, isDefault: settings.style == .custom(style.id)) {
                        editing = style
                    }
                }
                if styles.styles.isEmpty {
                    Text("还没有自定义风格。用一句话说清你要的格式，比如「整理成 Markdown 待办」。")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    newStyleMenu
                }
            } header: {
                Text("自定义风格")
            } footer: {
                Text("听写结束后，Lento 按风格里的要求改写，再把结果插入。可以在菜单栏或「输出」里切换。")
                    .formFooter()
            }
            Section {
                ForEach(styles.rules) { rule in
                    AppRuleRow(rule: rule)
                }
                if styles.rules.isEmpty {
                    Text("还没有规则，所有 App 都用默认风格「\(styles.title(for: settings.style))」。")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Menu("添加 App…") {
                        ForEach(runningApps) { app in
                            Button {
                                addRule(bundleID: app.bundleID, name: app.name)
                            } label: {
                                Label {
                                    Text(app.name)
                                } icon: {
                                    Image(nsImage: app.icon)
                                }
                            }
                        }
                        if !runningApps.isEmpty {
                            Divider()
                        }
                        Button("其他 App…") {
                            pickingApp = true
                        }
                    }
                    .fixedSize()
                }
            } header: {
                Text("按 App 切换")
            } footer: {
                Text("在这些 App 里听写时，自动换成对应的风格。")
                    .formFooter()
            }
        }
        .animation(Motion.soft, value: styles.styles)
        .animation(Motion.soft, value: styles.rules)
        .sheet(item: $editing) { style in
            StyleEditor(style: style, isNew: styles.style(style.id) == nil)
                .appEnvironment(settings: settings, styles: styles, rewriter: rewriter)
        }
        .fileImporter(isPresented: $pickingApp, allowedContentTypes: [.applicationBundle]) { result in
            guard case let .success(url) = result, let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
            let name = (FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension
            addRule(bundleID: bundleID, name: name)
        }
    }

    @ViewBuilder
    private var newStyleMenu: some View {
        let templates = styles.unusedTemplates
        if templates.isEmpty {
            Button("新建风格…") {
                editing = WritingStyle(id: UUID(), name: "", prompt: "")
            }
        } else {
            Menu {
                ForEach(StyleTemplate.Group.allCases) { group in
                    let items = templates.filter { $0.group == group }
                    if !items.isEmpty {
                        Section(group.title) {
                            ForEach(items) { template in
                                Button(template.name) {
                                    editing = template.makeStyle()
                                }
                                .help(template.prompt)
                            }
                        }
                    }
                }
            } label: {
                Text("新建风格…")
            } primaryAction: {
                editing = WritingStyle(id: UUID(), name: "", prompt: "")
            }
            .fixedSize()
        }
    }

    private var runningApps: [RunningApp] {
        let existing = Set(styles.rules.map(\.bundleID))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> RunningApp? in
                guard let bundleID = app.bundleIdentifier,
                      bundleID != Bundle.main.bundleIdentifier,
                      !existing.contains(bundleID),
                      let name = app.localizedName
                else { return nil }
                let icon = (app.icon?.copy() as? NSImage) ?? NSImage()
                icon.size = NSSize(width: 16, height: 16)
                return RunningApp(bundleID: bundleID, name: name, icon: icon)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func addRule(bundleID: String, name: String) {
        guard styles.rules.allSatisfy({ $0.bundleID != bundleID }) else { return }
        styles.setRule(bundleID: bundleID, name: name, style: settings.style)
    }
}

struct RunningApp: Identifiable {
    let bundleID: String
    let name: String
    let icon: NSImage

    var id: String { bundleID }
}

extension View {
    func appEnvironment(settings: AppSettings, styles: StyleStore, rewriter: Rewriter) -> some View {
        environmentObject(settings)
            .environmentObject(styles)
            .environmentObject(rewriter)
    }
}

struct StyleRow: View {
    let style: WritingStyle
    let isDefault: Bool
    let edit: () -> Void
    @EnvironmentObject private var styles: StyleStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                if isDefault {
                    Text("默认")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("编辑…", action: edit)
            }
        } label: {
            Text(style.name)
            Text(style.prompt)
                .lineLimit(1)
        }
        .contentShape(.rect)
        .onTapGesture(count: 2, perform: edit)
        .contextMenu {
            Button("编辑…", action: edit)
            Button("设为默认风格") {
                settings.style = .custom(style.id)
            }
            .disabled(isDefault)
            Divider()
            Button("删除", role: .destructive) {
                styles.delete(style.id)
            }
        }
    }
}

struct AppRuleRow: View {
    let rule: AppRule
    @EnvironmentObject private var styles: StyleStore
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: Icons.app(rule.bundleID, name: rule.name))
                .resizable()
                .frame(width: 20, height: 20)
            Text(rule.name)
                .lineLimit(1)
            Spacer(minLength: 12)
            Picker("风格", selection: Binding(
                get: { rule.style },
                set: { styles.setRule(bundleID: rule.bundleID, name: rule.name, style: $0) }
            )) {
                styleOptions(styles.styles)
            }
            .labelsHidden()
            .fixedSize()
            Button("移除", systemImage: "minus.circle.fill") {
                styles.removeRule(rule.bundleID)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .opacity(hovering ? 1 : 0)
            .help("移除")
        }
        .contentShape(.rect)
        .onHover { value in
            withAnimation(.easeOut(duration: 0.15)) {
                hovering = value
            }
        }
        .contextMenu {
            Button("移除", role: .destructive) {
                styles.removeRule(rule.bundleID)
            }
        }
    }
}

struct StyleEditor: View {
    let isNew: Bool
    @EnvironmentObject private var styles: StyleStore
    @EnvironmentObject private var rewriter: Rewriter
    @Environment(\.dismiss) private var dismiss
    @State private var draft: WritingStyle
    @State private var sample = "嗯，下周三之前把 PR review 完，然后呃我们周五发版，还有记得给设计组发一下新的图标"
    @State private var output = ""
    @State private var testError: String?
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?
    @State private var confirmingDelete = false

    init(style: WritingStyle, isNew: Bool) {
        self.isNew = isNew
        _draft = State(initialValue: style)
    }

    private var name: String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var prompt: String {
        draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("名称") {
                    TextField("名称", text: $draft.name, prompt: Text("比如：Markdown 待办"))
                        .labelsHidden()
                }
                Section {
                    TextField("要求", text: $draft.prompt, prompt: Text("说清你想要的格式和语气"), axis: .vertical)
                        .lineLimit(4...8)
                        .labelsHidden()
                } header: {
                    Text("要求")
                } footer: {
                    Text("像跟同事交代一样写，比如「整理成 Markdown 待办，每条以动词开头」。")
                        .formFooter()
                }
                Section("试一试") {
                    TextField("示例", text: $sample, axis: .vertical)
                        .lineLimit(2...4)
                        .labelsHidden()
                    HStack(spacing: 8) {
                        testStatus
                        Spacer(minLength: 12)
                        Button(testing ? "停止" : "改写示例") {
                            testing ? stopTest() : runTest()
                        }
                        .disabled(!testing && (rewriter.readiness != .ready || prompt.isEmpty || sample.isEmpty))
                    }
                    if !output.isEmpty {
                        ScrollView {
                            Text(output)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 180)
                        .environment(\.isScrollEnabled, true)
                        .transition(.blurReplace)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .animation(Motion.soft, value: output.isEmpty)
            Divider()
            HStack(spacing: 10) {
                if !isNew {
                    Button("删除…", role: .destructive) {
                        confirmingDelete = true
                    }
                }
                Spacer()
                Button("取消", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(isNew ? "添加" : "存储") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || prompt.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .frame(width: 500)
        .onDisappear {
            testTask?.cancel()
        }
        .confirmationDialog("删除风格「\(name)」？", isPresented: $confirmingDelete) {
            Button("删除", role: .destructive) {
                styles.delete(draft.id)
                dismiss()
            }
        } message: {
            Text("用到它的 App 规则会一起移除。")
        }
    }

    @ViewBuilder
    private var testStatus: some View {
        if testing, output.isEmpty {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("正在改写…")
                    .foregroundStyle(.secondary)
            }
        } else if let testError {
            Text(testError)
                .foregroundStyle(.red)
                .lineLimit(3)
        } else if rewriter.readiness != .ready {
            Text(rewriter.readinessMessage)
                .foregroundStyle(.secondary)
        } else if output.isEmpty {
            Text("看看上面这段话会被改成什么样")
                .foregroundStyle(.secondary)
        } else {
            Text(testing ? "正在改写…" : "改写结果")
                .foregroundStyle(.secondary)
        }
    }

    private func runTest() {
        testTask?.cancel()
        output = ""
        testError = nil
        testing = true
        let instruction = prompt
        let text = sample
        testTask = Task {
            do {
                output = try await rewriter.rewrite(text, instruction: instruction) { partial in
                    output = partial
                }
            } catch is CancellationError {
            } catch {
                testError = error.localizedDescription
            }
            testing = false
        }
    }

    private func stopTest() {
        testTask?.cancel()
        testTask = nil
        testing = false
    }

    private func save() {
        var style = draft
        style.name = name
        style.prompt = prompt
        styles.save(style)
        dismiss()
    }
}

struct RewriteEngineSection: View {
    private enum Check: Equatable {
        case idle
        case running
        case passed(String)
        case failed(String)
    }

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: RewriteModels
    @EnvironmentObject private var rewriter: Rewriter
    @State private var removing: RewriteModelItem?
    @State private var check = Check.idle

    var body: some View {
        Section {
            Picker("改写方式", selection: $settings.rewriteProvider) {
                ForEach(RewriteProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            }
            .pickerStyle(.segmented)
            if settings.rewriteProvider == .local {
                if !models.importable.isEmpty {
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
                        Text("发现 Chime 已下载的改写模型")
                        Text("不用再下载")
                    }
                }
                ForEach(RewriteModelItem.allCases.reversed()) { item in
                    RewriteModelRow(item: item) {
                        removing = item
                    }
                }
            } else {
                TextField("接口地址", text: $settings.remoteBaseURL, prompt: Text("https://api.openai.com/v1"))
                TextField("模型", text: $settings.remoteModel, prompt: Text("gpt-4o-mini"))
                SecureField("API Key", text: $rewriter.apiKey, prompt: Text("本机服务可以不填"))
                LabeledContent {
                    Button("测试") {
                        runCheck()
                    }
                    .disabled(check == .running || rewriter.readiness != .ready)
                } label: {
                    Text("测试连接")
                    checkText
                }
            }
        } header: {
            Text("改写模型")
        } footer: {
            Text(footer)
                .formFooter()
        }
        .onAppear {
            models.refresh()
        }
        .onChange(of: settings.rewriteProvider) {
            check = .idle
        }
        .confirmationDialog(
            "删除「\(removing?.title ?? "")」？",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { item in
            Button("删除", role: .destructive) {
                models.remove(item)
            }
        } message: { _ in
            Text("模型文件会从这台 Mac 上移除，之后需要重新下载才能用自定义风格。")
        }
    }

    private var footer: String {
        switch settings.rewriteProvider {
        case .local:
            "自定义风格用它改写文字，同样只在这台 Mac 上运行。"
        case .remote:
            "用自定义风格时，转写的文字会发到这个接口。连接本机的 Ollama（http://localhost:11434/v1）或 LM Studio 时，文字不会离开这台 Mac。"
        }
    }

    @ViewBuilder
    private var checkText: some View {
        switch check {
        case .idle:
            Text(rewriter.readiness == .ready ? "发一小段文字试试接口能不能用" : rewriter.readinessMessage)
        case .running:
            Text("正在连接…")
        case let .passed(detail):
            Text(detail)
                .foregroundStyle(.green)
        case let .failed(message):
            Text(message)
                .foregroundStyle(.red)
        }
    }

    private func runCheck() {
        check = .running
        let start = Date()
        Task {
            do {
                let output = try await rewriter.rewrite("嗯，这是一条测试。", instruction: "去掉口头语，原样输出。") { _ in }
                let seconds = String(format: "%.1f", Date().timeIntervalSince(start))
                check = output.isEmpty ? .failed("接口没有返回文字") : .passed("连接正常，用时 \(seconds) 秒")
            } catch {
                check = .failed(error.localizedDescription)
            }
        }
    }
}

struct RewriteModelRow: View {
    let item: RewriteModelItem
    let remove: () -> Void
    @EnvironmentObject private var models: RewriteModels
    @EnvironmentObject private var settings: AppSettings

    private var installed: Bool {
        models.installed.contains(item)
    }

    private var state: String {
        if let download = models.downloads[item] {
            return "download-\(download.stage)"
        }
        if installed {
            return models.activeItem == item ? "active" : "installed"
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
            Text(item.title)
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
                if models.activeItem == item {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                        Text("使用中")
                            .foregroundStyle(.secondary)
                    }
                    .transition(.blurReplace)
                } else {
                    Button("使用") {
                        models.select(item)
                    }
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
