import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct HistoryPage: View {
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: Navigation
    @State private var query = ""
    @State private var selection: Set<HistoryEntry.ID> = []

    private struct Day: Identifiable {
        let id: Date
        let entries: [HistoryEntry]
    }

    private var filtered: [HistoryEntry] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return history.entries }
        return history.entries.filter { entry in
            entry.text.localizedCaseInsensitiveContains(needle)
                || (entry.appName?.localizedCaseInsensitiveContains(needle) ?? false)
        }
    }

    private var days: [Day] {
        let calendar = Calendar.current
        var order: [Date] = []
        var groups: [Date: [HistoryEntry]] = [:]
        for entry in filtered {
            let day = calendar.startOfDay(for: entry.date)
            if groups[day] == nil {
                order.append(day)
            }
            groups[day, default: []].append(entry)
        }
        return order.map { Day(id: $0, entries: groups[$0] ?? []) }
    }

    var body: some View {
        List(selection: $selection) {
            ForEach(days) { day in
                Section(DateText.section(for: day.id)) {
                    ForEach(day.entries) { entry in
                        HistoryRow(entry: entry, expanded: selection == [entry.id])
                    }
                }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: HistoryEntry.ID.self) { ids in
            if !ids.isEmpty {
                Button("拷贝") {
                    copy(ids)
                }
                if ids.count == 1, let entry = entries(ids).first, let raw = entry.rawText {
                    Button(entry.styleName == nil ? "拷贝原始识别" : "拷贝改写前的文字") {
                        TextInserter.copy(raw)
                    }
                }
                Divider()
                Button("删除", role: .destructive) {
                    delete(ids)
                }
            }
        } primaryAction: { ids in
            copy(ids)
        }
        .onDeleteCommand {
            delete(selection)
        }
        .onCopyCommand {
            let text = joined(selection)
            return text.isEmpty ? [] : [NSItemProvider(object: text as NSString)]
        }
        .overlay {
            emptyState
        }
        .animation(Motion.soft, value: history.entries.isEmpty)
        .searchable(text: $query, prompt: "搜索记录")
        .toolbar {
            ToolbarItemGroup {
                Button("拷贝", systemImage: "doc.on.doc") {
                    copy(selection)
                }
                .disabled(selection.isEmpty)
                .help("拷贝选中的记录")
                Menu("导出", systemImage: "square.and.arrow.up") {
                    Button("导出为纯文本…") {
                        export(markdown: false)
                    }
                    Button("导出为 Markdown…") {
                        export(markdown: true)
                    }
                }
                .disabled(filtered.isEmpty)
                .help("导出记录")
            }
        }
        .navigationSubtitle(history.entries.isEmpty ? "" : "\(history.entries.count) 条")
    }

    @ViewBuilder
    private var emptyState: some View {
        if history.entries.isEmpty {
            if settings.saveHistory {
                ContentUnavailableView(
                    "还没有记录",
                    systemImage: "waveform",
                    description: Text("按住 \(settings.triggerKey.shortLabel) 说话，说过的话会出现在这里")
                )
            } else {
                ContentUnavailableView {
                    Label("没有保存记录", systemImage: "clock.badge.xmark")
                } description: {
                    Text("保存听写记录已在设置里关闭")
                } actions: {
                    Button("打开设置") {
                        navigation.openSettings?(.general)
                    }
                }
            }
        } else if filtered.isEmpty {
            ContentUnavailableView.search(text: query)
        }
    }

    private func entries(_ ids: Set<HistoryEntry.ID>) -> [HistoryEntry] {
        history.entries.filter { ids.contains($0.id) }
    }

    private func joined(_ ids: Set<HistoryEntry.ID>) -> String {
        entries(ids).map(\.text).joined(separator: "\n\n")
    }

    private func copy(_ ids: Set<HistoryEntry.ID>) {
        let text = joined(ids)
        guard !text.isEmpty else { return }
        TextInserter.copy(text)
    }

    private func delete(_ ids: Set<HistoryEntry.ID>) {
        guard !ids.isEmpty else { return }
        withAnimation(Motion.soft) {
            history.delete(ids)
        }
        selection.subtract(ids)
    }

    private func export(markdown: Bool) {
        let panel = NSSavePanel()
        let type = markdown ? UTType(filenameExtension: "md") ?? .plainText : .plainText
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = markdown ? "Lento 听写记录.md" : "Lento 听写记录.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? history.export(filtered, markdown: markdown).write(to: url, atomically: true, encoding: .utf8)
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry
    let expanded: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: Icons.app(entry.bundleID, name: entry.appName))
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.text)
                    .lineLimit(expanded ? nil : 2)
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Text(DateText.time.string(from: entry.date))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .padding(.vertical, 5)
    }

    private var meta: String {
        [entry.appName, entry.styleName, Formatters.spokenDuration(entry.duration)]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " · ")
    }
}

@MainActor
enum DateText {
    static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    private static let fullDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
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
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            return day.string(from: date)
        }
        return fullDay.string(from: date)
    }
}
