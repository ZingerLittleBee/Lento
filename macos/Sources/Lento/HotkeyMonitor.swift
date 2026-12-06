import AppKit
import CoreGraphics

@MainActor
final class HotkeyMonitor {
    enum Event {
        case triggerDown
        case triggerUp
        case escape
        case otherKeyDown
    }

    static let syntheticEventMarker: Int64 = 0x4C45_4E54

    var trigger: TriggerKey = .rightOption
    var handler: ((Event) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var triggerIsDown = false
    private var chordInProgress = false

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        if tap != nil {
            return true
        }
        let mask = (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            | (CGEventMask(1) << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            let synthetic = event.getIntegerValueField(.eventSourceUserData) == HotkeyMonitor.syntheticEventMarker
            let address = UInt(bitPattern: userInfo)
            let swallow = MainActor.assumeIsolated {
                guard let pointer = UnsafeRawPointer(bitPattern: address) else { return false }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(pointer).takeUnretainedValue()
                return monitor.handle(type: type, keyCode: keyCode, flags: flags, synthetic: synthetic)
            }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    private func handle(type: CGEventType, keyCode: Int64, flags: CGEventFlags, synthetic: Bool) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        case .flagsChanged:
            guard keyCode == trigger.keyCode else {
                if triggerIsDown, trigger.hasOtherModifiers(flags) {
                    _ = handler?(.otherKeyDown)
                }
                return false
            }
            let down = trigger.isDown(flags)
            if down, !triggerIsDown {
                triggerIsDown = true
                if trigger.hasOtherModifiers(flags) {
                    chordInProgress = true
                    return false
                }
                _ = handler?(.triggerDown)
            } else if !down, triggerIsDown {
                triggerIsDown = false
                if chordInProgress {
                    chordInProgress = false
                    return false
                }
                _ = handler?(.triggerUp)
            }
            return false
        case .keyDown:
            if synthetic {
                return false
            }
            if keyCode == 53 {
                return handler?(.escape) ?? false
            }
            _ = handler?(.otherKeyDown)
            return false
        default:
            return false
        }
    }
}
