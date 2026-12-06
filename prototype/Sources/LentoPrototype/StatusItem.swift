import AppKit
import SwiftUI

final class MenuAction: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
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
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let glyph = NSImageView()
    private let store: Store
    private let dictation: Dictation
    private var symbolName = "waveform"
    private var resetTask: Task<Void, Never>?

    init(store: Store, dictation: Dictation) {
        self.store = store
        self.dictation = dictation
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
        item.menu = menu
        dictation.phaseObservers.append { [weak self] phase in
            self?.update(phase)
        }
    }

    var buttonFrame: NSRect? {
        guard let button = item.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(.sectionHeader(title: "Pro 1.7B · 已就绪"))
        menu.addItem(MenuAction("开始听写", symbol: "mic") { [weak self] in
            self?.dictation.demo()
        })
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "最近"))
        for entry in store.entries.prefix(3) {
            let text = entry.text
            let item = MenuAction(Self.clip(text)) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            let icon = Icons.app(entry.app.bundleID).copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.toolTip = text
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "输出风格"))
        for style in OutputStyle.allCases {
            let item = MenuAction(style.title) { [weak self] in
                self?.store.outputStyle = style
            }
            item.state = store.outputStyle == style ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(MenuAction("打开 Lento", symbol: "macwindow") { [weak self] in
            self?.store.open("main")
        })
        menu.addItem(MenuAction("转写文件…", symbol: "waveform.badge.plus") { [weak self] in
            self?.store.page = .transcribe
            self?.store.open("main")
        })
        menu.addItem(MenuAction("设置…", symbol: "gearshape", key: ",") { [weak self] in
            self?.store.openSettings()
        })
        menu.addItem(.separator())
        menu.addItem(MenuAction("退出 Lento", symbol: "power", key: "q") {
            NSApp.terminate(nil)
        })
    }

    private func update(_ phase: Dictation.Phase) {
        resetTask?.cancel()
        switch phase {
        case .listening:
            glyph.removeAllSymbolEffects()
            show("waveform")
            glyph.addSymbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing)
        case .finishing:
            glyph.removeAllSymbolEffects()
            glyph.addSymbolEffect(.pulse.wholeSymbol)
        case .done:
            glyph.removeAllSymbolEffects()
            show("checkmark")
            resetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Motion.delay(1600))
                guard let self, !Task.isCancelled else { return }
                self.show("waveform")
            }
        case .idle, .undone, .cancelled, .silent:
            glyph.removeAllSymbolEffects()
            show("waveform")
        }
    }

    private func show(_ name: String) {
        guard name != symbolName else { return }
        symbolName = name
        glyph.setSymbolImage(Self.symbol(name), contentTransition: .replace)
    }

    private static func symbol(_ name: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Lento") ?? NSImage()
        image.isTemplate = true
        return image
    }

    private static func clip(_ text: String) -> String {
        text.count > 22 ? String(text.prefix(22)) + "…" : text
    }
}

@MainActor
final class LocalHotkey {
    private var monitors: [Any] = []

    init(dictation: Dictation) {
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { event in
            MainActor.assumeIsolated {
                guard event.keyCode == 61 else { return }
                if event.modifierFlags.contains(.option) {
                    dictation.press()
                } else {
                    dictation.release()
                }
            }
            return event
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { event in
            let swallow = MainActor.assumeIsolated { () -> Bool in
                guard event.keyCode == 53, dictation.isActive else { return false }
                dictation.cancel()
                return true
            }
            return swallow ? nil : event
        }) {
            monitors.append(monitor)
        }
    }
}
