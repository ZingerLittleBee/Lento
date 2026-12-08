import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum MainSection: String, CaseIterable, Identifiable {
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

    var symbol: String {
        switch self {
        case .history: "clock"
        case .transcribe: "waveform"
        case .vocabulary: "character.book.closed"
        }
    }
}

@MainActor
final class Navigation: ObservableObject {
    @Published var section: MainSection = .history
    @Published var importRequested = false
    @Published var detailTitle: String?
    var openSettings: ((SettingsTab) -> Void)?
}

@MainActor
final class AppContext {
    let settings: AppSettings
    let history: HistoryStore
    let vocabulary: VocabularyStore
    let navigation: Navigation
    let models: ModelManager
    let styles: StyleStore
    let rewriteModels: RewriteModels
    let rewriter: Rewriter
    let voiceEngine: SharedVoiceEngine
    let updates: UpdateController
    let dictation: DictationController
    let transcriber: FileTranscriber
    let api: LocalAPIServer

    init() {
        settings = AppSettings()
        history = HistoryStore()
        vocabulary = VocabularyStore()
        navigation = Navigation()
        models = ModelManager(settings: settings)
        styles = StyleStore(settings: settings)
        rewriteModels = RewriteModels(settings: settings)
        rewriter = Rewriter(settings: settings, models: rewriteModels)
        voiceEngine = SharedVoiceEngine()
        updates = UpdateController()
        dictation = DictationController(
            settings: settings,
            models: models,
            history: history,
            vocabulary: vocabulary,
            styles: styles,
            rewriter: rewriter,
            engine: voiceEngine
        )
        transcriber = FileTranscriber(
            settings: settings,
            models: models,
            vocabulary: vocabulary,
            rewriter: rewriter,
            engine: voiceEngine
        )
        api = LocalAPIServer(
            settings: settings,
            models: models,
            vocabulary: vocabulary,
            engine: voiceEngine
        )
    }
}

extension View {
    func appContext(_ context: AppContext) -> some View {
        environmentObject(context.settings)
            .environmentObject(context.history)
            .environmentObject(context.vocabulary)
            .environmentObject(context.navigation)
            .environmentObject(context.models)
            .environmentObject(context.styles)
            .environmentObject(context.rewriteModels)
            .environmentObject(context.rewriter)
            .environmentObject(context.updates)
            .environmentObject(context.dictation)
            .environmentObject(context.transcriber)
            .environmentObject(context.api)
    }
}

@MainActor
final class MainWindowController {
    private let context: AppContext
    private var window: NSWindow?
    private var titleUpdates: AnyCancellable?

    init(context: AppContext) {
        self.context = context
    }

    func show(_ section: MainSection? = nil) {
        if let section {
            context.navigation.section = section
        }
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let controller = NSHostingController(rootView: MainView().appContext(context))
        controller.sceneBridgingOptions = .all
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 880, height: 600))
        window.center()
        window.setFrameAutosaveName("LentoMainWindow")
        titleUpdates = context.navigation.$section
            .combineLatest(context.navigation.$detailTitle)
            .sink { [weak window] section, detail in
                window?.title = detail ?? section.title
            }
        return window
    }
}

struct MainView: View {
    @EnvironmentObject private var navigation: Navigation

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<MainSection?>(
                get: { navigation.section },
                set: { section in
                    if let section {
                        navigation.section = section
                    }
                }
            )) {
                ForEach(MainSection.allCases) { section in
                    Label(section.title, systemImage: section.symbol)
                        .tag(section)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                EngineStatus()
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
            }
        } detail: {
            switch navigation.section {
            case .history:
                HistoryPage()
            case .transcribe:
                TranscribePage()
            case .vocabulary:
                VocabularyPage()
            }
        }
        .frame(minWidth: 720, minHeight: 460)
    }
}

struct EngineStatus: View {
    @EnvironmentObject private var models: ModelManager
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var navigation: Navigation

    private var downloading: Bool {
        models.downloads.keys.contains { $0.tier != nil } || models.importing
    }

    var body: some View {
        Button {
            navigation.openSettings?(.model)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.caption.weight(.medium))
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("打开模型设置")
    }

    private var title: String {
        if let tier = models.activeTier {
            return "\(tier.title) 已就绪"
        }
        return downloading ? "正在准备模型" : "还没有语音模型"
    }

    private var subtitle: String {
        if models.activeTier != nil {
            return "按住 \(settings.triggerKey.shortLabel) 说话"
        }
        return downloading ? "完成后就能开始说" : "点这里下载"
    }

    private var dotColor: Color {
        if models.activeTier != nil {
            return .green
        }
        return downloading ? .orange : .secondary
    }
}

@MainActor
enum Icons {
    private static var apps: [String: NSImage] = [:]

    static func app(_ bundleID: String?, name: String? = nil) -> NSImage {
        let key = bundleID ?? name ?? ""
        if let cached = apps[key] {
            return cached
        }
        let image = locate(bundleID: bundleID, name: name).map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .applicationBundle)
        apps[key] = image
        return image
    }

    private static func locate(bundleID: String?, name: String?) -> URL? {
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url
        }
        guard let name, !name.isEmpty else { return nil }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }),
           let url = running.bundleURL {
            return url
        }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        return folders
            .map { URL(fileURLWithPath: $0).appendingPathComponent("\(name).app") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func file(_ path: String) -> NSImage {
        if FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.icon(forFile: path)
        }
        let type = UTType(filenameExtension: (path as NSString).pathExtension) ?? .audio
        return NSWorkspace.shared.icon(for: type)
    }
}
