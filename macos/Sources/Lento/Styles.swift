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
    enum Group: CaseIterable, Identifiable {
        case write
        case organize
        case translate
        case develop

        var id: Self { self }

        var title: String {
            switch self {
            case .write: "写作"
            case .organize: "整理"
            case .translate: "翻译"
            case .develop: "开发"
            }
        }
    }

    let name: String
    let group: Group
    let prompt: String
    var preinstalled = false

    var id: String { name }

    func makeStyle() -> WritingStyle {
        WritingStyle(id: UUID(), name: name, prompt: prompt)
    }

    static let all: [StyleTemplate] = [
        StyleTemplate(
            name: "聊天消息",
            group: .write,
            prompt: "改成发在聊天软件里的口吻：简短、自然、友好，去掉「嗯」「那个」之类的语气词和客套话，内容多时拆成几句短句。不要添加原话里没有的内容。",
            preinstalled: true
        ),
        StyleTemplate(
            name: "工作邮件",
            group: .write,
            prompt: "改写成一封简洁、礼貌的工作邮件正文：开头直接说明来意，分段清楚，结尾给出明确的下一步。不要编造没提到的信息，不写称呼和署名的占位符。",
            preinstalled: true
        ),
        StyleTemplate(
            name: "正式书面语",
            group: .write,
            prompt: "改写成正式、准确的书面语，适合放进文档或报告：句子完整，用词规范，不改变原意，不添加新内容。"
        ),
        StyleTemplate(
            name: "Markdown 待办",
            group: .organize,
            prompt: "整理成 Markdown 待办清单：每件事单独一行，以「- [ ] 」开头，动词打头，去掉口头语和重复。",
            preinstalled: true
        ),
        StyleTemplate(
            name: "要点摘要",
            group: .organize,
            prompt: "提炼成 3 到 5 条要点，每条以「- 」开头、只写一句话，按重要程度排序，只保留结论和关键信息。"
        ),
        StyleTemplate(
            name: "会议纪要",
            group: .organize,
            prompt: """
            整理成会议纪要，按下面的样子输出，没提到的部分省略：
            概要：（一句话说明会议内容）

            结论
            - （定下来的事）

            待办
            - [ ] （谁）（做什么），（什么时候）
            """
        ),
        StyleTemplate(
            name: "工作日报",
            group: .organize,
            prompt: "整理成工作日报，分「今日完成」「明日计划」「风险与求助」三部分，每部分用列表，没提到的部分省略。"
        ),
        StyleTemplate(
            name: "翻译成英文",
            group: .translate,
            prompt: "翻译成自然、地道的英文，语气和原文一致，专有名词、代码和数字保持原样。",
            preinstalled: true
        ),
        StyleTemplate(
            name: "翻译成中文",
            group: .translate,
            prompt: "翻译成自然流畅的简体中文，语气和原文一致，专有名词、代码和数字保持原样。"
        ),
        StyleTemplate(
            name: "给 AI 的提示词",
            group: .develop,
            prompt: """
            整理成发给 AI 助手的指令，按下面的样子输出：
            目标：（一句话说明要做什么）
            要求：
            - （每条一个具体要求）
            只用原话里有的信息，不要补充；技术名词、语言、数字和格式要求都要保留。
            """,
            preinstalled: true
        ),
        StyleTemplate(
            name: "Git 提交信息",
            group: .develop,
            prompt: "整理成一条 Conventional Commits 格式的英文提交信息。第一行以 feat:、fix:、refactor:、docs:、chore: 之一开头，后面接一句全小写的祈使句概括改动，整行不超过 72 个字符；需要说明原因时空一行再用一两句话写正文。"
        )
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
        if let stored = JSONFile.load(Stored.self, from: fileURL) {
            styles = stored.styles
            rules = stored.rules
        } else if !FileManager.default.fileExists(atPath: fileURL.path) {
            styles = StyleTemplate.all.filter(\.preinstalled).map { $0.makeStyle() }
            persist()
        }
        if !isAvailable(settings.style) {
            settings.style = .builtIn(.lightClean)
        }
    }

    var choices: [StyleChoice] {
        OutputStyle.allCases.map(StyleChoice.builtIn) + styles.map { .custom($0.id) }
    }

    var unusedTemplates: [StyleTemplate] {
        let names = Set(styles.map(\.name))
        return StyleTemplate.all.filter { !names.contains($0.name) }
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
