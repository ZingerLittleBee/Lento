import AppKit
import ApplicationServices
import CoreGraphics

@MainActor
enum TextInserter {
    enum Outcome {
        case inserted
        case copied
    }

    private static let passiveRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenu",
        "AXMenuItem", "AXMenuBarItem", "AXImage", "AXList", "AXOutline", "AXTable", "AXBrowser",
        "AXScrollArea", "AXWindow", "AXToolbar", "AXTabGroup", "AXSlider", "AXLink", "AXRow",
        "AXCell", "AXStaticText", "AXDisclosureTriangle"
    ]

    static func deliver(_ text: String, mode: InsertMode, restoreClipboard: Bool) -> Outcome {
        guard mode == .paste, Permissions.accessibilityGranted, focusAcceptsText() else {
            copy(text)
            return .copied
        }
        paste(text, restoreClipboard: restoreClipboard)
        return .inserted
    }

    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    static func undo() {
        postKey(6, flags: .maskCommand)
    }

    private static func paste(_ text: String, restoreClipboard: Bool) {
        let pasteboard = NSPasteboard.general
        let saved = restoreClipboard ? snapshot(of: pasteboard) : []
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let ownChangeCount = pasteboard.changeCount
        postKey(9, flags: .maskCommand)
        guard restoreClipboard else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            let current = NSPasteboard.general
            guard current.changeCount == ownChangeCount else { return }
            current.clearContents()
            if !saved.isEmpty {
                current.writeObjects(saved.map(makeItem))
            }
        }
    }

    private static func snapshot(of pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
        }
    }

    private static func makeItem(_ entries: [(NSPasteboard.PasteboardType, Data)]) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for (type, data) in entries {
            item.setData(data, forType: type)
        }
        return item
    }

    private static func postKey(_ key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: keyDown) else {
                continue
            }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticEventMarker)
            event.post(tap: .cgAnnotatedSessionEventTap)
        }
    }

    private static func focusAcceptsText() -> Bool {
        let system = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedValue)
        guard status == .success, let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return true
        }
        let element = focusedValue as! AXUIElement
        var roleValue: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
        guard let role = roleValue as? String, passiveRoles.contains(role) else {
            return true
        }
        var settable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable)
        return settable.boolValue
    }
}
