import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var launched = false

    var body: some View {
        Group {
            switch store.shellStyle {
            case .sidebar:
                SidebarShell()
            case .compact:
                CompactShell()
            }
        }
        .onAppear {
            store.openWindowAction = openWindow
            store.openSettingsAction = openSettings
            guard !launched else { return }
            launched = true
            openWindow(id: "draft")
        }
    }
}

struct SidebarShell: View {
    @Environment(Store.self) private var store

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<Page?>(get: { store.page }, set: { if let page = $0 { store.page = page } })) {
                ForEach(Page.allCases) { page in
                    Label(page.title, systemImage: page.symbol)
                        .tag(page)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                EngineStatus()
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
            }
        } detail: {
            PageContent(page: store.page, titled: true)
        }
    }
}

struct CompactShell: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        PageContent(page: store.page, titled: false)
            .navigationTitle("Lento")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("页面", selection: $store.page) {
                        ForEach(Page.allCases) { page in
                            Text(page.shortTitle).tag(page)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
            }
    }
}

struct PageContent: View {
    let page: Page
    let titled: Bool

    var body: some View {
        switch page {
        case .history:
            HistoryPage(titled: titled)
        case .transcribe:
            TranscribePage(titled: titled)
        case .vocabulary:
            VocabularyPage(titled: titled)
        }
    }
}

struct PageTitle: ViewModifier {
    let title: String
    let subtitle: String
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
        } else {
            content
        }
    }
}

struct EngineStatus: View {
    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(.green)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text("Pro 1.7B 已就绪")
                    .font(.caption.weight(.medium))
                Text("按住右侧 ⌥ 说话")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

@MainActor
enum Formatters {
    static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    static func section(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return "今天"
        }
        if calendar.isDateInYesterday(date) {
            return "昨天"
        }
        return day.string(from: date)
    }
}

struct HistorySection: Identifiable {
    let id: String
    let entries: [Entry]
}

struct HistoryPage: View {
    let titled: Bool
    @Environment(Store.self) private var store
    @State private var query = ""
    @State private var selection: Set<Entry.ID> = []

    private var sections: [HistorySection] {
        var order: [String] = []
        var groups: [String: [Entry]] = [:]
        let matches = store.entries
            .filter { query.isEmpty || $0.text.localizedCaseInsensitiveContains(query) }
            .sorted { $0.date > $1.date }
        for entry in matches {
            let key = Formatters.section(for: entry.date)
            if groups[key] == nil {
                order.append(key)
            }
            groups[key, default: []].append(entry)
        }
        return order.map { HistorySection(id: $0, entries: groups[$0] ?? []) }
    }

    var body: some View {
        List(selection: $selection) {
            ForEach(sections) { section in
                Section(section.id) {
                    ForEach(section.entries) { entry in
                        HistoryRow(entry: entry)
                    }
                }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: Entry.ID.self) { ids in
            Button("拷贝", systemImage: "doc.on.doc") { copy(ids) }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) { delete(ids) }
        } primaryAction: { ids in
            copy(ids)
        }
        .onDeleteCommand {
            delete(selection)
        }
        .overlay {
            if sections.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("还没有记录", systemImage: "waveform", description: Text("按住右侧 ⌥ 说话，说过的话会出现在这里"))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .searchable(text: $query, prompt: "搜索记录")
        .toolbar {
            ToolbarItem {
                Button("拷贝", systemImage: "doc.on.doc") { copy(selection) }
                    .disabled(selection.isEmpty)
            }
            ToolbarItem {
                Menu("导出", systemImage: "square.and.arrow.up") {
                    Button("导出为纯文本…") {}
                    Button("导出为 Markdown…") {}
                }
            }
        }
        .modifier(PageTitle(title: "记录", subtitle: "\(store.entries.count) 条", enabled: titled))
    }

    private func copy(_ ids: Set<Entry.ID>) {
        let text = store.entries.filter { ids.contains($0.id) }.map(\.text).joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func delete(_ ids: Set<Entry.ID>) {
        withAnimation(Motion.soft) {
            store.entries.removeAll { ids.contains($0.id) }
        }
        selection.subtract(ids)
    }
}

struct HistoryRow: View {
    let entry: Entry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: Icons.app(entry.app.bundleID))
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.text)
                    .lineLimit(2)
                Text("\(entry.app.name) · \(entry.seconds) 秒")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Text(Formatters.time.string(from: entry.date))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .padding(.vertical, 5)
    }
}

struct TranscribePage: View {
    let titled: Bool
    @Environment(Store.self) private var store
    @State private var targeted = false
    @State private var importing = false

    private var running: [Job] { store.jobs.filter { !$0.isDone } }
    private var finished: [Job] { store.jobs.filter(\.isDone) }

    var body: some View {
        VStack(spacing: 0) {
            DropZone(targeted: targeted) {
                importing = true
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 8)
            List {
                if !running.isEmpty {
                    Section("进行中") {
                        ForEach(running) { job in
                            JobRow(job: job)
                        }
                    }
                }
                if !finished.isEmpty {
                    Section("已完成") {
                        ForEach(finished) { job in
                            JobRow(job: job)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        .dropDestination(for: URL.self) { urls, _ in
            store.addJobs(urls)
            return !urls.isEmpty
        } isTargeted: { value in
            withAnimation(Motion.soft) {
                targeted = value
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                store.addJobs(urls)
            }
        }
        .toolbar {
            ToolbarItem {
                Button("选择文件…", systemImage: "plus") {
                    importing = true
                }
            }
        }
        .modifier(PageTitle(title: "文件转写", subtitle: "全程在本机完成", enabled: titled))
    }
}

struct DropZone: View {
    let targeted: Bool
    let choose: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .symbolEffect(.bounce, value: targeted)
            Text("把音频或视频拖到这里")
                .font(.headline)
            HStack(spacing: 4) {
                Text("m4a、mp3、wav、mov 等格式都可以，或者")
                    .foregroundStyle(.secondary)
                Button("选择文件…", action: choose)
                    .buttonStyle(.link)
            }
            .font(.callout)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 138)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(targeted ? AnyShapeStyle(Color.accentColor.opacity(0.08)) : AnyShapeStyle(.fill.quinary))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [6, 4]))
        }
        .scaleEffect(targeted ? 1.01 : 1)
    }
}

struct JobRow: View {
    let job: Job

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: Icons.file(job.name))
                .resizable()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.name)
                    .lineLimit(1)
                if job.isDone {
                    Text("\(job.minutes) 分钟 · \(job.characters.formatted()) 字")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView(value: job.progress)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                    Text("已转写 \(Int(job.progress * 100))% · 剩余约 \(max(1, Int(Double(job.minutes) * (1 - job.progress) / 3))) 分钟")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            Spacer(minLength: 12)
            if job.isDone {
                Button("拷贝全文") {}
                    .controlSize(.small)
            } else {
                Button("停止", systemImage: "xmark.circle.fill") {}
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct VocabularyPage: View {
    let titled: Bool
    @Environment(Store.self) private var store
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("添加词条", text: $draft, prompt: Text("输入人名、产品名或行话，按回车添加"))
                    .labelsHidden()
                    .focused($focused)
                    .onSubmit(add)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("识别成「把会议纪要发给陈子萱，再同步到 github 上」")
                    Text("会写成「把会议纪要发给\(Text("陈梓萱").fontWeight(.semibold))，再同步到 \(Text("GitHub").fontWeight(.semibold)) 上」")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Section {
                ForEach(store.vocabulary, id: \.self) { term in
                    TermRow(term: term) {
                        remove(term)
                    }
                }
            } header: {
                Text("\(store.vocabulary.count) 个词条")
            } footer: {
                Text("读音相同的中文会改成词库里的写法，英文会统一成词库里的大小写。词库只在本机使用。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                Button("添加词条", systemImage: "plus") {
                    focused = true
                }
            }
        }
        .modifier(PageTitle(title: "词库", subtitle: "让人名和术语按你的写法出现", enabled: titled))
    }

    private func add() {
        let term = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !store.vocabulary.contains(term) else { return }
        withAnimation(Motion.soft) {
            store.vocabulary.insert(term, at: 0)
        }
        draft = ""
    }

    private func remove(_ term: String) {
        withAnimation(Motion.soft) {
            store.vocabulary.removeAll { $0 == term }
        }
    }
}

struct TermRow: View {
    let term: String
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack {
            Text(term)
            Spacer()
            Button("删除", systemImage: "minus.circle.fill", action: remove)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .opacity(hovering ? 1 : 0)
        }
        .contentShape(.rect)
        .onHover { value in
            withAnimation(.easeOut(duration: 0.15)) {
                hovering = value
            }
        }
        .contextMenu {
            Button("删除", systemImage: "trash", role: .destructive, action: remove)
        }
    }
}
