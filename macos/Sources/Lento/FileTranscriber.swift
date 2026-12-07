import AppKit
import AVFoundation
import UniformTypeIdentifiers

struct TranscriptSegment: Codable, Hashable, Sendable {
    let start: TimeInterval
    let end: TimeInterval
    let text: String
}

struct TranscriptRewrite: Codable, Sendable {
    enum Status: String, Codable, Sendable {
        case running
        case done
        case failed
        case cancelled
    }

    let styleID: UUID
    let styleName: String
    var text: String
    var status: Status
    var completed: Int
    var total: Int
    var error: String?
}

struct TranscriptJob: Codable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        case queued
        case running
        case done
        case failed
        case cancelled
    }

    let id: UUID
    let fileName: String
    let path: String
    let addedAt: Date
    var status: Status
    var progress: Double
    var duration: TimeInterval
    var segments: [TranscriptSegment]
    var error: String?
    var rewrite: TranscriptRewrite?

    var fullText: String {
        segments.map(\.text).joined(separator: "\n\n")
    }

    var isActive: Bool {
        status == .queued || status == .running
    }
}

enum TranscriptFormat: String, CaseIterable, Identifiable, Sendable {
    case txt
    case md
    case srt

    var id: String { rawValue }

    var contentType: UTType {
        switch self {
        case .txt: .plainText
        case .md: UTType(filenameExtension: "md") ?? .plainText
        case .srt: UTType(filenameExtension: "srt") ?? .plainText
        }
    }

    func render(_ job: TranscriptJob) -> String {
        switch self {
        case .txt:
            return job.fullText + "\n"
        case .md:
            let body = job.segments
                .map { "**[\(Formatters.clock($0.start))]** \($0.text)" }
                .joined(separator: "\n\n")
            return "# \(job.fileName)\n\n\(body)\n"
        case .srt:
            return Subtitles.srt(job.segments)
        }
    }
}

enum Subtitles {
    private struct Cue {
        let start: TimeInterval
        let end: TimeInterval
        let text: String
    }

    static func srt(_ segments: [TranscriptSegment]) -> String {
        cues(for: segments).enumerated()
            .map { index, cue in "\(index + 1)\n\(timing(cue, separator: ","))\n\(cue.text)\n" }
            .joined(separator: "\n")
    }

    static func vtt(_ segments: [TranscriptSegment]) -> String {
        let cues = cues(for: segments).map { cue in "\(timing(cue, separator: "."))\n\(cue.text)\n" }
        return (["WEBVTT\n"] + cues).joined(separator: "\n")
    }

    private static func cues(for segments: [TranscriptSegment]) -> [Cue] {
        var cues: [Cue] = []
        for segment in segments {
            let sentences = split(segment.text)
            let total = max(1, sentences.reduce(0) { $0 + $1.count })
            let span = max(0.2, segment.end - segment.start)
            var cursor = segment.start
            for sentence in sentences {
                let length = span * Double(sentence.count) / Double(total)
                let end = min(segment.end, cursor + length)
                cues.append(Cue(start: cursor, end: max(end, cursor + 0.2), text: sentence))
                cursor = end
            }
        }
        return cues
    }

    private static func split(_ text: String) -> [String] {
        let terminators: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "\n"]
        var sentences: [String] = []
        var current = ""
        for character in text {
            if character != "\n" {
                current.append(character)
            }
            if terminators.contains(character) {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    sentences.append(trimmed)
                }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty {
            sentences.append(rest)
        }
        return sentences
    }

    private static func timing(_ cue: Cue, separator: String) -> String {
        "\(stamp(cue.start, separator: separator)) --> \(stamp(cue.end, separator: separator))"
    }

    private static func stamp(_ seconds: TimeInterval, separator: String) -> String {
        let millis = Int((max(0, seconds) * 1000).rounded())
        return String(
            format: "%02d:%02d:%02d%@%03d",
            millis / 3_600_000,
            (millis / 60000) % 60,
            (millis / 1000) % 60,
            separator,
            millis % 1000
        )
    }
}

enum TranscriptionRunner {
    struct Config: Sendable {
        let url: URL
        let modelDirectory: URL
        let prompt: String
        let corrector: VocabularyCorrector
        let style: OutputStyle
        let insertSpaces: Bool
    }

    enum Event: Sendable {
        case duration(TimeInterval)
        case progress(Double)
        case segment(TranscriptSegment)
    }

    private static let sampleRate = 16_000
    private static let minChunk = sampleRate * 10
    private static let maxChunk = sampleRate * 24
    private static let frame = 320
    private static let quietFrames = 15

    static func run(
        _ config: Config,
        engine: SharedVoiceEngine,
        report: @escaping @Sendable (Event) -> Void
    ) async throws -> [TranscriptSegment] {
        let asset = AVURLAsset(url: config.url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw LentoError(message: "这个文件里没有音轨")
        }
        let duration = try await asset.load(.duration).seconds
        report(.duration(duration.isFinite ? duration : 0))

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw LentoError(message: "无法读取这个文件的音频")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw LentoError(message: reader.error?.localizedDescription ?? "无法读取这个文件的音频")
        }
        defer {
            reader.cancelReading()
        }

        var segments: [TranscriptSegment] = []
        var pending: [Float] = []
        var offset = 0
        var resampler: Resampler?

        func flush(upTo count: Int) async throws {
            let chunk = Array(pending[..<count])
            pending.removeFirst(count)
            let start = Double(offset) / Double(sampleRate)
            offset += count
            let end = Double(offset) / Double(sampleRate)
            if hasSpeech(chunk) {
                let text = try await transcribe(chunk, config: config, engine: engine)
                if !text.isEmpty {
                    let segment = TranscriptSegment(start: start, end: end, text: text)
                    segments.append(segment)
                    report(.segment(segment))
                }
            }
            if duration.isFinite, duration > 0 {
                report(.progress(min(1, end / duration)))
            }
        }

        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length >= MemoryLayout<Float>.size else { continue }
            var samples = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            let status = samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            let converter = try resampler ?? Resampler(source: buffer, targetRate: Double(sampleRate))
            resampler = converter
            pending.append(contentsOf: try converter.push(samples))
            while pending.count >= maxChunk {
                try await flush(upTo: cutIndex(in: pending))
            }
        }
        if reader.status == .failed {
            throw LentoError(message: reader.error?.localizedDescription ?? "读取音频时出错")
        }
        if let resampler {
            pending.append(contentsOf: try resampler.finish())
        }
        if pending.count > sampleRate / 4 {
            try await flush(upTo: pending.count)
        }
        report(.progress(1))
        return segments
    }

    private static func transcribe(_ chunk: [Float], config: Config, engine: SharedVoiceEngine) async throws -> String {
        while true {
            try Task.checkCancellation()
            let lease = try await engine.acquire(priority: .normal)
            if let text = try await runChunk(chunk, config: config, lease: lease) {
                return text
            }
        }
    }

    private static func runChunk(_ chunk: [Float], config: Config, lease: VoiceLease) async throws -> String? {
        defer {
            lease.release()
        }
        if Task.isCancelled || lease.isReleased {
            throw CancellationError()
        }
        if lease.isPreempted {
            return nil
        }
        do {
            try lease.start(
                modelDirectory: config.modelDirectory,
                prompt: config.prompt,
                livePreview: false,
                maxSeconds: 60,
                style: config.style
            )
        } catch {
            if Task.isCancelled || lease.isReleased {
                throw CancellationError()
            }
            if lease.isPreempted {
                lease.cancel()
                lease.end()
                return nil
            }
            throw error
        }
        var index = 0
        while index < chunk.count {
            if Task.isCancelled || lease.isReleased {
                lease.cancel()
                lease.end()
                throw CancellationError()
            }
            if lease.isPreempted {
                lease.cancel()
                lease.end()
                return nil
            }
            let end = min(chunk.count, index + sampleRate)
            lease.push(Array(chunk[index..<end]))
            index = end
        }
        lease.stop()

        var collected = ""
        let deadline = Date().addingTimeInterval(240)
        while true {
            if Task.isCancelled || lease.isReleased {
                lease.cancel()
                lease.end()
                throw CancellationError()
            }
            if lease.isPreempted {
                lease.cancel()
                lease.end()
                return nil
            }
            try? await Task.sleep(for: .milliseconds(30))
            if Task.isCancelled || lease.isReleased {
                lease.cancel()
                lease.end()
                throw CancellationError()
            }
            if lease.isPreempted {
                lease.cancel()
                lease.end()
                return nil
            }
            guard let snapshot = lease.snapshot() else {
                if lease.isReleased {
                    throw CancellationError()
                }
                if Date() > deadline {
                    lease.cancel()
                    lease.end()
                    throw LentoError(message: "转写超时，请重试")
                }
                continue
            }
            for piece in snapshot.commitChunks {
                collected = TranscriptJoin.join(collected, piece)
            }
            switch snapshot.state {
            case .done:
                lease.end()
                let text = TranscriptJoin.join(collected, snapshot.noop ? "" : snapshot.text)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty, let error = snapshot.error {
                    throw LentoError(message: error)
                }
                return ScriptSpacing.apply(config.corrector.apply(text), insertSpaces: config.insertSpaces)
            case .cancelled, .idle:
                lease.end()
                if Task.isCancelled || lease.isReleased {
                    throw CancellationError()
                }
                if lease.isPreempted {
                    return nil
                }
                throw CancellationError()
            case .recording, .finishing:
                if Date() > deadline {
                    lease.cancel()
                    lease.end()
                    throw LentoError(message: "转写超时，请重试")
                }
            }
        }
    }

    private static func hasSpeech(_ samples: [Float]) -> Bool {
        var index = 0
        var loudFrames = 0
        while index + frame <= samples.count {
            var energy: Float = 0
            for sample in samples[index..<(index + frame)] {
                energy += sample * sample
            }
            if (energy / Float(frame)).squareRoot() > 0.004 {
                loudFrames += 1
                if loudFrames >= 5 {
                    return true
                }
            }
            index += frame
        }
        return false
    }

    private static func cutIndex(in samples: [Float]) -> Int {
        let first = minChunk / frame
        let last = min(samples.count, maxChunk) / frame
        guard last - first > quietFrames else { return min(samples.count, maxChunk) }
        var energies = [Float](repeating: 0, count: last - first)
        for position in 0..<energies.count {
            let base = (first + position) * frame
            var energy: Float = 0
            for sample in samples[base..<(base + frame)] {
                energy += sample * sample
            }
            energies[position] = energy
        }
        var running = energies[..<quietFrames].reduce(0, +)
        var best = running
        var bestStart = 0
        for start in 1...(energies.count - quietFrames) {
            running += energies[start + quietFrames - 1] - energies[start - 1]
            if running <= best {
                best = running
                bestStart = start
            }
        }
        return (first + bestStart + quietFrames / 2) * frame
    }
}

private final class Resampler {
    private static let block = 4096

    private let input: AVAudioFormat
    private let output: AVAudioFormat
    private let converter: AVAudioConverter?
    private var backlog: [Float] = []

    init(source buffer: CMSampleBuffer, targetRate: Double) throws {
        guard let description = CMSampleBufferGetFormatDescription(buffer),
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              stream.mSampleRate > 0,
              let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: stream.mSampleRate, channels: 1, interleaved: false),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetRate, channels: 1, interleaved: false)
        else {
            throw LentoError(message: "无法读取这个文件的音频")
        }
        self.input = input
        self.output = output
        if stream.mSampleRate == targetRate {
            converter = nil
        } else if let converter = AVAudioConverter(from: input, to: output) {
            self.converter = converter
        } else {
            throw LentoError(message: "无法转换这个文件的采样率")
        }
    }

    func push(_ samples: [Float]) throws -> [Float] {
        guard converter != nil else { return samples }
        backlog.append(contentsOf: samples)
        var converted: [Float] = []
        var start = 0
        while backlog.count - start >= Self.block {
            converted += try convert(backlog[start..<(start + Self.block)], ending: false)
            start += Self.block
        }
        backlog.removeFirst(start)
        return converted
    }

    func finish() throws -> [Float] {
        guard converter != nil else { return [] }
        let rest = backlog
        backlog = []
        return try convert(rest[...], ending: true)
    }

    private func convert(_ samples: ArraySlice<Float>, ending: Bool) throws -> [Float] {
        guard let converter else { return Array(samples) }
        var source: AVAudioPCMBuffer?
        if !samples.isEmpty {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count)),
                  let channel = buffer.floatChannelData?[0]
            else { throw LentoError(message: "无法转换这个文件的采样率") }
            samples.withUnsafeBufferPointer { pointer in
                if let base = pointer.baseAddress {
                    channel.update(from: base, count: pointer.count)
                }
            }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            source = buffer
        }
        let capacity = AVAudioFrameCount((Double(Self.block) * output.sampleRate / input.sampleRate).rounded(.up)) + 1024
        var converted: [Float] = []
        while true {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
                throw LentoError(message: "无法转换这个文件的采样率")
            }
            var failure: NSError?
            let status = converter.convert(to: buffer, error: &failure) { _, inputStatus in
                if let next = source {
                    source = nil
                    inputStatus.pointee = .haveData
                    return next
                }
                inputStatus.pointee = ending ? .endOfStream : .noDataNow
                return nil
            }
            if let channel = buffer.floatChannelData?[0] {
                converted.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            }
            switch status {
            case .haveData:
                continue
            case .inputRanDry, .endOfStream:
                return converted
            case .error:
                throw LentoError(message: failure?.localizedDescription ?? "无法转换这个文件的采样率")
            @unknown default:
                return converted
            }
        }
    }
}

@MainActor
final class FileTranscriber: ObservableObject {
    static let supportedTypes: [UTType] = [.audio, .movie]

    @Published private(set) var jobs: [TranscriptJob] = []

    private let settings: AppSettings
    private let models: ModelManager
    private let vocabulary: VocabularyStore
    private let rewriter: Rewriter
    private let engine: SharedVoiceEngine
    private let fileURL = AppPaths.supportDirectory.appendingPathComponent("transcripts.json")
    private var runningTask: Task<Void, Never>?
    private var runningJobID: UUID?
    private var rewriteTasks: [UUID: Task<Void, Never>] = [:]
    private var rewriteRuns: [UUID: UUID] = [:]

    init(
        settings: AppSettings,
        models: ModelManager,
        vocabulary: VocabularyStore,
        rewriter: Rewriter,
        engine: SharedVoiceEngine
    ) {
        self.settings = settings
        self.models = models
        self.vocabulary = vocabulary
        self.rewriter = rewriter
        self.engine = engine
        var stored = JSONFile.load([TranscriptJob].self, from: fileURL) ?? []
        for index in stored.indices {
            if stored[index].isActive {
                stored[index].status = .cancelled
            }
            if stored[index].rewrite?.status == .running {
                stored[index].rewrite?.status = .cancelled
            }
        }
        jobs = stored
    }

    func add(_ urls: [URL]) {
        let accepted = urls.filter { url in
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return Self.supportedTypes.contains { type.conforms(to: $0) }
        }
        guard !accepted.isEmpty else { return }
        let added = accepted.map { url in
            TranscriptJob(
                id: UUID(),
                fileName: url.lastPathComponent,
                path: url.path,
                addedAt: Date(),
                status: .queued,
                progress: 0,
                duration: 0,
                segments: [],
                error: nil
            )
        }
        jobs.insert(contentsOf: added, at: 0)
        save()
        startNextIfIdle()
    }

    func cancel(_ id: UUID) {
        if runningJobID == id {
            runningTask?.cancel()
            return
        }
        update(id) { job in
            if job.status == .queued {
                job.status = .cancelled
            }
        }
        save()
    }

    func remove(_ id: UUID) {
        if runningJobID == id {
            runningTask?.cancel()
        }
        forgetRewrite(id)
        jobs.removeAll { $0.id == id }
        save()
    }

    func retry(_ id: UUID) {
        forgetRewrite(id)
        update(id) { job in
            guard !job.isActive else { return }
            job.status = .queued
            job.progress = 0
            job.segments = []
            job.error = nil
            job.rewrite = nil
        }
        save()
        startNextIfIdle()
    }

    func rewrite(_ id: UUID, with style: WritingStyle) {
        guard let job = jobs.first(where: { $0.id == id }), !job.segments.isEmpty else { return }
        forgetRewrite(id)
        let run = UUID()
        rewriteRuns[id] = run
        let chunks = Self.chunks(job.segments.map(\.text), limit: rewriter.chunkLimit)
        update(id) { job in
            job.rewrite = TranscriptRewrite(
                styleID: style.id,
                styleName: style.name,
                text: "",
                status: .running,
                completed: 0,
                total: chunks.count,
                error: nil
            )
        }
        save()
        rewriteTasks[id] = Task { [weak self, rewriter] in
            var finished: [String] = []
            var status = TranscriptRewrite.Status.done
            var failure: String?
            do {
                for chunk in chunks {
                    let output = try await rewriter.rewrite(chunk, instruction: style.prompt) { partial in
                        guard let self, self.rewriteRuns[id] == run else { return }
                        self.update(id) { job in
                            job.rewrite?.text = (finished + [partial]).joined(separator: "\n\n")
                        }
                    }
                    finished.append(output)
                    guard let self, self.rewriteRuns[id] == run else { return }
                    self.update(id) { job in
                        job.rewrite?.text = finished.joined(separator: "\n\n")
                        job.rewrite?.completed = finished.count
                    }
                }
            } catch is CancellationError {
                status = .cancelled
            } catch {
                status = .failed
                failure = error.localizedDescription
            }
            guard let self, self.rewriteRuns[id] == run else { return }
            self.update(id) { job in
                job.rewrite?.text = finished.joined(separator: "\n\n")
                job.rewrite?.status = status
                job.rewrite?.error = failure
            }
            self.rewriteTasks[id] = nil
            self.rewriteRuns[id] = nil
            self.save()
        }
    }

    func cancelRewrite(_ id: UUID) {
        rewriteTasks[id]?.cancel()
    }

    func discardRewrite(_ id: UUID) {
        forgetRewrite(id)
        update(id) { $0.rewrite = nil }
        save()
    }

    private func forgetRewrite(_ id: UUID) {
        rewriteTasks.removeValue(forKey: id)?.cancel()
        rewriteRuns[id] = nil
    }

    func exportRewrite(_ job: TranscriptJob, as format: TranscriptFormat) {
        guard let rewrite = job.rewrite, !rewrite.text.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        let stem = (job.fileName as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(stem)（\(rewrite.styleName)）.\(format.rawValue)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? (rewrite.text + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private static func chunks(_ texts: [String], limit: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for text in texts where !text.isEmpty {
            if !current.isEmpty, current.count + text.count > limit {
                chunks.append(current)
                current = ""
            }
            current = current.isEmpty ? text : "\(current)\n\n\(text)"
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    func export(_ job: TranscriptJob, as format: TranscriptFormat) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        let stem = (job.fileName as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(stem).\(format.rawValue)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? format.render(job).write(to: url, atomically: true, encoding: .utf8)
    }

    func stopAll() {
        runningTask?.cancel()
        rewriteTasks.values.forEach { $0.cancel() }
    }

    private func startNextIfIdle() {
        guard runningJobID == nil, let job = jobs.last(where: { $0.status == .queued }) else { return }
        let id = job.id
        guard let modelDirectory = models.activeModelDirectory else {
            update(id) { job in
                job.status = .failed
                job.error = "还没有语音模型，先到「模型」里下载一个"
            }
            save()
            startNextIfIdle()
            return
        }
        guard FileManager.default.fileExists(atPath: job.path) else {
            update(id) { job in
                job.status = .failed
                job.error = "找不到原文件，可能已被移动或删除"
            }
            save()
            startNextIfIdle()
            return
        }

        runningJobID = id
        update(id) { $0.status = .running }
        let config = TranscriptionRunner.Config(
            url: URL(fileURLWithPath: job.path),
            modelDirectory: modelDirectory,
            prompt: vocabulary.prompt,
            corrector: vocabulary.corrector,
            style: settings.style.engineStyle,
            insertSpaces: settings.spaceBetweenScripts
        )
        runningTask = Task { [weak self, engine] in
            let outcome: Result<[TranscriptSegment], Error>
            do {
                let segments = try await TranscriptionRunner.run(config, engine: engine) { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.apply(event, to: id)
                    }
                }
                outcome = .success(segments)
            } catch {
                outcome = .failure(error)
            }
            self?.finish(id, outcome: outcome)
        }
    }

    private func apply(_ event: TranscriptionRunner.Event, to id: UUID) {
        guard runningJobID == id else { return }
        update(id) { job in
            switch event {
            case let .duration(value):
                job.duration = value
            case let .progress(value):
                job.progress = max(job.progress, value)
            case let .segment(segment):
                job.segments.append(segment)
            }
        }
    }

    private func finish(_ id: UUID, outcome: Result<[TranscriptSegment], Error>) {
        runningJobID = nil
        runningTask = nil
        update(id) { job in
            switch outcome {
            case let .success(segments):
                job.segments = segments
                job.progress = 1
                if segments.isEmpty {
                    job.status = .failed
                    job.error = "没有在这个文件里听到说话声"
                } else {
                    job.status = .done
                }
            case let .failure(error):
                if error is CancellationError {
                    job.status = .cancelled
                } else {
                    job.status = .failed
                    job.error = error.localizedDescription
                }
            }
        }
        save()
        startNextIfIdle()
    }

    private func update(_ id: UUID, _ change: (inout TranscriptJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    private func save() {
        JSONFile.save(jobs, to: fileURL)
    }
}
