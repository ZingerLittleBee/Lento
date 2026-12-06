import AppKit
import CryptoKit
import Foundation

enum ModelItem: String, CaseIterable, Identifiable, Sendable {
    case standard
    case pro
    case editTagger

    var id: String { rawValue }

    var directoryName: String {
        switch self {
        case .standard: "standard"
        case .pro: "pro"
        case .editTagger: "edit_tagger"
        }
    }

    var archiveURL: URL {
        let base = "https://github.com/tyrchen/chime/releases/download"
        let path = switch self {
        case .standard: "v0.23.0/chime-voice-qwen3-asr-0.6b-a4e8d4-g64.zip"
        case .pro: "v0.23.0/chime-voice-pro-1.7b-a4e8d4-g64.zip"
        case .editTagger: "v0.28.4/chime-voice-edit-tagger-v0.28.4.zip"
        }
        return URL(string: "\(base)/\(path)")!
    }

    var sha256: String {
        switch self {
        case .standard: "5de82510d1fd05757320e4f14eb38f5862c5ef6acf1cffc8504e40c02ea685bf"
        case .pro: "6f9db818734378614163db5062065ebcc288636ee08e3c70a366a3f1c191ad90"
        case .editTagger: "e161f1fae2506596be3843b6f13f38cc7ebf76510f0011a5d8128476f1a14aa2"
        }
    }

    var archiveBytes: Int64 {
        switch self {
        case .standard: 477_704_253
        case .pro: 845_706_386
        case .editTagger: 77_991_260
        }
    }

    var requiredFiles: [String] {
        switch self {
        case .standard, .pro: ["model.safetensors", "voice_config.json", "vocab.json", "merges.txt"]
        case .editTagger: ["model.safetensors", "config.json", "vocab.json", "merges.txt"]
        }
    }

    var tier: ModelTier? {
        switch self {
        case .standard: .standard
        case .pro: .pro
        case .editTagger: nil
        }
    }

    init(tier: ModelTier) {
        self = tier == .standard ? .standard : .pro
    }
}

struct DownloadState: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        case downloading
        case verifying
        case unpacking
    }

    var stage: Stage = .downloading
    var received: Int64 = 0
    var total: Int64 = 0

    var fraction: Double {
        total > 0 ? min(1, Double(received) / Double(total)) : 0
    }
}

enum ModelFiles {
    static let proAdapterURL = URL(
        string: "https://github.com/tyrchen/chime/releases/download/v0.28.0-beta.1/chime-voice-pro-acoustic-enc-r24.zip"
    )!
    static let proAdapterSHA256 = "9d95bd934db8c9ef08858db1b39b178cd787867ace23328d2bd2a60e6f392926"

    static func isValid(_ directory: URL, for item: ModelItem) -> Bool {
        item.requiredFiles.allSatisfy { name in
            let values = try? directory.appendingPathComponent(name).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
        }
    }

    static func voicePackTier(_ directory: URL) -> ModelTier? {
        guard isValid(directory, for: .standard) else { return nil }
        struct Config: Decodable {
            struct Text: Decodable {
                let hidden_size: Int?
            }
            let text: Text?
        }
        let url = directory.appendingPathComponent("voice_config.json")
        guard let data = try? Data(contentsOf: url), let config = try? JSONDecoder().decode(Config.self, from: data) else {
            return .standard
        }
        return (config.text?.hidden_size ?? 1024) >= 2048 ? .pro : .standard
    }

    static func decoderBits(_ directory: URL) -> Int? {
        struct Config: Decodable {
            struct Quantization: Decodable {
                let decoder_bits: Int?
            }
            let quantization: Quantization?
        }
        let url = directory.appendingPathComponent("voice_config.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(Config.self, from: data))?.quantization?.decoder_bits
    }

    static func directorySize(_ directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func unzip(_ archive: URL, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, directory.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw LentoError(message: "解压模型失败")
        }
    }

    static func locate(_ item: ModelItem, in staging: URL) -> URL? {
        if isValid(staging, for: item) {
            return staging
        }
        let children = (try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? []
        return children.first { isValid($0, for: item) }
    }

    static func replaceDirectory(at destination: URL, with source: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            try manager.removeItem(at: destination)
        }
        try manager.moveItem(at: source, to: destination)
    }

    static func install(
        _ item: ModelItem,
        into destination: URL,
        progress: @escaping @Sendable (DownloadState) -> Void
    ) async throws {
        let manager = FileManager.default
        let root = destination.deletingLastPathComponent()
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent(".download-\(UUID().uuidString).zip")
        let staging = root.appendingPathComponent(".partial-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? manager.removeItem(at: archive)
            try? manager.removeItem(at: staging)
        }

        try await Downloader.download(from: item.archiveURL, to: archive) { received, total in
            progress(DownloadState(stage: .downloading, received: received, total: total > 0 ? total : item.archiveBytes))
        }
        try Task.checkCancellation()

        progress(DownloadState(stage: .verifying, received: item.archiveBytes, total: item.archiveBytes))
        guard try sha256(of: archive) == item.sha256 else {
            throw LentoError(message: "模型文件校验失败，已中止安装")
        }
        try Task.checkCancellation()

        progress(DownloadState(stage: .unpacking, received: item.archiveBytes, total: item.archiveBytes))
        try unzip(archive, to: staging)
        guard let unpacked = locate(item, in: staging) else {
            throw LentoError(message: "模型压缩包不完整")
        }
        try replaceDirectory(at: destination, with: unpacked)

        if item == .pro, decoderBits(destination) == 3 {
            try? await installProAdapter(into: destination)
        }
    }

    private static func installProAdapter(into packDirectory: URL) async throws {
        let manager = FileManager.default
        let root = packDirectory.deletingLastPathComponent()
        let archive = root.appendingPathComponent(".adapter-\(UUID().uuidString).zip")
        let staging = root.appendingPathComponent(".adapter-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? manager.removeItem(at: archive)
            try? manager.removeItem(at: staging)
        }
        try await Downloader.download(from: proAdapterURL, to: archive) { _, _ in }
        guard try sha256(of: archive) == proAdapterSHA256 else { return }
        try unzip(archive, to: staging)
        let adapters = packDirectory.appendingPathComponent("adapters", isDirectory: true)
        try manager.createDirectory(at: adapters, withIntermediateDirectories: true)
        for path in try manager.subpathsOfDirectory(atPath: staging.path) {
            let name = (path as NSString).lastPathComponent
            guard name.hasPrefix("acoustic_enc_r24.") || name == ".acoustic_enc_r24_version" else { continue }
            let target = adapters.appendingPathComponent(name)
            try? manager.removeItem(at: target)
            try manager.copyItem(at: staging.appendingPathComponent(path), to: target)
        }
    }
}

enum Downloader {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var task: URLSessionDownloadTask?
        var observation: NSKeyValueObservation?
        var lastReport = Date.distantPast

        func shouldReport() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            let now = Date()
            guard now.timeIntervalSince(lastReport) >= 0.1 else { return false }
            lastReport = now
            return true
        }
    }

    static func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let box = Box()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 30
                configuration.timeoutIntervalForResource = 3600
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                let session = URLSession(configuration: configuration)
                let task = session.downloadTask(with: url) { location, response, error in
                    defer { session.finishTasksAndInvalidate() }
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status), let location else {
                        continuation.resume(throwing: LentoError(message: "下载失败（HTTP \(status)）"))
                        return
                    }
                    do {
                        try? FileManager.default.removeItem(at: destination)
                        try FileManager.default.moveItem(at: location, to: destination)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                let observation = task.observe(\.countOfBytesReceived) { task, _ in
                    guard box.shouldReport() else { return }
                    progress(task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
                }
                box.lock.lock()
                box.task = task
                box.observation = observation
                box.lock.unlock()
                task.resume()
                if Task.isCancelled {
                    task.cancel()
                }
            }
        } onCancel: {
            box.lock.lock()
            let task = box.task
            box.lock.unlock()
            task?.cancel()
        }
    }
}

@MainActor
final class ModelManager: ObservableObject {
    @Published private(set) var installed: Set<ModelItem> = []
    @Published private(set) var importable: Set<ModelItem> = []
    @Published private(set) var downloads: [ModelItem: DownloadState] = [:]
    @Published private(set) var failures: [ModelItem: String] = [:]
    @Published private(set) var diskUsage: Int64 = 0
    @Published private(set) var importing = false

    private let settings: AppSettings
    private var tasks: [ModelItem: Task<Void, Never>] = [:]
    private var chimeSources: [ModelItem: URL] = [:]

    var onActiveModelChanged: (() -> Void)?

    init(settings: AppSettings) {
        self.settings = settings
        refresh()
    }

    var root: URL { AppPaths.modelsDirectory }

    func directory(for item: ModelItem) -> URL {
        root.appendingPathComponent(item.directoryName, isDirectory: true)
    }

    var activeTier: ModelTier? {
        let preferred = ModelItem(tier: settings.modelTier)
        if installed.contains(preferred) {
            return settings.modelTier
        }
        return ModelTier.allCases.first { installed.contains(ModelItem(tier: $0)) }
    }

    var activeModelDirectory: URL? {
        activeTier.map { directory(for: ModelItem(tier: $0)) }
    }

    var statusLine: String {
        guard let tier = activeTier else {
            return "还没有语音模型"
        }
        return "\(tier.title) · 已就绪"
    }

    func refresh() {
        installed = Set(ModelItem.allCases.filter { ModelFiles.isValid(directory(for: $0), for: $0) })
        diskUsage = ModelFiles.directorySize(root)
        scanChime()
    }

    func select(_ tier: ModelTier) {
        guard installed.contains(ModelItem(tier: tier)), settings.modelTier != tier else { return }
        settings.modelTier = tier
        onActiveModelChanged?()
    }

    func download(_ item: ModelItem) {
        guard tasks[item] == nil else { return }
        failures[item] = nil
        downloads[item] = DownloadState(total: item.archiveBytes)
        let destination = directory(for: item)
        tasks[item] = Task { [weak self] in
            do {
                try await ModelFiles.install(item, into: destination) { [weak self] state in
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

    func cancelDownload(_ item: ModelItem) {
        tasks[item]?.cancel()
    }

    func remove(_ item: ModelItem) {
        try? FileManager.default.removeItem(at: directory(for: item))
        refresh()
        onActiveModelChanged?()
    }

    func importFromChime() {
        guard !importing else { return }
        let plan = importable.compactMap { item in
            chimeSources[item].map { (item, $0, directory(for: item)) }
        }
        guard !plan.isEmpty else { return }
        importing = true
        Task { [weak self] in
            let failure: String? = await Task.detached(priority: .userInitiated) {
                let manager = FileManager.default
                do {
                    for (_, source, destination) in plan {
                        let staging = destination.deletingLastPathComponent()
                            .appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
                        try manager.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try manager.copyItem(at: source, to: staging)
                        try ModelFiles.replaceDirectory(at: destination, with: staging)
                    }
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            guard let self else { return }
            self.importing = false
            if let failure, let first = plan.first?.0 {
                self.failures[first] = failure
            }
            self.refresh()
            self.adoptInstalledTierIfNeeded()
            self.onActiveModelChanged?()
        }
    }

    func importFolder(_ source: URL) throws {
        let item: ModelItem
        if let tier = ModelFiles.voicePackTier(source) {
            item = ModelItem(tier: tier)
        } else if ModelFiles.isValid(source, for: .editTagger) {
            item = .editTagger
        } else {
            throw LentoError(message: "这个文件夹里没有完整的模型文件")
        }
        let destination = directory(for: item)
        let staging = root.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: staging)
        try ModelFiles.replaceDirectory(at: destination, with: staging)
        refresh()
        adoptInstalledTierIfNeeded()
        onActiveModelChanged?()
    }

    func revealInFinder() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([root])
    }

    private func finishDownload(_ item: ModelItem, failure: String?) {
        tasks[item] = nil
        downloads[item] = nil
        failures[item] = failure
        refresh()
        adoptInstalledTierIfNeeded()
        onActiveModelChanged?()
    }

    private func adoptInstalledTierIfNeeded() {
        if let tier = activeTier, tier != settings.modelTier {
            settings.modelTier = tier
        }
    }

    private func scanChime() {
        chimeSources = [:]
        let children = (try? FileManager.default.contentsOfDirectory(
            at: AppPaths.chimeModelsDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        for child in children {
            if child.lastPathComponent == ModelItem.editTagger.directoryName {
                if ModelFiles.isValid(child, for: .editTagger) {
                    chimeSources[.editTagger] = child
                }
            } else if let tier = ModelFiles.voicePackTier(child) {
                chimeSources[ModelItem(tier: tier)] = child
            }
        }
        importable = Set(chimeSources.keys).subtracting(installed)
    }
}
