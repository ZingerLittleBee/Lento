import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct HistoryPage: View {
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var settings: AppSettings
    @State private var query = ""

    private struct DayGroup: Identifiable {
        let id: Date
        let title: String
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

    private var groups: [DayGroup] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { day in
            DayGroup(id: day, title: Self.title(for: day), entries: grouped[day] ?? [])
        }
    }

    var body: some View {
        Page(title: "记录", subtitle: subtitle) {
            HStack(spacing: 8) {
                SearchField(text: $query, placeholder: "搜索记录")
                Button("导出…") {
                    export()
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(filtered.isEmpty)
            }
        } content: {
            if history.entries.isEmpty {
                EmptyState(
                    symbol: "waveform",
                    title: "还没有听写记录",
                    message: settings.saveHistory
                        ? "按住 \(settings.triggerKey.shortLabel) 说一句话，松开后文字会出现在光标处，也会留在这里。"
                        : "保存记录已关闭，可以在「通用」里重新打开。"
                )
            } else if filtered.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "没有找到「\(query)」", message: "换个词试试，或者清空搜索。")
            } else {
                VStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(groups) { group in
                                Text(group.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.secondary)
                                    .padding(.top, 14)
                                    .padding(.bottom, 4)
                                ForEach(group.entries) { entry in
                                    HistoryRow(entry: entry)
                                }
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.bottom, 16)
                    }
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 1)
                    HStack {
                        Image(systemName: "lock")
                            .font(.system(size: 11))
                        Text("记录只保存在这台 Mac 上。")
                            .font(.system(size: 11.5))
                        Spacer()
                    }
                    .foregroundStyle(Theme.tertiary)
                    .padding(.horizontal, 28)
                    .frame(height: 36)
                }
            }
        }
    }

    private var subtitle: String {
        history.entries.isEmpty ? "说过的话都在这里，随时找回" : "共 \(history.entries.count) 条"
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "Lento 听写记录.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? history.exportMarkdown(filtered).write(to: url, atomically: true, encoding: .utf8)
    }

    private static func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) {
            return "今天"
        }
        if calendar.isDateInYesterday(day) {
            return "昨天"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = calendar.isDate(day, equalTo: Date(), toGranularity: .year) ? "M月d日 EEEE" : "yyyy年M月d日"
        return formatter.string(from: day)
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry

    @EnvironmentObject private var history: HistoryStore
    @State private var hovering = false
    @State private var showRaw = false
    @State private var copied = false

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(Self.timeFormatter.string(from: entry.date))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.tertiary)
                .frame(width: 40, alignment: .leading)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.text)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showRaw, let raw = entry.rawText {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("原始识别")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                        Text(raw)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.secondary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                HStack(spacing: 4) {
                    Text(meta)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.tertiary)
                    Spacer(minLength: 8)
                    if hovering || showRaw {
                        Button(copied ? "已复制" : "复制") {
                            TextInserter.copy(entry.text)
                            copied = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.2))
                                copied = false
                            }
                        }
                        .buttonStyle(QuietButtonStyle())
                        if entry.rawText != nil {
                            Button(showRaw ? "收起原始识别" : "查看原始识别") {
                                showRaw.toggle()
                            }
                            .buttonStyle(QuietButtonStyle())
                        }
                        Button("删除") {
                            history.delete(entry)
                        }
                        .buttonStyle(QuietButtonStyle(color: Theme.danger))
                    }
                }
                .frame(height: 26)
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var meta: String {
        let duration = Formatters.spokenDuration(entry.duration)
        guard let app = entry.appName, !app.isEmpty else { return duration }
        return "\(app) · \(duration)"
    }
}
