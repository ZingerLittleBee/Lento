import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let context: AppContext
    private let hud: HUDController
    private let mainWindow: MainWindowController
    private let onboarding: OnboardingWindowController
    private let hotkey = HotkeyMonitor()
    private var statusItem: NSStatusItem?
    private var cancellables: Set<AnyCancellable> = []
    private var hotkeyTask: Task<Void, Never>?

    override init() {
        let context = AppContext()
        self.context = context
        hud = HUDController(dictation: context.dictation)
        mainWindow = MainWindowController(context: context)
        onboarding = OnboardingWindowController(context: context)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        context.settings.applyActivationPolicy()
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
    }

    private static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    private func wire() {
        let dictation = context.dictation
        dictation.onOpenSection = { [weak self] section in
            self?.mainWindow.show(section)
        }
        context.models.onActiveModelChanged = { [weak dictation] in
            dictation?.releaseModel()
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
        dictation.$phase
            .map(\.isBusy)
            .removeDuplicates()
            .sink { [weak self] busy in
                self?.updateStatusIcon(active: busy)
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

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        updateStatusIcon(active: false)
    }

    private func updateStatusIcon(active: Bool) {
        guard let button = statusItem?.button else { return }
        let base = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Lento")
        if active {
            let configuration = NSImage.SymbolConfiguration(paletteColors: [NSColor(hex: 0xF5871F)])
            let image = base?.withSymbolConfiguration(configuration)
            image?.isTemplate = false
            button.image = image
        } else {
            base?.isTemplate = true
            button.image = base
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        menu.removeAllItems()

        let header = NSMenuItem()
        let headerView = NSHostingView(rootView: MenuHeader(
            status: context.models.statusLine,
            hint: context.models.activeTier == nil
                ? "先下载一个语音模型"
                : "按住 \(context.settings.triggerKey.shortLabel) 说话，连按两下免按"
        ))
        headerView.frame = NSRect(x: 0, y: 0, width: 264, height: 52)
        header.view = headerView
        menu.addItem(header)
        menu.addItem(.separator())

        let phase = context.dictation.phase
        if phase.isCapturing {
            menu.addItem(item("完成听写", #selector(toggleDictation)))
            menu.addItem(item("取消听写", #selector(cancelDictation)))
        } else {
            let start = item("开始免按听写", #selector(toggleDictation))
            start.isEnabled = !phase.isBusy
            menu.addItem(start)
        }
        menu.addItem(item("转写文件…", #selector(transcribeFiles)))

        let recent = context.history.entries.prefix(3)
        if !recent.isEmpty {
            menu.addItem(.separator())
            let label = NSMenuItem(title: "最近，点一下复制", action: nil, keyEquivalent: "")
            label.isEnabled = false
            menu.addItem(label)
            for entry in recent {
                let title = entry.text.count > 26 ? "\(entry.text.prefix(26))…" : entry.text
                let recentItem = item(title.replacingOccurrences(of: "\n", with: " "), #selector(copyRecent(_:)))
                recentItem.representedObject = entry.text
                menu.addItem(recentItem)
            }
        }

        menu.addItem(.separator())
        let styleItem = NSMenuItem(title: "文字风格", action: nil, keyEquivalent: "")
        let styleMenu = NSMenu()
        for style in OutputStyle.allCases {
            let entry = item(style.title, #selector(selectStyle(_:)))
            entry.representedObject = style.rawValue
            entry.state = context.settings.outputStyle == style ? .on : .off
            styleMenu.addItem(entry)
        }
        styleItem.submenu = styleMenu
        menu.addItem(styleItem)

        let microphoneItem = NSMenuItem(title: "麦克风", action: nil, keyEquivalent: "")
        let microphoneMenu = NSMenu()
        let systemTitle = AudioDevices.defaultInputName().map { "跟随系统（\($0)）" } ?? "跟随系统"
        let systemEntry = item(systemTitle, #selector(selectMicrophone(_:)))
        systemEntry.state = context.settings.microphoneUID == nil ? .on : .off
        microphoneMenu.addItem(systemEntry)
        for device in AudioDevices.inputDevices() {
            let entry = item(device.name, #selector(selectMicrophone(_:)))
            entry.representedObject = device.uid
            entry.state = context.settings.microphoneUID == device.uid ? .on : .off
            microphoneMenu.addItem(entry)
        }
        microphoneItem.submenu = microphoneMenu
        menu.addItem(microphoneItem)

        menu.addItem(.separator())
        menu.addItem(item("打开主窗口", #selector(openMainWindow)))
        menu.addItem(item("设置…", #selector(openSettings), key: ","))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 Lento", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func toggleDictation() {
        context.dictation.toggleHandsFree()
    }

    @objc private func cancelDictation() {
        context.dictation.cancel()
    }

    @objc private func transcribeFiles() {
        mainWindow.show(.transcribe)
        context.transcriber.pickFiles()
    }

    @objc private func copyRecent(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        TextInserter.copy(text)
    }

    @objc private func selectStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = OutputStyle(rawValue: raw) else { return }
        context.settings.outputStyle = style
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        context.settings.microphoneUID = sender.representedObject as? String
    }

    @objc private func openMainWindow() {
        showPrimaryWindow()
    }

    @objc private func openSettings() {
        mainWindow.show(.dictation)
    }

    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "关于 Lento",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(item("设置…", #selector(openSettings), key: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Lento", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 Lento", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }
}

private struct MenuHeader: View {
    let status: String
    let hint: String

    var body: some View {
        HStack(spacing: 10) {
            AppGlyph(size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(status)
                    .font(.system(size: 13, weight: .semibold))
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(width: 264, height: 52, alignment: .leading)
    }
}
