import AppKit
import SwiftUI

@main
struct LentoPrototypeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Lento", id: "main") {
            MainView()
                .environment(delegate.store)
                .environment(delegate.dictation)
        }
        .defaultWindowPlacement { _, context in
            let screen = context.defaultDisplay.visibleRect
            let size = CGSize(width: 860, height: 580)
            let start = max(screen.minX + 20, screen.midX - 712)
            return WindowPlacement(CGPoint(x: start, y: screen.midY - size.height / 2 - 20), size: size)
        }
        .commands {
            PrototypeCommands(store: delegate.store, dictation: delegate.dictation)
        }

        Window("试写", id: "draft") {
            DraftView()
                .environment(delegate.store)
                .environment(delegate.dictation)
        }
        .defaultWindowPlacement { _, context in
            let screen = context.defaultDisplay.visibleRect
            let size = CGSize(width: 540, height: 420)
            let start = max(screen.minX + 20, screen.midX - 712)
            let x = min(start + 884, screen.maxX - size.width - 20)
            return WindowPlacement(CGPoint(x: x, y: screen.midY - size.height / 2 + 40), size: size)
        }

        Settings {
            SettingsView()
                .environment(delegate.store)
                .environment(delegate.dictation)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store: Store
    let dictation: Dictation
    private var status: StatusItemController?
    private var hud: HUDController?
    private var hotkey: LocalHotkey?

    override init() {
        let store = Store()
        self.store = store
        dictation = Dictation(store: store)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = StatusItemController(store: store, dictation: dictation)
        self.status = status
        hud = HUDController(dictation: dictation, status: status)
        hotkey = LocalHotkey(dictation: dictation)
        let dictation = self.dictation
        store.demo = { dictation.demo() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

struct PrototypeCommands: Commands {
    let store: Store
    let dictation: Dictation
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开试写文稿") {
                openWindow(id: "draft")
            }
            .keyboardShortcut("n")
        }
        CommandMenu("原型") {
            Picker("听写浮窗", selection: Binding(get: { store.hudStyle }, set: { store.hudStyle = $0 })) {
                ForEach(HUDStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            Picker("主窗口", selection: Binding(get: { store.shellStyle }, set: { store.shellStyle = $0 })) {
                ForEach(ShellStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            Divider()
            Button("演示一次听写") {
                dictation.demo()
            }
            .keyboardShortcut("d")
            Toggle("慢放 4 倍", isOn: Binding(get: { store.slowMotion }, set: { store.slowMotion = $0 }))
                .keyboardShortcut("d", modifiers: [.command, .shift])
        }
    }
}
