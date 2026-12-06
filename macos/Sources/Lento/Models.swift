import AppKit
import CoreGraphics

enum OutputStyle: String, CaseIterable, Identifiable, Sendable {
    case raw
    case lightClean = "light_clean"
    case writtenPolish = "written_polish"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .raw: "原样输出"
        case .lightClean: "轻度整理"
        case .writtenPolish: "书面润色"
        }
    }

    var example: String {
        switch self {
        case .raw: "嗯，下周三之前把 PR review 完，然后呃我们周五发版"
        case .lightClean: "下周三之前把 PR review 完，然后我们周五发版。"
        case .writtenPolish: "下周三之前把 PR review 完，周五发版。"
        }
    }

    var caption: String {
        switch self {
        case .raw: "逐字保留，适合做记录"
        case .lightClean: "去口头语、补标点"
        case .writtenPolish: "进一步删掉口语里的赘词"
        }
    }
}

enum InsertMode: String, CaseIterable, Identifiable, Sendable {
    case paste
    case copy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paste: "插入到光标处"
        case .copy: "只复制到剪贴板"
        }
    }
}

enum ModelTier: String, CaseIterable, Identifiable, Sendable {
    case standard
    case pro

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "标准 0.6B"
        case .pro: "Pro 1.7B"
        }
    }

    var summary: String {
        switch self {
        case .standard: "响应快，占用内存小。日常听写用它就够。"
        case .pro: "中英混说和专业术语更准，需要更多内存。"
        }
    }
}

enum TriggerKey: String, CaseIterable, Identifiable, Sendable {
    case rightOption
    case leftOption
    case rightCommand
    case rightControl
    case function

    var id: String { rawValue }

    var keyCode: Int64 {
        switch self {
        case .rightOption: 0x3D
        case .leftOption: 0x3A
        case .rightCommand: 0x36
        case .rightControl: 0x3E
        case .function: 0x3F
        }
    }

    var deviceMask: UInt64 {
        switch self {
        case .rightOption: 0x40
        case .leftOption: 0x20
        case .rightCommand: 0x10
        case .rightControl: 0x2000
        case .function: 0
        }
    }

    var flag: CGEventFlags {
        switch self {
        case .rightOption, .leftOption: .maskAlternate
        case .rightCommand: .maskCommand
        case .rightControl: .maskControl
        case .function: .maskSecondaryFn
        }
    }

    var title: String {
        switch self {
        case .rightOption: "右 ⌥ Option"
        case .leftOption: "左 ⌥ Option"
        case .rightCommand: "右 ⌘ Command"
        case .rightControl: "右 ⌃ Control"
        case .function: "Fn 地球仪键"
        }
    }

    var shortLabel: String {
        switch self {
        case .rightOption: "右⌥"
        case .leftOption: "左⌥"
        case .rightCommand: "右⌘"
        case .rightControl: "右⌃"
        case .function: "Fn"
        }
    }

    var symbol: String {
        switch self {
        case .rightOption, .leftOption: "⌥"
        case .rightCommand: "⌘"
        case .rightControl: "⌃"
        case .function: "fn"
        }
    }

    func isDown(_ flags: CGEventFlags) -> Bool {
        if deviceMask == 0 {
            return flags.contains(flag)
        }
        return flags.rawValue & deviceMask != 0
    }

    func hasOtherModifiers(_ flags: CGEventFlags) -> Bool {
        var others = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
        others.remove(flag)
        if !others.isEmpty {
            return true
        }
        let sameFamilyMasks: UInt64 = switch self {
        case .rightOption, .leftOption: 0x20 | 0x40
        case .rightCommand: 0x08 | 0x10
        case .rightControl: 0x01 | 0x2000
        case .function: 0
        }
        return flags.rawValue & sameFamilyMasks & ~deviceMask != 0
    }
}

struct LentoError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

enum AppPaths {
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Lento", isDirectory: true)
    }

    static var modelsDirectory: URL {
        supportDirectory.appendingPathComponent("models", isDirectory: true)
    }

    static var chimeModelsDirectory: URL {
        supportDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("Chime/voice-models", isDirectory: true)
    }

    static func ensureSupportDirectory() {
        try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
    }
}

enum Formatters {
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func megabytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000
        if mb >= 1000 {
            return String(format: "%.2f GB", mb / 1000)
        }
        return String(format: "%.0f MB", mb)
    }

    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let total = max(1, Int(seconds.rounded()))
        if total < 60 {
            return "\(total) 秒"
        }
        return "\(total / 60) 分 \(total % 60) 秒"
    }
}
