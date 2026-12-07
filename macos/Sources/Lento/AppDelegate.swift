import AppKit
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let context: AppContext
    private let hud: HUDController
    private let mainWindow: MainWindowController
    private let settingsWindow: SettingsWindowController
    private let onboarding: OnboardingWindowController
    private let hotkey = HotkeyMonitor()
    private var statusItem: StatusItemController?
    private var cancellables: Set<AnyCancellable> = []
    private var hotkeyTask: Task<Void, Never>?

    override init() {
        let context = AppContext()
        self.context = context
        hud = HUDController(dictation: context.dictation, settings: context.settings)
        mainWindow = MainWindowController(context: context)
        settingsWindow = SettingsWindowController(context: context)
        onboarding = OnboardingWindowController(context: context)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        context.settings.applyActivationPolicy()
        context.updates.start()
        context.api.activate()
        buildMainMenu()
        buildStatusItem()
        wire()
        context.history.prune(retentionDays: context.settings.retentionDays)

        if !context.settings.onboardingDone {
            onboarding.show()
        } else if !Self.launchedAsLoginItem {
            mainWindow.show()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            showPrimaryWindow()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        context.transcriber.add(urls)
        mainWindow.show(.transcribe)
    }

    func applicationWillTerminate(_ notification: Notification) {
        context.dictation.releaseModel()
        context.transcriber.stopAll()
        context.rewriter.shutdown()
        context.api.shutdown()
        context.voiceEngine.shutdown()
    }

    private static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    private func wire() {
        let dictation = context.dictation
        dictation.onOpenModelSettings = { [weak self] in
            self?.settingsWindow.show(.model)
        }
        context.navigation.openSettings = { [weak self] tab in
            self?.settingsWindow.show(tab)
        }
        context.models.onActiveModelChanged = { [weak dictation, weak voiceEngine = context.voiceEngine] in
            dictation?.releaseModel()
            voiceEngine?.releaseModel()
        }
        onboarding.onFinish = { [weak self] in
            self?.mainWindow.show()
        }

        hotkey.trigger = context.settings.triggerKey
        hotkey.handler = { [weak dictation] event in
            dictation?.handle(event) ?? false
        }
        context.settings.$triggerKey
            .sink { [weak self] key in
                self?.hotkey.trigger = key
            }
            .store(in: &cancellables)

        hotkeyTask = Task { [weak self] in
            while !Task.isCancelled {
                if Permissions.accessibilityGranted, self?.hotkey.start() == true {
                    return
                }
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    private func showPrimaryWindow() {
        if context.settings.onboardingDone {
            mainWindow.show()
        } else {
            onboarding.show()
        }
    }

    private func transcribeFiles() {
        mainWindow.show(.transcribe)
        context.navigation.importRequested = true
    }

    private func buildStatusItem() {
        let status = StatusItemController(context: context)
        status.onOpenMain = { [weak self] in
            self?.showPrimaryWindow()
        }
        status.onTranscribe = { [weak self] in
            self?.transcribeFiles()
        }
        status.onOpenSettings = { [weak self] in
            self?.settingsWindow.show()
        }
        statusItem = status
    }

    private func buildMainMenu() {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "关于 Lento",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(MenuAction("检查更新…") { [weak self] in
            self?.context.updates.checkForUpdates()
        })
        appMenu.addItem(.separator())
        appMenu.addItem(MenuAction("设置…", key: ",") { [weak self] in
            self?.settingsWindow.show()
        })
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Lento", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(
            withTitle: "隐藏其他",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Lento", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: appMenu)

        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(MenuAction("转写文件…", key: "o") { [weak self] in
            self?.transcribeFiles()
        })
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu: fileMenu)

        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "删除", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu: editMenu)

        let viewMenu = NSMenu(title: "显示")
        for (index, section) in MainSection.allCases.enumerated() {
            viewMenu.addItem(MenuAction(section.title, key: "\(index + 1)") { [weak self] in
                self?.mainWindow.show(section)
            })
        }
        viewMenu.addItem(.separator())
        let sidebar = viewMenu.addItem(
            withTitle: "显示或隐藏边栏",
            action: #selector(NSSplitViewController.toggleSidebar(_:)),
            keyEquivalent: "s"
        )
        sidebar.keyEquivalentModifierMask = [.command, .control]
        main.addItem(submenu: viewMenu)

        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        main.addItem(submenu: windowMenu)

        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu) {
        let item = NSMenuItem()
        item.submenu = submenu
        addItem(item)
    }
}
