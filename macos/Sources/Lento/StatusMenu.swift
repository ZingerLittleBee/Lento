import AppKit
import Combine

final class MenuAction: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("MenuAction does not support coding")
    }

    @objc private func fire() {
        handler()
    }
}

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    var onOpenMain: (() -> Void)?
    var onTranscribe: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private let context: AppContext
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let glyph = NSImageView()
    private var symbolName = "waveform"
    private var resetTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    init(context: AppContext) {
        self.context = context
        super.init()
        if let button = item.button {
            glyph.translatesAutoresizingMaskIntoConstraints = false
            glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            glyph.image = Self.symbol(symbolName)
            button.addSubview(glyph)
            NSLayoutConstraint.activate([
                glyph.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                glyph.centerYAnchor.constraint(equalTo: button.centerYAnchor)
            ])
            button.setAccessibilityLabel("Lento")
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        context.dictation.$phase
            .removeDuplicates()
            .sink { [weak self] phase in
                self?.update(phase)
            }
            .store(in: &cancellables)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let dictation = context.dictation
        let settings = context.settings
        menu.removeAllItems()

        menu.addItem(.sectionHeader(title: context.models.statusLine))
        if let version = context.updates.pendingVersion {
            let update = MenuAction("更新到 Lento \(version)…") { [weak self] in
                self?.context.updates.checkForUpdates()
            }
            update.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            menu.addItem(update)
        }
        if dictation.phase.isCapturing {
            menu.addItem(MenuAction("完成听写") {
                dictation.finish()
            })
            menu.addItem(MenuAction("取消听写") {
                dictation.cancel()
            })
        } else {
            let start = MenuAction("开始免按听写") {
                dictation.toggleHandsFree()
            }
            start.isEnabled = !dictation.phase.isBusy
            menu.addItem(start)
        }
        menu.addItem(MenuAction("转写文件…") { [weak self] in
            self?.onTranscribe?()
        })

        let recent = context.history.entries.prefix(3)
        if !recent.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "最近"))
            for entry in recent {
                let text = entry.text
                let line = text.replacingOccurrences(of: "\n", with: " ")
                let recentItem = MenuAction(line.count > 24 ? "\(line.prefix(24))…" : line) {
                    TextInserter.copy(text)
                }
                let icon = Icons.app(entry.bundleID, name: entry.appName).copy() as? NSImage
                icon?.size = NSSize(width: 16, height: 16)
                recentItem.image = icon
                recentItem.toolTip = "点一下拷贝：\(text)"
                menu.addItem(recentItem)
            }
        }

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "输出风格"))
        let styles = context.styles
        for (index, choice) in styles.choices.enumerated() {
            if index == OutputStyle.allCases.count {
                menu.addItem(.separator())
            }
            let styleItem = MenuAction(styles.title(for: choice)) {
                settings.style = choice
            }
            styleItem.state = settings.style == choice ? .on : .off
            if let custom = styles.custom(for: choice) {
                styleItem.toolTip = custom.prompt
            }
            menu.addItem(styleItem)
        }

        let microphone = NSMenuItem(title: "麦克风", action: nil, keyEquivalent: "")
        let devices = NSMenu()
        let systemTitle = AudioDevices.defaultInputName().map { "跟随系统（\($0)）" } ?? "跟随系统"
        let systemItem = MenuAction(systemTitle) {
            settings.selectMicrophone(nil)
        }
        systemItem.state = settings.microphoneUID == nil ? .on : .off
        devices.addItem(systemItem)
        let inputs = AudioDevices.inputDevices()
        for device in inputs {
            let deviceItem = MenuAction(device.name) {
                settings.selectMicrophone(device)
            }
            deviceItem.state = settings.microphoneUID == device.uid ? .on : .off
            devices.addItem(deviceItem)
        }
        if let title = settings.disconnectedMicrophoneTitle(among: inputs) {
            let missingItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            missingItem.state = .on
            devices.addItem(missingItem)
        }
        microphone.submenu = devices
        menu.addItem(.separator())
        menu.addItem(microphone)

        menu.addItem(.separator())
        menu.addItem(MenuAction("打开 Lento") { [weak self] in
            self?.onOpenMain?()
        })
        menu.addItem(MenuAction("设置…", key: ",") { [weak self] in
            self?.onOpenSettings?()
        })
        menu.addItem(.separator())
        menu.addItem(MenuAction("退出 Lento", key: "q") {
            NSApp.terminate(nil)
        })
    }

    private func update(_ phase: DictationController.Phase) {
        resetTask?.cancel()
        switch phase {
        case .waking, .listening:
            glyph.removeAllSymbolEffects()
            show("waveform")
            glyph.addSymbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing)
        case .finishing, .rewriting:
            glyph.removeAllSymbolEffects()
            glyph.addSymbolEffect(.pulse.wholeSymbol)
        case .inserted, .copied:
            glyph.removeAllSymbolEffects()
            show("checkmark")
            resetTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1600))
                guard let self, !Task.isCancelled else { return }
                self.show("waveform")
            }
        case .idle, .undone, .cancelled, .empty, .failed:
            glyph.removeAllSymbolEffects()
            show("waveform")
        }
    }

    private func show(_ name: String) {
        guard name != symbolName else { return }
        symbolName = name
        if Motion.reduce {
            glyph.image = Self.symbol(name)
        } else {
            glyph.setSymbolImage(Self.symbol(name), contentTransition: .replace)
        }
    }

    private static func symbol(_ name: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Lento") ?? NSImage()
        image.isTemplate = true
        return image
    }
}
