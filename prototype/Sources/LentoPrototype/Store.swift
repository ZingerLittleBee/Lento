import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum HUDStyle: String, CaseIterable, Identifiable {
    case capsule
    case caret
    case menuBar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .capsule: "屏幕底部"
        case .caret: "文字光标旁"
        case .menuBar: "菜单栏下方"
        }
    }
}

enum ShellStyle: String, CaseIterable, Identifiable {
    case sidebar
    case compact

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sidebar: "侧边栏"
        case .compact: "紧凑"
        }
    }
}

enum OutputStyle: String, CaseIterable, Identifiable {
    case raw
    case light
    case polish

    var id: String { rawValue }

    var title: String {
        switch self {
        case .raw: "原样"
        case .light: "轻度整理"
        case .polish: "书面润色"
        }
    }

    var example: String {
        switch self {
        case .raw: "嗯，下周三之前把 PR review 完，然后呃我们周五发版"
        case .light: "下周三之前把 PR review 完，然后我们周五发版。"
        case .polish: "下周三前完成 PR review，周五发版。"
        }
    }
}

enum Page: String, CaseIterable, Identifiable, Hashable {
    case history
    case transcribe
    case vocabulary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .history: "记录"
        case .transcribe: "文件转写"
        case .vocabulary: "词库"
        }
    }

    var shortTitle: String {
        switch self {
        case .history: "记录"
        case .transcribe: "转写"
        case .vocabulary: "词库"
        }
    }

    var symbol: String {
        switch self {
        case .history: "clock"
        case .transcribe: "waveform"
        case .vocabulary: "character.book.closed"
        }
    }
}

enum SettingsTab: String, Hashable {
    case general
    case dictation
    case output
    case model
}

enum ModelState: Equatable {
    case available
    case downloading(Double)
    case installed
}

struct SourceApp: Hashable {
    let name: String
    let bundleID: String
}

struct Entry: Identifiable, Hashable {
    let id = UUID()
    var text: String
    var date: Date
    var app: SourceApp
    var seconds: Int
}

struct Job: Identifiable, Hashable {
    let id = UUID()
    var name: String
    var minutes: Int
    var progress: Double
    var characters: Int

    var isDone: Bool { progress >= 1 }
}

@MainActor
@Observable
final class Store {
    var hudStyle: HUDStyle {
        didSet { UserDefaults.standard.set(hudStyle.rawValue, forKey: "hudStyle") }
    }

    var shellStyle: ShellStyle {
        didSet { UserDefaults.standard.set(shellStyle.rawValue, forKey: "shellStyle") }
    }

    var slowMotion = false {
        didSet { Motion.slow = slowMotion }
    }

    var page: Page = .history
    var settingsTab: SettingsTab = .dictation
    var entries: [Entry]
    var vocabulary = ["Lento", "林屿", "陈梓萱", "Kubernetes", "指数退避", "SwiftUI", "灰度发布", "OKR", "GitHub"]
    var jobs: [Job]

    var outputStyle: OutputStyle = .light
    var livePreview = true
    var doubleTapLock = true
    var autoSpace = true
    var restoreClipboard = true
    var trigger = "右侧 Option ⌥"
    var destination = "插入到光标处"
    var inputDevice = "MacBook Pro 麦克风"

    var launchAtLogin = true
    var showDockIcon = false
    var sounds = false
    var keepHistory = true
    var cleanup = "30 天后"

    var activeModel = "pro"
    var standardModel: ModelState = .available
    var releaseAfter = 10

    var openWindowAction: OpenWindowAction?
    var openSettingsAction: OpenSettingsAction?
    var demo: (() -> Void)?

    private var jobTicker: Task<Void, Never>?

    init() {
        let defaults = UserDefaults.standard
        hudStyle = HUDStyle(rawValue: defaults.string(forKey: "hudStyle") ?? "") ?? .capsule
        shellStyle = ShellStyle(rawValue: defaults.string(forKey: "shellStyle") ?? "") ?? .sidebar
        entries = Self.sampleEntries()
        jobs = [
            Job(name: "产品评审会议.m4a", minutes: 42, progress: 0.36, characters: 0),
            Job(name: "用户访谈-03.mp3", minutes: 18, progress: 1, characters: 4120),
            Job(name: "播客第 12 期.mp3", minutes: 57, progress: 1, characters: 13_480)
        ]
        startJobTicker()
    }

    func open(_ id: String) {
        NSApp.activate()
        openWindowAction?(id: id)
    }

    func openSettings(tab: SettingsTab? = nil) {
        if let tab {
            settingsTab = tab
        }
        NSApp.activate()
        openSettingsAction?()
    }

    func addJobs(_ urls: [URL]) {
        withAnimation(Motion.soft) {
            for url in urls {
                jobs.insert(Job(name: url.lastPathComponent, minutes: Int.random(in: 6...40), progress: 0.02, characters: 0), at: 0)
            }
        }
    }

    func downloadStandardModel() {
        guard standardModel == .available else { return }
        withAnimation(Motion.soft) { standardModel = .downloading(0) }
        Task { @MainActor [weak self] in
            var progress = 0.0
            while progress < 1 {
                try? await Task.sleep(for: .milliseconds(80))
                progress = min(1, progress + Double.random(in: 0.012...0.03))
                guard let self else { return }
                withAnimation(.linear(duration: 0.08)) { self.standardModel = .downloading(progress) }
            }
            try? await Task.sleep(for: .milliseconds(240))
            guard let self else { return }
            withAnimation(Motion.soft) { self.standardModel = .installed }
        }
    }

    private func startJobTicker() {
        jobTicker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(600))
                guard let self else { return }
                for index in self.jobs.indices where !self.jobs[index].isDone {
                    let next = min(1, self.jobs[index].progress + Double.random(in: 0.002...0.006))
                    withAnimation(next >= 1 ? Motion.soft : .linear(duration: 0.6)) {
                        self.jobs[index].progress = next
                        if next >= 1 {
                            self.jobs[index].characters = self.jobs[index].minutes * 230
                        }
                    }
                }
            }
        }
    }

    private static func sampleEntries() -> [Entry] {
        let calendar = Calendar.current
        let now = Date()
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int, _ hour: Int, _ minute: Int) -> Date {
            let base = calendar.date(byAdding: .day, value: offset, to: today) ?? today
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base) ?? base
        }
        let notes = SourceApp(name: "备忘录", bundleID: "com.apple.Notes")
        let terminal = SourceApp(name: "终端", bundleID: "com.apple.Terminal")
        let mail = SourceApp(name: "邮件", bundleID: "com.apple.mail")
        let reminders = SourceApp(name: "提醒事项", bundleID: "com.apple.reminders")
        let textEdit = SourceApp(name: "文本编辑", bundleID: "com.apple.TextEdit")
        let messages = SourceApp(name: "信息", bundleID: "com.apple.MobileSMS")
        return [
            Entry(text: "明天上午十点和设计组过一下新版 onboarding，记得带上用户访谈的结论。", date: now.addingTimeInterval(-180), app: notes, seconds: 6),
            Entry(text: "这个接口的超时先调到三十秒，重试用指数退避，上线后观察一天再说。", date: now.addingTimeInterval(-4 * 3600 - 1200), app: terminal, seconds: 7),
            Entry(text: "收到，我下午把合同的修改意见整理好发你。", date: now.addingTimeInterval(-6 * 3600 - 2400), app: mail, seconds: 4),
            Entry(text: "记一下：周六去取相机，顺便问一下镜头的保修。", date: day(-1, 22, 47), app: reminders, seconds: 5),
            Entry(text: "第三季度的复盘我想分成三块讲：增长、留存，还有这次改版踩过的坑。", date: day(-1, 16, 15), app: textEdit, seconds: 9),
            Entry(text: "帮我约一下周四下午的会议室，一个小时就够。", date: day(-1, 10, 3), app: messages, seconds: 4),
            Entry(text: "灰度发布先开百分之五，没问题的话周三扩到一半。", date: day(-3, 14, 20), app: terminal, seconds: 5),
            Entry(text: "林屿，周报里的 OKR 进度麻烦再核一下数字。", date: day(-3, 9, 41), app: messages, seconds: 4)
        ].filter { $0.date <= now }
    }
}

@MainActor
enum Icons {
    private static var cache: [String: NSImage] = [:]

    static func app(_ bundleID: String) -> NSImage {
        if let image = cache[bundleID] {
            return image
        }
        let image: NSImage
        if bundleID == Bundle.main.bundleIdentifier {
            image = NSApp.applicationIconImage
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSWorkspace.shared.icon(for: .application)
        }
        cache[bundleID] = image
        return image
    }

    static func file(_ name: String) -> NSImage {
        let ext = (name as NSString).pathExtension
        let type = UTType(filenameExtension: ext) ?? .audio
        return NSWorkspace.shared.icon(for: type)
    }
}
