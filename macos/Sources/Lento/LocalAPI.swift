import AVFoundation
import Combine
import Foundation
import Network

@MainActor
final class LocalAPIServer: ObservableObject {
    enum Status: Equatable {
        case off
        case starting
        case running(Int)
        case failed(String)
    }

    @Published private(set) var status: Status = .off

    private let settings: AppSettings
    private let models: ModelManager
    private let vocabulary: VocabularyStore
    private let engine = VoiceEngine()
    private let queue = TranscriptionQueue()
    private var server: HTTPServer?
    private var generation = 0
    private var subscription: AnyCancellable?

    init(settings: AppSettings, models: ModelManager, vocabulary: VocabularyStore) {
        self.settings = settings
        self.models = models
        self.vocabulary = vocabulary
    }

    func activate() {
        subscription = settings.$apiEnabled
            .combineLatest(settings.$apiPort)
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] enabled, port in
                self?.apply(enabled: enabled, port: port)
            }
    }

    func releaseModel() {
        engine.shutdown()
    }

    func shutdown() {
        subscription = nil
        server?.stop()
        server = nil
        engine.shutdown()
    }

    private func apply(enabled: Bool, port: Int) {
        server?.stop()
        server = nil
        generation += 1
        guard enabled else {
            status = .off
            return
        }
        guard AppSettings.apiPortRange.contains(port) else {
            status = .failed("端口需要在 \(AppSettings.apiPortRange.lowerBound) 到 \(AppSettings.apiPortRange.upperBound) 之间")
            return
        }
        let current = generation
        let api = TranscriptionAPI(engine: engine, queue: queue) { [weak self] in
            await self?.context()
        }
        do {
            let server = try HTTPServer(port: UInt16(port)) { request, responder in
                await api.handle(request, responder)
            } onState: { [weak self] state in
                let event: ListenerEvent? = switch state {
                case .ready: .ready
                case let .failed(error), let .waiting(error): .failed(Self.describe(error, port: port))
                default: nil
                }
                guard let event else { return }
                Task { @MainActor [weak self] in
                    self?.update(event, generation: current, port: port)
                }
            }
            status = .starting
            self.server = server
            server.start()
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private enum ListenerEvent: Sendable {
        case ready
        case failed(String)
    }

    private func update(_ event: ListenerEvent, generation: Int, port: Int) {
        guard generation == self.generation else { return }
        switch event {
        case .ready:
            status = .running(port)
        case let .failed(message):
            status = .failed(message)
            server?.stop()
            server = nil
        }
    }

    private nonisolated static func describe(_ error: NWError, port: Int) -> String {
        if case .posix(.EADDRINUSE) = error {
            return "端口 \(port) 已被其他程序占用，换一个试试"
        }
        return error.localizedDescription
    }

    private func context() -> TranscriptionAPI.Context {
        TranscriptionAPI.Context(
            modelID: models.activeTier.map(TranscriptionAPI.modelID),
            modelDirectory: models.activeModelDirectory,
            prompt: vocabulary.prompt,
            corrector: vocabulary.corrector,
            style: settings.style.engineStyle,
            insertSpaces: settings.spaceBetweenScripts
        )
    }
}

actor TranscriptionQueue {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
        defer { next() }
        try Task.checkCancellation()
        return try await work()
    }

    private func next() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

struct LocalAPIError: Error, Sendable {
    let status: Int
    let message: String
    var param: String?

    init(status: Int, message: String, param: String? = nil) {
        self.status = status
        self.message = message
        self.param = param
    }

    var type: String {
        status >= 500 ? "server_error" : "invalid_request_error"
    }

    func send(to responder: HTTPResponder) {
        responder.respond(status: status, contentType: "application/json", body: JSON.encode(envelope))
    }

    var envelope: Envelope {
        Envelope(error: Envelope.Detail(message: message, type: type, param: param, code: nil))
    }

    struct Envelope: Encodable {
        struct Detail: Encodable {
            let message: String
            let type: String
            let param: String?
            let code: String?

            enum CodingKeys: String, CodingKey {
                case message
                case type
                case param
                case code
            }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(message, forKey: .message)
                try container.encode(type, forKey: .type)
                try container.encode(param, forKey: .param)
                try container.encode(code, forKey: .code)
            }
        }

        let error: Detail
    }
}

private enum JSON {
    static func encode<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)) ?? Data("{}".utf8)
    }
}

struct TranscriptionAPI: Sendable {
    struct Context: Sendable {
        let modelID: String?
        let modelDirectory: URL?
        let prompt: String
        let corrector: VocabularyCorrector
        let style: OutputStyle
        let insertSpaces: Bool
    }

    private enum ResponseFormat: String {
        case json
        case text
        case verboseJSON = "verbose_json"
        case srt
        case vtt
    }

    static func modelID(_ tier: ModelTier) -> String {
        "lento-\(tier.rawValue)"
    }

    let engine: VoiceEngine
    let queue: TranscriptionQueue
    let context: @Sendable () async -> Context?

    func handle(_ request: HTTPRequest, _ responder: HTTPResponder) async {
        var path = request.path
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        switch path {
        case "/v1/audio/transcriptions":
            guard request.method == "POST" else {
                return LocalAPIError(status: 405, message: "Use POST for \(path).").send(to: responder)
            }
            await transcribe(request, responder)
        case "/v1/models":
            guard request.method == "GET" else {
                return LocalAPIError(status: 405, message: "Use GET for \(path).").send(to: responder)
            }
            await listModels(responder)
        case let path where path.hasPrefix("/v1/models/"):
            guard request.method == "GET" else {
                return LocalAPIError(status: 405, message: "Use GET for \(path).").send(to: responder)
            }
            await showModel(String(path.dropFirst("/v1/models/".count)), responder)
        case "/v1/audio/translations":
            LocalAPIError(status: 404, message: "Lento transcribes speech but does not translate it.").send(to: responder)
        default:
            LocalAPIError(status: 404, message: "Unknown endpoint \(request.method) \(request.path).").send(to: responder)
        }
    }

    private struct ModelObject: Encodable {
        let id: String
        var object = "model"
        var created = 0
        var ownedBy = "lento"

        enum CodingKeys: String, CodingKey {
            case id
            case object
            case created
            case ownedBy = "owned_by"
        }
    }

    private struct ModelList: Encodable {
        var object = "list"
        let data: [ModelObject]
    }

    private func listModels(_ responder: HTTPResponder) async {
        let id = await context()?.modelID
        let list = ModelList(data: id.map { [ModelObject(id: $0)] } ?? [])
        responder.respond(status: 200, contentType: "application/json", body: JSON.encode(list))
    }

    private func showModel(_ id: String, _ responder: HTTPResponder) async {
        guard let active = await context()?.modelID, active == id else {
            return LocalAPIError(status: 404, message: "The model '\(id)' does not exist.", param: "model").send(to: responder)
        }
        responder.respond(status: 200, contentType: "application/json", body: JSON.encode(ModelObject(id: active)))
    }

    private func transcribe(_ request: HTTPRequest, _ responder: HTTPResponder) async {
        let form: MultipartForm
        do {
            form = try MultipartForm(request)
        } catch let error as LocalAPIError {
            return error.send(to: responder)
        } catch {
            return LocalAPIError(status: 400, message: error.localizedDescription).send(to: responder)
        }
        guard let file = form.file("file"), !file.data.isEmpty else {
            return LocalAPIError(status: 400, message: "Upload the audio as a non-empty 'file' field.", param: "file").send(to: responder)
        }
        let rawFormat = form.value("response_format")?.lowercased() ?? ResponseFormat.json.rawValue
        guard let format = ResponseFormat(rawValue: rawFormat) else {
            return LocalAPIError(
                status: 400,
                message: "Unsupported response_format '\(rawFormat)'. Use json, text, verbose_json, srt or vtt.",
                param: "response_format"
            ).send(to: responder)
        }
        let stream = ["true", "1"].contains(form.value("stream")?.lowercased() ?? "") && (format == .json || format == .text)
        guard let context = await context(), let modelDirectory = context.modelDirectory else {
            return LocalAPIError(status: 503, message: "No speech model is installed. Download one in Lento's settings first.").send(to: responder)
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lento-api-\(UUID().uuidString)")
            .appendingPathExtension(AudioSniffer.fileExtension(for: file))
        do {
            try file.data.write(to: url)
        } catch {
            return LocalAPIError(status: 500, message: "Could not store the upload: \(error.localizedDescription)").send(to: responder)
        }
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        guard (try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio).isEmpty) == false else {
            return LocalAPIError(
                status: 400,
                message: "Could not read audio from '\(file.filename ?? "file")'. Supported formats include wav, mp3, m4a, aac, flac, aiff, caf, mp4 and mov.",
                param: "file"
            ).send(to: responder)
        }

        let prompt = [context.prompt, form.value("prompt") ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let config = TranscriptionRunner.Config(
            url: url,
            modelDirectory: modelDirectory,
            prompt: prompt,
            corrector: context.corrector,
            style: context.style,
            insertSpaces: context.insertSpaces
        )
        let progress = RunProgress()
        if stream {
            responder.startStream(contentType: "text/event-stream")
        }
        let segments: [TranscriptSegment]
        do {
            segments = try await queue.run { [engine] in
                try await TranscriptionRunner.run(config, engine: engine) { event in
                    switch event {
                    case let .duration(value):
                        progress.setDuration(value)
                    case let .segment(segment):
                        let delta = progress.append(segment.text)
                        if stream {
                            responder.write(Self.event(TextEvent(type: "transcript.text.delta", delta: delta)))
                        }
                    case .progress:
                        break
                    }
                }
            }
        } catch is CancellationError {
            return responder.close()
        } catch {
            let failure = LocalAPIError(status: 500, message: error.localizedDescription)
            if stream {
                responder.write(Self.event(failure.envelope))
                return responder.close()
            }
            return failure.send(to: responder)
        }

        let text = progress.text
        let duration = progress.duration ?? segments.last?.end ?? 0
        let usage = Usage(seconds: Int(duration.rounded(.up)))
        if stream {
            responder.write(Self.event(TextEvent(type: "transcript.text.done", text: text, usage: usage)))
            return responder.close()
        }
        switch format {
        case .json:
            respond(responder, json: TranscriptionBody(text: text, usage: usage))
        case .text:
            respond(responder, text: text + "\n", type: "text/plain")
        case .verboseJSON:
            respond(responder, json: VerboseBody(
                language: form.value("language") ?? "auto",
                duration: (duration * 100).rounded() / 100,
                text: text,
                segments: segments.enumerated().map { VerboseBody.Segment(id: $0.offset, segment: $0.element) },
                usage: usage
            ))
        case .srt:
            respond(responder, text: Subtitles.srt(segments), type: "application/x-subrip")
        case .vtt:
            respond(responder, text: Subtitles.vtt(segments), type: "text/vtt")
        }
    }

    private func respond<T: Encodable>(_ responder: HTTPResponder, json value: T) {
        responder.respond(status: 200, contentType: "application/json", body: JSON.encode(value))
    }

    private func respond(_ responder: HTTPResponder, text: String, type: String) {
        responder.respond(status: 200, contentType: "\(type); charset=utf-8", body: Data(text.utf8))
    }

    private static func event<T: Encodable>(_ value: T) -> Data {
        Data("data: ".utf8) + JSON.encode(value) + Data("\n\n".utf8)
    }

    private struct Usage: Encodable {
        var type = "duration"
        let seconds: Int
    }

    private struct TranscriptionBody: Encodable {
        let text: String
        let usage: Usage
    }

    private struct TextEvent: Encodable {
        let type: String
        var delta: String?
        var text: String?
        var usage: Usage?
    }

    private struct VerboseBody: Encodable {
        struct Segment: Encodable {
            let id: Int
            let seek: Int
            let start: Double
            let end: Double
            let text: String
            var tokens: [Int] = []
            var temperature = 0.0
            var avgLogprob = 0.0
            var compressionRatio = 0.0
            var noSpeechProb = 0.0

            init(id: Int, segment: TranscriptSegment) {
                self.id = id
                seek = Int((segment.start * 100).rounded())
                start = (segment.start * 100).rounded() / 100
                end = (segment.end * 100).rounded() / 100
                text = segment.text
            }

            enum CodingKeys: String, CodingKey {
                case id
                case seek
                case start
                case end
                case text
                case tokens
                case temperature
                case avgLogprob = "avg_logprob"
                case compressionRatio = "compression_ratio"
                case noSpeechProb = "no_speech_prob"
            }
        }

        var task = "transcribe"
        let language: String
        let duration: Double
        let text: String
        let segments: [Segment]
        let usage: Usage
    }
}

private final class RunProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var joined = ""
    private var total: TimeInterval?

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return joined
    }

    var duration: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return total
    }

    func setDuration(_ value: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        total = value > 0 ? value : nil
    }

    func append(_ piece: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let delta: String
        if joined.isEmpty {
            delta = piece
        } else if let last = joined.last, let first = piece.first,
                  last.isASCII, !last.isWhitespace, first.isASCII, first.isLetter || first.isNumber {
            delta = " " + piece
        } else {
            delta = piece
        }
        joined += delta
        return delta
    }
}

private struct MultipartForm {
    struct Part {
        let name: String
        let filename: String?
        let contentType: String?
        let data: Data
    }

    let parts: [Part]

    init(_ request: HTTPRequest) throws {
        let contentType = request.header("content-type") ?? ""
        guard contentType.lowercased().hasPrefix("multipart/form-data") else {
            throw LocalAPIError(status: 400, message: "Send the request as multipart/form-data.")
        }
        guard let boundary = Self.parameters(contentType)["boundary"], !boundary.isEmpty else {
            throw LocalAPIError(status: 400, message: "The multipart boundary is missing.")
        }
        guard let parts = Self.parse(request.body, boundary: boundary) else {
            throw LocalAPIError(status: 400, message: "The multipart body is malformed.")
        }
        self.parts = parts
    }

    func file(_ name: String) -> Part? {
        parts.first { $0.name == name && $0.filename != nil } ?? parts.first { $0.name == name }
    }

    func value(_ name: String) -> String? {
        parts.first { $0.name == name && $0.filename == nil }
            .map { String(decoding: $0.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func parse(_ body: Data, boundary: String) -> [Part]? {
        let delimiter = Data("--\(boundary)".utf8)
        let lineBreak = Data("\r\n".utf8)
        let headEnd = Data("\r\n\r\n".utf8)
        let closing = Data("--".utf8)
        guard var cursor = body.range(of: delimiter)?.upperBound else { return nil }
        var parts: [Part] = []
        while true {
            if body[cursor...].starts(with: closing) {
                return parts
            }
            guard let lineEnd = body.range(of: lineBreak, in: cursor..<body.endIndex),
                  let head = body.range(of: headEnd, in: lineEnd.lowerBound..<body.endIndex)
            else { return nil }
            let headers = lineEnd.upperBound < head.lowerBound
                ? String(decoding: body[lineEnd.upperBound..<head.lowerBound], as: UTF8.self)
                : ""
            guard let next = body.range(of: lineBreak + delimiter, in: head.upperBound..<body.endIndex) else { return nil }
            var fields: [String: String] = [:]
            for line in headers.components(separatedBy: "\r\n") {
                guard let colon = line.firstIndex(of: ":") else { continue }
                fields[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                    line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let disposition = parameters(fields["content-disposition"] ?? "")
            if let name = disposition["name"] {
                parts.append(Part(
                    name: name,
                    filename: disposition["filename"],
                    contentType: fields["content-type"],
                    data: Data(body[head.upperBound..<next.lowerBound])
                ))
            }
            cursor = next.upperBound
        }
    }

    private static func parameters(_ header: String) -> [String: String] {
        var segments: [String] = []
        var current = ""
        var quoted = false
        for character in header {
            if character == "\"" {
                quoted.toggle()
            } else if character == ";", !quoted {
                segments.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        segments.append(current)
        var result: [String: String] = [:]
        for segment in segments.dropFirst() {
            guard let equals = segment.firstIndex(of: "=") else { continue }
            let key = segment[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            result[key] = segment[segment.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        }
        return result
    }
}

private enum AudioSniffer {
    static func fileExtension(for part: MultipartForm.Part) -> String {
        if let sniffed = sniff(part.data) {
            return sniffed
        }
        if let name = part.filename {
            let ext = (name as NSString).pathExtension.lowercased()
            if !ext.isEmpty {
                return ext
            }
        }
        switch part.contentType?.lowercased().split(separator: ";").first.map(String.init) ?? "" {
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/m4a", "audio/x-m4a", "audio/aac": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/ogg": return "ogg"
        case "audio/webm", "video/webm": return "webm"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        default: return "wav"
        }
    }

    private static func sniff(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        guard bytes.count >= 12 else { return nil }
        func ascii(_ range: Range<Int>) -> String {
            String(decoding: bytes[range], as: UTF8.self)
        }
        if ascii(0..<4) == "RIFF", ascii(8..<12) == "WAVE" { return "wav" }
        if ascii(0..<4) == "FORM", ascii(8..<12) == "AIFF" || ascii(8..<12) == "AIFC" { return "aiff" }
        if ascii(0..<4) == "fLaC" { return "flac" }
        if ascii(0..<4) == "caff" { return "caf" }
        if ascii(0..<4) == "OggS" { return "ogg" }
        if bytes[0..<4] == [0x1A, 0x45, 0xDF, 0xA3] { return "webm" }
        if ascii(0..<3) == "ID3" || (bytes[0] == 0xFF && bytes[1] & 0xE0 == 0xE0 && bytes[1] & 0x06 != 0) { return "mp3" }
        if ascii(4..<8) == "ftyp" {
            return ascii(8..<12) == "qt  " ? "mov" : "m4a"
        }
        if bytes[0] == 0xFF, bytes[1] & 0xF6 == 0xF0 { return "aac" }
        return nil
    }
}
