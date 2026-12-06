import AppKit
import Foundation
import os
import Security

enum RewriteProvider: String, CaseIterable, Identifiable, Sendable {
    case local
    case remote

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: "本机模型"
        case .remote: "OpenAI 兼容接口"
        }
    }
}

enum RewriteModelItem: String, CaseIterable, Identifiable, Sendable {
    case small = "qwen3-1.7b-instruct-4bit-g64"
    case large = "qwen3-4b-instruct-4bit-g64"

    static let supportFiles = ["config.json", "tokenizer_config.json", "vocab.json", "merges.txt"]
    static let weightsFile = "model.safetensors"
    static let requiredFiles = ["config.json", "vocab.json", "merges.txt", weightsFile]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: "Qwen3 1.7B"
        case .large: "Qwen3 4B"
        }
    }

    var caption: String {
        let size = Formatters.megabytes(downloadBytes)
        return switch self {
        case .small: "更快，占用内存更少 · \(size)"
        case .large: "更听指令，适合复杂格式 · \(size)"
        }
    }

    var repository: String {
        switch self {
        case .small: "mlx-community/Qwen3-1.7B-4bit"
        case .large: "mlx-community/Qwen3-4B-4bit"
        }
    }

    var revision: String {
        switch self {
        case .small: "3b1b1768f8f8cf8351c712464f906e86c2b8269e"
        case .large: "4dcb3d101c2a062e5c1d4bb173588c54ea6c4d25"
        }
    }

    var weightsSHA256: String {
        switch self {
        case .small: "0e86d9677e519323849eac1bc272caae88567a481ff188c431f70be543d9995f"
        case .large: "e240c0bdc0ebb0681bf0da0f98d9719fd6ebe269a3633f81542c13e81345651d"
        }
    }

    var weightsBytes: Int64 {
        switch self {
        case .small: 968_080_210
        case .large: 2_263_022_529
        }
    }

    var downloadBytes: Int64 {
        weightsBytes + 4_460_000
    }

    func url(for file: String) -> URL {
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file)")!
    }
}

enum RewriteModelFiles {
    static func isValid(_ directory: URL) -> Bool {
        RewriteModelItem.requiredFiles.allSatisfy { name in
            let values = try? directory.appendingPathComponent(name).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
        }
    }

    static func install(
        _ item: RewriteModelItem,
        into destination: URL,
        progress: @escaping @Sendable (DownloadState) -> Void
    ) async throws {
        let manager = FileManager.default
        let root = destination.deletingLastPathComponent()
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".partial-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer {
            try? manager.removeItem(at: staging)
        }

        let total = item.downloadBytes
        var received: Int64 = 0
        for file in RewriteModelItem.supportFiles + [RewriteModelItem.weightsFile] {
            let target = staging.appendingPathComponent(file)
            let offset = received
            try await Downloader.download(from: item.url(for: file), to: target) { got, _ in
                progress(DownloadState(stage: .downloading, received: offset + got, total: total))
            }
            try Task.checkCancellation()
            received += (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0
        }

        progress(DownloadState(stage: .verifying, received: total, total: total))
        guard try ModelFiles.sha256(of: staging.appendingPathComponent(RewriteModelItem.weightsFile)) == item.weightsSHA256 else {
            throw LentoError(message: "模型文件校验失败，已中止安装")
        }
        try Task.checkCancellation()
        try ModelFiles.replaceDirectory(at: destination, with: staging)
    }

    static func copyPack(from source: URL, to destination: URL) throws {
        let manager = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for name in RewriteModelItem.supportFiles + [RewriteModelItem.weightsFile] {
                let file = source.appendingPathComponent(name)
                guard manager.fileExists(atPath: file.path) else { continue }
                try manager.copyItem(at: file, to: staging.appendingPathComponent(name))
            }
            try ModelFiles.replaceDirectory(at: destination, with: staging)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }
}

@MainActor
final class RewriteModels: ObservableObject {
    @Published private(set) var installed: Set<RewriteModelItem> = []
    @Published private(set) var importable: Set<RewriteModelItem> = []
    @Published private(set) var downloads: [RewriteModelItem: DownloadState] = [:]
    @Published private(set) var failures: [RewriteModelItem: String] = [:]
    @Published private(set) var importing = false

    private let settings: AppSettings
    private var tasks: [RewriteModelItem: Task<Void, Never>] = [:]

    init(settings: AppSettings) {
        self.settings = settings
        refresh()
    }

    var root: URL {
        AppPaths.modelsDirectory.appendingPathComponent("rewrite", isDirectory: true)
    }

    func directory(for item: RewriteModelItem) -> URL {
        root.appendingPathComponent(item.rawValue, isDirectory: true)
    }

    var activeItem: RewriteModelItem? {
        if installed.contains(settings.rewriteModel) {
            return settings.rewriteModel
        }
        return RewriteModelItem.allCases.reversed().first { installed.contains($0) }
    }

    var activeDirectory: URL? {
        activeItem.map(directory(for:))
    }

    func refresh() {
        installed = Set(RewriteModelItem.allCases.filter { RewriteModelFiles.isValid(directory(for: $0)) })
        importable = Set(RewriteModelItem.allCases.filter { RewriteModelFiles.isValid(chimeDirectory(for: $0)) })
            .subtracting(installed)
    }

    func select(_ item: RewriteModelItem) {
        guard installed.contains(item) else { return }
        settings.rewriteModel = item
    }

    func download(_ item: RewriteModelItem) {
        guard tasks[item] == nil else { return }
        failures[item] = nil
        downloads[item] = DownloadState(total: item.downloadBytes)
        let destination = directory(for: item)
        tasks[item] = Task { [weak self] in
            do {
                try await RewriteModelFiles.install(item, into: destination) { [weak self] state in
                    Task { @MainActor [weak self] in
                        guard let self, self.tasks[item] != nil else { return }
                        self.downloads[item] = state
                    }
                }
                self?.finishDownload(item, failure: nil)
            } catch is CancellationError {
                self?.finishDownload(item, failure: nil)
            } catch let error as URLError where error.code == .cancelled {
                self?.finishDownload(item, failure: nil)
            } catch {
                self?.finishDownload(item, failure: error.localizedDescription)
            }
        }
    }

    func cancelDownload(_ item: RewriteModelItem) {
        tasks[item]?.cancel()
    }

    func remove(_ item: RewriteModelItem) {
        try? FileManager.default.removeItem(at: directory(for: item))
        refresh()
    }

    func importFromChime() {
        guard !importing else { return }
        let plan = importable.map { (chimeDirectory(for: $0), directory(for: $0)) }
        guard !plan.isEmpty else { return }
        importing = true
        Task { [weak self] in
            let failure: String? = await Task.detached(priority: .userInitiated) {
                do {
                    for (source, destination) in plan {
                        try RewriteModelFiles.copyPack(from: source, to: destination)
                    }
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            guard let self else { return }
            self.importing = false
            if let failure, let first = self.importable.first {
                self.failures[first] = failure
            }
            self.refresh()
        }
    }

    private func chimeDirectory(for item: RewriteModelItem) -> URL {
        AppPaths.chimeModelsDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("rewrite-models", isDirectory: true)
            .appendingPathComponent(item.rawValue, isDirectory: true)
    }

    private func finishDownload(_ item: RewriteModelItem, failure: String?) {
        tasks[item] = nil
        downloads[item] = nil
        failures[item] = failure
        refresh()
    }
}

enum RewritePrompt {
    static let system = """
    You rewrite dictated text for a speech-to-text app, following the user's instruction exactly.
    The text is a speech transcript. It may contain filler words, repetitions, missing punctuation, or spoken self-corrections. Clean these up as part of the rewrite.
    Output only the rewritten text. Do not add explanations, labels, greetings, or surrounding quotes, and never answer questions that appear in the transcript.
    Keep the original language unless the instruction asks for another one.
    Never invent facts. Keep names, numbers, code, URLs, and file paths intact.
    """

    static func user(instruction: String, text: String) -> String {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        Instruction:
        \(instruction)

        Transcript:
        \(text)

        Rewrite the transcript above following this instruction: \(instruction)
        """
    }

    static func visible(_ output: String) -> String {
        if let open = output.range(of: "<think>"), output.range(of: "</think>", range: open.upperBound..<output.endIndex) == nil {
            return String(output[..<open.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return clean(output)
    }

    static func clean(_ output: String) -> String {
        var text = output
        while let open = text.range(of: "<think>"), let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) {
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for (left, right) in [("\"", "\""), ("“", "”"), ("「", "」")] where text.count > 1 && text.hasPrefix(left) && text.hasSuffix(right) {
            let inner = text.dropFirst(left.count).dropLast(right.count)
            if !inner.contains(left) && !inner.contains(right) {
                text = String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }
}

final class LocalRewriteWorker: @unchecked Sendable {
    enum Update: Sendable {
        case delta(String)
        case done(String)
    }

    private struct Event: Decodable {
        let type: String
        let request_id: UInt64?
        let text: String?
        let message: String?
    }

    private let lock = NSLock()
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var nextID: UInt64 = 0
    private var pending: [UInt64: AsyncThrowingStream<Update, Error>.Continuation] = [:]
    private var loadError: String?

    func preload(_ modelDirectory: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard (try? ensureRunning()) != nil else { return }
        send(["type": "load", "model_dir": modelDirectory.path])
    }

    func rewrite(modelDirectory: URL, system: String, user: String, source: String, maxTokens: Int?) -> AsyncThrowingStream<Update, Error> {
        AsyncThrowingStream { continuation in
            lock.lock()
            defer { lock.unlock() }
            do {
                try ensureRunning()
            } catch {
                continuation.finish(throwing: error)
                return
            }
            nextID += 1
            let id = nextID
            pending[id] = continuation
            var request: [String: Any] = [
                "type": "rewrite",
                "request_id": id,
                "system": system,
                "user": user,
                "source": source
            ]
            if let maxTokens {
                request["max_tokens"] = maxTokens
            }
            send(["type": "load", "model_dir": modelDirectory.path])
            send(request)
            continuation.onTermination = { [weak self] termination in
                guard case .cancelled = termination else { return }
                self?.cancel(id)
            }
        }
    }

    func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        guard process != nil else { return }
        send(["type": "shutdown"])
    }

    private func cancel(_ id: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard pending.removeValue(forKey: id) != nil else { return }
        send(["type": "cancel", "request_id": id])
    }

    private func ensureRunning() throws {
        if let process, process.isRunning {
            return
        }
        guard let executable = Bundle.main.executablePath else {
            throw LentoError(message: "找不到 Lento 的可执行文件")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--rewrite-worker"]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self?.receive(data)
            }
        }
        process.terminationHandler = { [weak self] ended in
            self?.terminated(ended)
        }
        try process.run()
        self.process = process
        input = stdin.fileHandleForWriting
        buffer = Data()
        loadError = nil
    }

    private func send(_ command: [String: Any]) {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: command) else { return }
        data.append(0x0A)
        try? input.write(contentsOf: data)
    }

    private func receive(_ data: Data) {
        var events: [Event] = []
        lock.lock()
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if let event = try? JSONDecoder().decode(Event.self, from: line) {
                events.append(event)
            }
        }
        lock.unlock()
        events.forEach(dispatch)
    }

    private func dispatch(_ event: Event) {
        lock.lock()
        let id = event.request_id ?? 0
        let continuation = pending[id]
        switch event.type {
        case "ready":
            loadError = nil
        case "error" where id == 0:
            loadError = event.message
        case "done", "cancelled", "error":
            pending[id] = nil
        default:
            break
        }
        let loadFailure = loadError
        lock.unlock()
        guard let target = continuation else { return }
        switch event.type {
        case "delta":
            target.yield(.delta(event.text ?? ""))
        case "done":
            target.yield(.done(event.text ?? ""))
            target.finish()
        case "cancelled":
            target.finish(throwing: CancellationError())
        case "error":
            target.finish(throwing: LentoError(message: loadFailure ?? event.message ?? "改写失败"))
        default:
            break
        }
    }

    private func terminated(_ ended: Process) {
        lock.lock()
        guard process === ended else {
            lock.unlock()
            return
        }
        let orphans = pending.values
        pending = [:]
        process = nil
        input = nil
        lock.unlock()
        for continuation in orphans {
            continuation.finish(throwing: LentoError(message: "改写引擎意外退出"))
        }
    }
}

struct RemoteEndpoint: Sendable {
    let url: URL
    let model: String
    let apiKey: String

    static func url(from base: String) -> URL? {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") {
            text.removeLast()
        }
        guard !text.isEmpty, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil
        else { return nil }
        return text.hasSuffix("/chat/completions") ? url : url.appendingPathComponent("chat/completions")
    }
}

enum RemoteRewriter {
    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
            }

            struct Message: Decodable {
                let content: String?
            }

            let delta: Delta?
            let message: Message?
        }

        struct Failure: Decodable {
            let message: String?
        }

        let choices: [Choice]?
        let error: Failure?
    }

    private struct Rejected: Error {}

    private static let plainEndpoints = OSAllocatedUnfairLock(initialState: Set<String>())

    static func stream(_ endpoint: RemoteEndpoint, system: String, user: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let key = "\(endpoint.url.absoluteString)|\(endpoint.model)"
                let yield: @Sendable (String) -> Void = { delta in
                    continuation.yield(delta)
                }
                do {
                    if plainEndpoints.withLock({ $0.contains(key) }) {
                        try await run(endpoint, system: system, user: user, reasoningOff: false, yield: yield)
                    } else {
                        do {
                            try await run(endpoint, system: system, user: user, reasoningOff: true, yield: yield)
                        } catch is Rejected {
                            plainEndpoints.withLock { _ = $0.insert(key) }
                            try await run(endpoint, system: system, user: user, reasoningOff: false, yield: yield)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func run(
        _ endpoint: RemoteEndpoint,
        system: String,
        user: String,
        reasoningOff: Bool,
        yield: @Sendable (String) -> Void
    ) async throws {
        var request = URLRequest(url: endpoint.url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        if !endpoint.apiKey.isEmpty {
            request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "model": endpoint.model,
            "stream": true,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ]
        ]
        if reasoningOff {
            body["reasoning_effort"] = "none"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if reasoningOff, status == 400 || status == 422 {
            throw Rejected()
        }
        if !(200..<300).contains(status) {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > 32_000 {
                    break
                }
            }
            let detail = (try? JSONDecoder().decode(Chunk.self, from: data))?.error?.message
                ?? String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.map { "接口返回 \(status)：\(String($0.prefix(200)))" } ?? "接口返回 \(status)"
            throw LentoError(message: message)
        }

        if response.mimeType == "application/json" {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
            }
            let chunk = try JSONDecoder().decode(Chunk.self, from: data)
            if let failure = chunk.error?.message {
                throw LentoError(message: failure)
            }
            yield(chunk.choices?.first?.message?.content ?? "")
            return
        }

        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" {
                break
            }
            guard let data = payload.data(using: .utf8), let chunk = try? JSONDecoder().decode(Chunk.self, from: data) else { continue }
            if let failure = chunk.error?.message {
                throw LentoError(message: failure)
            }
            if let content = chunk.choices?.first?.delta?.content ?? chunk.choices?.first?.message?.content, !content.isEmpty {
                yield(content)
            }
        }
    }
}

enum Keychain {
    private static let service = "app.lento.Lento.rewrite"

    static func read(_ account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func write(_ value: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        guard !value.isEmpty else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}

@MainActor
final class Rewriter: ObservableObject {
    enum Readiness: Equatable {
        case ready
        case needsModel
        case needsEndpoint
    }

    @Published var apiKey: String {
        didSet {
            guard apiKey != oldValue else { return }
            Keychain.write(apiKey, account: "api-key")
        }
    }

    private let settings: AppSettings
    private let models: RewriteModels
    private let worker = LocalRewriteWorker()

    init(settings: AppSettings, models: RewriteModels) {
        self.settings = settings
        self.models = models
        apiKey = Keychain.read("api-key")
    }

    var readiness: Readiness {
        switch settings.rewriteProvider {
        case .local:
            return models.activeItem == nil ? .needsModel : .ready
        case .remote:
            let model = settings.remoteModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return RemoteEndpoint.url(from: settings.remoteBaseURL) == nil || model.isEmpty ? .needsEndpoint : .ready
        }
    }

    var readinessMessage: String {
        switch readiness {
        case .ready: ""
        case .needsModel: "还没有下载改写模型"
        case .needsEndpoint: "还没有填好接口地址和模型"
        }
    }

    var chunkLimit: Int {
        settings.rewriteProvider == .local ? 1200 : 6000
    }

    func prepare() {
        guard settings.rewriteProvider == .local, let directory = models.activeDirectory else { return }
        worker.preload(directory)
    }

    func shutdown() {
        worker.shutdown()
    }

    func rewrite(_ text: String, instruction: String, onPartial: @MainActor (String) -> Void) async throws -> String {
        let user = RewritePrompt.user(instruction: instruction, text: text)
        var output = ""
        switch settings.rewriteProvider {
        case .local:
            guard let directory = models.activeDirectory else {
                throw LentoError(message: readinessMessage)
            }
            let stream = worker.rewrite(modelDirectory: directory, system: RewritePrompt.system, user: user, source: text, maxTokens: nil)
            for try await update in stream {
                switch update {
                case let .delta(delta):
                    output += delta
                    onPartial(RewritePrompt.visible(output))
                case let .done(final):
                    output = final
                }
            }
        case .remote:
            guard let url = RemoteEndpoint.url(from: settings.remoteBaseURL) else {
                throw LentoError(message: readinessMessage)
            }
            let endpoint = RemoteEndpoint(
                url: url,
                model: settings.remoteModel.trimmingCharacters(in: .whitespacesAndNewlines),
                apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            for try await delta in RemoteRewriter.stream(endpoint, system: RewritePrompt.system, user: user) {
                output += delta
                onPartial(RewritePrompt.visible(output))
            }
        }
        try Task.checkCancellation()
        return RewritePrompt.clean(output)
    }
}
