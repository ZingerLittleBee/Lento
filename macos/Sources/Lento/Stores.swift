import Foundation

struct HistoryEntry: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let date: Date
    let text: String
    let rawText: String?
    let appName: String?
    let bundleID: String?
    let duration: TimeInterval
    let styleName: String?
}

enum JSONFile {
    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, to url: URL) {
        AppPaths.ensureSupportDirectory()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var entries: [HistoryEntry] = []

    private let fileURL = AppPaths.supportDirectory.appendingPathComponent("history.json")

    init() {
        entries = JSONFile.load([HistoryEntry].self, from: fileURL) ?? []
    }

    func add(text: String, rawText: String?, appName: String?, bundleID: String?, duration: TimeInterval, styleName: String?) {
        let raw = rawText.flatMap { $0 == text || $0.isEmpty ? nil : $0 }
        let entry = HistoryEntry(
            id: UUID(),
            date: Date(),
            text: text,
            rawText: raw,
            appName: appName,
            bundleID: bundleID,
            duration: duration,
            styleName: styleName
        )
        entries.insert(entry, at: 0)
        save()
    }

    func delete(_ ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    func prune(retentionDays: Int) {
        guard retentionDays > 0,
              let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date())
        else { return }
        let kept = entries.filter { $0.date >= cutoff }
        if kept.count != entries.count {
            entries = kept
            save()
        }
    }

    func export(_ items: [HistoryEntry], markdown: Bool) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return items.map { entry in
            let app = entry.appName.map { " · \($0)" } ?? ""
            let heading = "\(formatter.string(from: entry.date))\(app)"
            return markdown ? "**\(heading)**\n\n\(entry.text)\n" : "\(heading)\n\(entry.text)\n"
        }
        .joined(separator: "\n")
    }

    private func save() {
        JSONFile.save(entries, to: fileURL)
    }
}

@MainActor
final class VocabularyStore: ObservableObject {
    static let maxTerms = 450

    @Published private(set) var terms: [String] = []

    private let fileURL = AppPaths.supportDirectory.appendingPathComponent("vocabulary.json")
    private var cachedCorrector: VocabularyCorrector?

    init() {
        terms = JSONFile.load([String].self, from: fileURL) ?? []
    }

    var prompt: String {
        guard !terms.isEmpty else { return "" }
        return "memory: " + terms.prefix(Self.maxTerms).joined(separator: ", ")
    }

    var corrector: VocabularyCorrector {
        if let cachedCorrector {
            return cachedCorrector
        }
        let corrector = VocabularyCorrector(terms: Array(terms.prefix(Self.maxTerms)))
        cachedCorrector = corrector
        return corrector
    }

    @discardableResult
    func add(_ raw: String) -> Bool {
        let term = Self.sanitize(raw)
        guard !term.isEmpty, !contains(term) else { return false }
        terms.insert(term, at: 0)
        save()
        return true
    }

    func remove(_ term: String) {
        terms.removeAll { $0 == term }
        save()
    }

    func importTerms(from url: URL) -> Int {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        let separators = CharacterSet.newlines.union(CharacterSet(charactersIn: ",，、;；\t"))
        var added = 0
        for piece in content.components(separatedBy: separators) {
            let term = Self.sanitize(piece)
            guard !term.isEmpty, !contains(term) else { continue }
            terms.append(term)
            added += 1
        }
        if added > 0 {
            save()
        }
        return added
    }

    private func contains(_ term: String) -> Bool {
        terms.contains { $0.caseInsensitiveCompare(term) == .orderedSame }
    }

    private static func sanitize(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(40))
    }

    private func save() {
        cachedCorrector = nil
        JSONFile.save(terms, to: fileURL)
    }
}
