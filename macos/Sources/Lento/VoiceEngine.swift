import CLentoCore
import Foundation

struct VoiceSnapshot: Decodable, Sendable {
    enum State: String, Decodable, Sendable {
        case idle
        case recording
        case finishing
        case done
        case cancelled
    }

    struct Trace: Decodable, Sendable {
        let pass1Draft: String?

        enum CodingKeys: String, CodingKey {
            case pass1Draft = "pass1_draft"
        }
    }

    let state: State
    let text: String
    let level: Float
    let elapsedMs: UInt64
    let busy: Bool
    let error: String?
    let limitReached: Bool
    let commitChunks: [String]
    let noop: Bool
    let debug: Trace?

    enum CodingKeys: String, CodingKey {
        case state
        case text
        case level
        case elapsedMs = "elapsed_ms"
        case busy
        case error
        case limitReached = "limit_reached"
        case commitChunks = "commit_chunks"
        case noop
        case debug
    }
}

final class VoiceEngine: @unchecked Sendable {
    private static let flushChunk = 16_000

    private let handle: OpaquePointer
    private let lock = NSLock()
    private var ready = false
    private var stopRequested = false
    private var pending: [Float] = []

    init() {
        guard let handle = lento_voice_new() else {
            fatalError("lento_voice_new returned null")
        }
        self.handle = handle
    }

    deinit {
        lento_voice_free(handle)
    }

    func start(
        modelDirectory: URL,
        prompt: String,
        livePreview: Bool,
        maxSeconds: UInt64,
        style: OutputStyle
    ) throws {
        guard let executable = Bundle.main.executablePath else {
            throw LentoError(message: "找不到 Lento 的可执行文件")
        }
        reset()
        let failure = lento_voice_start(
            handle,
            executable,
            modelDirectory.path,
            prompt,
            livePreview,
            maxSeconds,
            style.rawValue
        )
        if let failure {
            let message = String(cString: failure)
            lento_string_free(failure)
            throw LentoError(message: message)
        }
    }

    func push(_ samples: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        if ready {
            forward(samples[...])
        } else {
            pending.append(contentsOf: samples)
        }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        if ready {
            lento_voice_stop(handle)
        } else {
            stopRequested = true
        }
    }

    func cancel() {
        reset()
        lento_voice_cancel(handle)
    }

    func end() {
        reset()
        lento_voice_end(handle)
    }

    func shutdown() {
        reset()
        lento_voice_shutdown(handle)
    }

    func snapshot() -> VoiceSnapshot? {
        guard let raw = lento_voice_snapshot(handle) else { return nil }
        defer { lento_string_free(raw) }
        let data = Data(bytes: raw, count: strlen(raw))
        guard let snapshot = try? JSONDecoder().decode(VoiceSnapshot.self, from: data) else { return nil }
        if snapshot.state == .recording, !snapshot.busy {
            releasePending()
        }
        return snapshot
    }

    private func reset() {
        lock.lock()
        defer { lock.unlock() }
        ready = false
        stopRequested = false
        pending.removeAll(keepingCapacity: true)
    }

    private func releasePending() {
        lock.lock()
        defer { lock.unlock() }
        guard !ready else { return }
        ready = true
        var index = 0
        while index < pending.count {
            let end = min(pending.count, index + Self.flushChunk)
            forward(pending[index..<end])
            index = end
        }
        pending.removeAll(keepingCapacity: true)
        if stopRequested {
            stopRequested = false
            lento_voice_stop(handle)
        }
    }

    private func forward(_ samples: ArraySlice<Float>) {
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            lento_voice_push_pcm(handle, base, buffer.count)
        }
    }
}

enum TranscriptJoin {
    private static let spacedPunctuation: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "%"]

    static func join(_ existing: String, _ next: String) -> String {
        existing + separator(existing, next) + next
    }

    static func separator(_ existing: String, _ next: String) -> String {
        guard let last = existing.last, let first = next.first,
              first.isASCII, first.isLetter || first.isNumber,
              last.isASCII, last.isLetter || last.isNumber || spacedPunctuation.contains(last)
        else { return "" }
        return " "
    }
}

enum ScriptSpacing {
    private static let cjk = "\\u3400-\\u4DBF\\u4E00-\\u9FFF"
    private static let latin = "A-Za-z0-9"

    static func apply(_ text: String, insertSpaces: Bool) -> String {
        if insertSpaces {
            return text
                .replacing(pattern: "(?<=[\(cjk)])(?=[\(latin)])", with: " ")
                .replacing(pattern: "(?<=[\(latin)])(?=[\(cjk)])", with: " ")
        }
        return text
            .replacing(pattern: "(?<=[\(cjk)]) +(?=[\(latin)])", with: "")
            .replacing(pattern: "(?<=[\(latin)]) +(?=[\(cjk)])", with: "")
    }
}

private extension String {
    func replacing(pattern: String, with replacement: String) -> String {
        replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }
}
