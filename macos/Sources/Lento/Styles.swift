import AppKit
import Foundation

struct WritingStyle: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var prompt: String
}

enum StyleChoice: Hashable, Sendable {
    case builtIn(OutputStyle)
    case custom(UUID)

    init?(rawValue: String) {
        if let style = OutputStyle(rawValue: rawValue) {
            self = .builtIn(style)
        } else if rawValue.hasPrefix("custom:"), let id = UUID(uuidString: String(rawValue.dropFirst(7))) {
            self = .custom(id)
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case let .builtIn(style): style.rawValue
        case let .custom(id): "custom:\(id.uuidString)"
        }
    }

    var engineStyle: OutputStyle {
        switch self {
        case let .builtIn(style): style
        case .custom: .lightClean
        }
    }
}

extension StyleChoice: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let choice = StyleChoice(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown style \(raw)")
        }
        self = choice
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct AppRule: Codable, Identifiable, Hashable, Sendable {
    let bundleID: String
    var name: String
    var style: StyleChoice

    var id: String { bundleID }
}

struct StyleTemplate: Identifiable {
    let name: String
    let prompt: String

    var id: String { name }

    static let all: [StyleTemplate] = [
        StyleTemplate(name: "Markdown 待办", prompt: "整理成 Markdown 待办清单，每件事一行，用「- [ ] 」开头，动词打头，去掉口头语。"),
        StyleTemplate(name: "工作邮件", prompt: "改写成一封简洁、礼貌的工作邮件正文，分段清楚，不要编造没有提到的信息。"),
        StyleTemplate(name: "翻译成英文", prompt: "翻译成自然、地道的英文，语气和原文一致。"),
        StyleTemplate(name: "Git 提交信息", prompt: "整理成一条 Conventional Commits 格式的英文提交信息：第一行是祈使句，小写，不超过 72 个字符；需要时空一行再写正文。"),
        StyleTemplate(name: "会议纪要", prompt: "整理成会议纪要：先用一句话概括，再分别列出「结论」和「待办」，没提到的部分省略。")
    ]
}

@MainActor
final class StyleStore: ObservableObject {
    @Published private(set) var styles: [WritingStyle] = []
    @Published private(set) var rules: [AppRule] = []

    private struct Stored: Codable {
        var styles: [WritingStyle]
        var rules: [AppRule]
    }

    private let settings: AppSettings
    private let fileURL = AppPaths.supportDirectory.appendingPathComponent("styles.json")

    init(settings: AppSettings) {
        self.settings = settings
        let stored = JSONFile.load(Stored.self, from: fileURL)
        styles = stored?.styles ?? []
        rules = stored?.rules ?? []
        if !isAvailable(settings.style) {
            settings.style = .builtIn(.lightClean)
        }
    }

    var choices: [StyleChoice] {
        OutputStyle.allCases.map(StyleChoice.builtIn) + styles.map { .custom($0.id) }
    }

    func style(_ id: UUID) -> WritingStyle? {
        styles.first { $0.id == id }
    }

    func custom(for choice: StyleChoice) -> WritingStyle? {
        guard case let .custom(id) = choice else { return nil }
        return style(id)
    }

    func title(for choice: StyleChoice) -> String {
        switch choice {
        case let .builtIn(style): style.title
        case let .custom(id): style(id)?.name ?? "已删除的风格"
        }
    }

    func isAvailable(_ choice: StyleChoice) -> Bool {
        switch choice {
        case .builtIn: true
        case let .custom(id): style(id) != nil
        }
    }

    func rule(for bundleID: String?) -> AppRule? {
        guard let bundleID else { return nil }
        return rules.first { $0.bundleID == bundleID && isAvailable($0.style) }
    }

    func save(_ style: WritingStyle) {
        if let index = styles.firstIndex(where: { $0.id == style.id }) {
            styles[index] = style
        } else {
            styles.append(style)
        }
        persist()
    }

    func delete(_ id: UUID) {
        styles.removeAll { $0.id == id }
        rules.removeAll { $0.style == .custom(id) }
        if settings.style == .custom(id) {
            settings.style = .builtIn(.lightClean)
        }
        persist()
    }

    func setRule(bundleID: String, name: String, style: StyleChoice) {
        if let index = rules.firstIndex(where: { $0.bundleID == bundleID }) {
            rules[index].style = style
        } else {
            rules.append(AppRule(bundleID: bundleID, name: name, style: style))
        }
        persist()
    }

    func removeRule(_ bundleID: String) {
        rules.removeAll { $0.bundleID == bundleID }
        persist()
    }

    private func persist() {
        JSONFile.save(Stored(styles: styles, rules: rules), to: fileURL)
    }
}
