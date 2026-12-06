import AppKit
import SwiftUI

enum MainSection: String, CaseIterable, Identifiable {
    case history
    case transcribe
    case vocabulary
    case dictation
    case model
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .history: "记录"
        case .transcribe: "文件转写"
        case .vocabulary: "词库"
        case .dictation: "听写"
        case .model: "模型"
        case .general: "通用"
        }
    }

    var symbol: String {
        switch self {
        case .history: "clock"
        case .transcribe: "doc.text"
        case .vocabulary: "character.book.closed"
        case .dictation: "mic"
        case .model: "cpu"
        case .general: "gearshape"
        }
    }

    static let primary: [MainSection] = [.history, .transcribe, .vocabulary]
    static let settings: [MainSection] = [.dictation, .model, .general]
}

@MainActor
final class Navigation: ObservableObject {
    @Published var section: MainSection = .history
}

@MainActor
final class AppContext {
    let settings: AppSettings
    let history: HistoryStore
    let vocabulary: VocabularyStore
    let navigation: Navigation
    let models: ModelManager
    let dictation: DictationController
    let transcriber: FileTranscriber

    init() {
        settings = AppSettings()
        history = HistoryStore()
        vocabulary = VocabularyStore()
        navigation = Navigation()
        models = ModelManager(settings: settings)
        dictation = DictationController(settings: settings, models: models, history: history, vocabulary: vocabulary)
        transcriber = FileTranscriber(settings: settings, models: models, vocabulary: vocabulary)
    }
}

extension View {
    func appContext(_ context: AppContext) -> some View {
        environmentObject(context.settings)
            .environmentObject(context.history)
            .environmentObject(context.vocabulary)
            .environmentObject(context.navigation)
            .environmentObject(context.models)
            .environmentObject(context.dictation)
            .environmentObject(context.transcriber)
    }
}

@MainActor
final class MainWindowController {
    private let context: AppContext
    private var window: NSWindow?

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
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Lento"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 580)
        window.contentView = NSHostingView(rootView: MainView().appContext(context))
        window.center()
        window.setFrameAutosaveName("LentoMainWindow")
        return window
    }
}

struct MainView: View {
    @EnvironmentObject private var navigation: Navigation

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: 212)
                .padding(8)
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.surface)
        .ignoresSafeArea()
        .frame(minWidth: 900, minHeight: 580)
    }

    @ViewBuilder
    private var page: some View {
        switch navigation.section {
        case .history: HistoryPage()
        case .transcribe: TranscribePage()
        case .vocabulary: VocabularyPage()
        case .dictation: DictationSettingsPage()
        case .model: ModelSettingsPage()
        case .general: GeneralSettingsPage()
        }
    }
}

private struct Sidebar: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                AppGlyph(size: 22)
                Text("Lento")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }
            .padding(.leading, 8)
            .padding(.top, 40)
            .padding(.bottom, 14)

            ForEach(MainSection.primary) { section in
                SidebarItem(section: section)
            }

            Text("设置")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.tertiary)
                .padding(.leading, 10)
                .padding(.top, 18)
                .padding(.bottom, 4)

            ForEach(MainSection.settings) { section in
                SidebarItem(section: section)
            }

            Spacer(minLength: 12)
            StatusChip()
        }
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct SidebarItem: View {
    let section: MainSection

    @EnvironmentObject private var navigation: Navigation
    @State private var hovering = false

    private var selected: Bool {
        navigation.section == section
    }

    var body: some View {
        Button {
            navigation.section = section
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(selected ? Theme.accentText : Theme.secondary)
                Text(section.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.ink : Theme.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Theme.raised : (hovering ? Theme.raised.opacity(0.5) : Color.clear))
                    .shadow(color: .black.opacity(selected ? 0.06 : 0), radius: 1.5, y: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct StatusChip: View {
    @EnvironmentObject private var models: ModelManager
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var dictation: DictationController
    @EnvironmentObject private var navigation: Navigation

    var body: some View {
        Button {
            if models.activeTier == nil {
                navigation.section = .model
            } else {
                dictation.toggleHandsFree()
            }
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(models.activeTier == nil ? "去下载模型" : "点一下开始免按听写")
    }

    private var dotColor: Color {
        if dictation.phase.isBusy {
            return Theme.accent
        }
        return models.activeTier == nil ? Theme.tertiary : Theme.success
    }

    private var headline: String {
        if dictation.phase.isCapturing {
            return "正在聆听"
        }
        if dictation.phase == .finishing {
            return "整理中"
        }
        return models.statusLine
    }

    private var hint: String {
        if dictation.phase.isCapturing {
            return dictation.locked ? "再按一次 \(settings.triggerKey.shortLabel) 完成" : "松开后插入文字"
        }
        if models.activeTier == nil {
            return "点这里去下载"
        }
        return "按住 \(settings.triggerKey.shortLabel) 说话"
    }
}

struct AppGlyph: View {
    var size: CGFloat = 22

    private static let bars: [CGFloat] = [0.34, 0.7, 1, 0.56, 0.3]

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(Color(hex: 0x17191C))
            .frame(width: size, height: size)
            .overlay(
                HStack(alignment: .center, spacing: size * 0.07) {
                    ForEach(Self.bars.indices, id: \.self) { index in
                        Capsule()
                            .fill(Theme.accent)
                            .frame(width: size * 0.085, height: size * 0.56 * Self.bars[index])
                    }
                }
            )
    }
}

struct SearchField: View {
    @Binding var text: String
    var placeholder = "搜索"

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 200, height: 30)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }
}
