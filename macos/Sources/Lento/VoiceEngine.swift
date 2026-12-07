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

enum VoiceLeasePriority: Int, Comparable, Sendable {
    case normal = 0
    case high = 1

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

final class VoiceLease: @unchecked Sendable {
    let priority: VoiceLeasePriority

    private let coordinator: SharedVoiceEngine
    private let state: SharedVoiceEngine.LeaseState

    fileprivate init(coordinator: SharedVoiceEngine, state: SharedVoiceEngine.LeaseState) {
        priority = state.priority
        self.coordinator = coordinator
        self.state = state
    }

    deinit {
        coordinator.release(state: state)
    }

    var isPreempted: Bool {
        coordinator.isPreempted(state: state)
    }

    var isReleased: Bool {
        coordinator.isReleased(state: state)
    }

    func start(
        modelDirectory: URL,
        prompt: String,
        livePreview: Bool,
        maxSeconds: UInt64,
        style: OutputStyle
    ) throws {
        try coordinator.start(
            state: state,
            modelDirectory: modelDirectory,
            prompt: prompt,
            livePreview: livePreview,
            maxSeconds: maxSeconds,
            style: style
        )
    }

    func push(_ samples: [Float]) {
        coordinator.push(state: state, samples: samples)
    }

    func stop() {
        coordinator.stop(state: state)
    }

    func cancel() {
        coordinator.cancel(state: state)
    }

    func end() {
        coordinator.end(state: state)
    }

    func snapshot() -> VoiceSnapshot? {
        coordinator.snapshot(state: state)
    }

    func release() {
        coordinator.release(state: state)
    }
}

final class SharedVoiceEngine: @unchecked Sendable {
    fileprivate enum SessionPhase {
        case idle
        case started
        case cancelled
    }

    fileprivate final class LeaseState {
        let priority: VoiceLeasePriority
        var released = false
        var preempted = false
        var phase: SessionPhase = .idle

        init(priority: VoiceLeasePriority) {
            self.priority = priority
        }
    }

    private enum AcquireOutcome: Sendable {
        case granted(VoiceLease)
        case cooldown(ContinuousClock.Instant)
    }

    private final class Waiter: @unchecked Sendable {
        let priority: VoiceLeasePriority
        var continuation: CheckedContinuation<AcquireOutcome, Error>?
        var cancelled = false
        var resolved = false

        init(priority: VoiceLeasePriority) {
            self.priority = priority
        }
    }

    private static let shutdownCooldown: Duration = .milliseconds(250)

    private let engine = VoiceEngine()
    private let lock = NSLock()
    private var activeState: LeaseState?
    private var waiters: [Waiter] = []
    private var pendingShutdown = false
    private var shutdownCooldownUntil: ContinuousClock.Instant?
    private var isShutDown = false

    func acquire(priority: VoiceLeasePriority) async throws -> VoiceLease {
        while true {
            try Task.checkCancellation()
            let waiter = Waiter(priority: priority)
            let outcome = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    self.enqueueOrGrant(waiter, continuation: continuation)
                }
            } onCancel: {
                self.cancelWaiter(waiter)
            }
            switch outcome {
            case let .cooldown(until):
                try await Task.sleep(until: until, clock: .continuous)
            case let .granted(lease):
                if Task.isCancelled {
                    lease.release()
                    throw CancellationError()
                }
                return lease
            }
        }
    }

    func releaseModel() {
        lock.lock()
        if activeState == nil, waiters.isEmpty {
            pendingShutdown = false
            engine.shutdown()
            shutdownCooldownUntil = ContinuousClock.now + Self.shutdownCooldown
        } else {
            pendingShutdown = true
        }
        lock.unlock()
    }

    func shutdown() {
        lock.lock()
        isShutDown = true
        pendingShutdown = false
        shutdownCooldownUntil = nil
        if let active = activeState {
            active.released = true
            active.phase = .idle
            activeState = nil
        }
        var continuations: [CheckedContinuation<AcquireOutcome, Error>] = []
        continuations.reserveCapacity(waiters.count)
        for waiter in waiters {
            waiter.cancelled = true
            waiter.resolved = true
            if let continuation = waiter.continuation {
                waiter.continuation = nil
                continuations.append(continuation)
            }
        }
        waiters.removeAll()
        engine.shutdown()
        lock.unlock()
        for continuation in continuations {
            continuation.resume(throwing: CancellationError())
        }
    }

    private func enqueueOrGrant(
        _ waiter: Waiter,
        continuation: CheckedContinuation<AcquireOutcome, Error>
    ) {
        lock.lock()
        if waiter.cancelled || isShutDown {
            waiter.resolved = true
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        if activeState == nil, waiters.isEmpty {
            if let until = shutdownCooldownUntil {
                if until > ContinuousClock.now {
                    waiter.resolved = true
                    lock.unlock()
                    continuation.resume(returning: .cooldown(until))
                    return
                }
                shutdownCooldownUntil = nil
            }
            let state = LeaseState(priority: waiter.priority)
            activeState = state
            waiter.resolved = true
            lock.unlock()
            continuation.resume(returning: .granted(VoiceLease(coordinator: self, state: state)))
            return
        }
        waiter.continuation = continuation
        insertWaiter(waiter)
        if let active = activeState, active.priority < waiter.priority {
            active.preempted = true
        }
        lock.unlock()
    }

    private func insertWaiter(_ waiter: Waiter) {
        if let index = waiters.firstIndex(where: { $0.priority < waiter.priority }) {
            waiters.insert(waiter, at: index)
        } else {
            waiters.append(waiter)
        }
    }

    private func cancelWaiter(_ waiter: Waiter) {
        lock.lock()
        waiter.cancelled = true
        guard !waiter.resolved, let continuation = waiter.continuation else {
            lock.unlock()
            return
        }
        waiter.continuation = nil
        waiter.resolved = true
        if let index = waiters.firstIndex(where: { $0 === waiter }) {
            waiters.remove(at: index)
        }
        lock.unlock()
        continuation.resume(throwing: CancellationError())
    }

    fileprivate func isPreempted(state: LeaseState) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.preempted
    }

    fileprivate func isReleased(state: LeaseState) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.released
    }

    fileprivate func start(
        state: LeaseState,
        modelDirectory: URL,
        prompt: String,
        livePreview: Bool,
        maxSeconds: UInt64,
        style: OutputStyle
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !state.released, activeState === state else {
            throw CancellationError()
        }
        try engine.start(
            modelDirectory: modelDirectory,
            prompt: prompt,
            livePreview: livePreview,
            maxSeconds: maxSeconds,
            style: style
        )
        state.phase = .started
    }

    fileprivate func push(state: LeaseState, samples: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        guard !state.released, activeState === state else { return }
        engine.push(samples)
    }

    fileprivate func stop(state: LeaseState) {
        lock.lock()
        defer { lock.unlock() }
        guard !state.released, activeState === state else { return }
        engine.stop()
    }

    fileprivate func cancel(state: LeaseState) {
        lock.lock()
        defer { lock.unlock() }
        guard !state.released, activeState === state else { return }
        engine.cancel()
        if state.phase == .started {
            state.phase = .cancelled
        }
    }

    fileprivate func end(state: LeaseState) {
        lock.lock()
        defer { lock.unlock() }
        guard !state.released, activeState === state else { return }
        engine.end()
        state.phase = .idle
    }

    fileprivate func snapshot(state: LeaseState) -> VoiceSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard !state.released, activeState === state else { return nil }
        return engine.snapshot()
    }

    fileprivate func release(state: LeaseState) {
        var next: (CheckedContinuation<AcquireOutcome, Error>, LeaseState)?
        lock.lock()
        if !state.released {
            state.released = true
            switch state.phase {
            case .started:
                engine.cancel()
                engine.end()
            case .cancelled:
                engine.end()
            case .idle:
                break
            }
            state.phase = .idle
            if activeState === state {
                activeState = nil
                while !isShutDown, !waiters.isEmpty {
                    let waiter = waiters.removeFirst()
                    if let continuation = waiter.continuation {
                        waiter.continuation = nil
                        waiter.resolved = true
                        let nextState = LeaseState(priority: waiter.priority)
                        activeState = nextState
                        next = (continuation, nextState)
                        break
                    }
                }
                if activeState == nil, pendingShutdown {
                    pendingShutdown = false
                    engine.shutdown()
                    shutdownCooldownUntil = ContinuousClock.now + Self.shutdownCooldown
                }
            }
        }
        lock.unlock()
        if let (continuation, nextState) = next {
            continuation.resume(returning: .granted(VoiceLease(coordinator: self, state: nextState)))
        }
    }
}

private final class VoiceEngine: @unchecked Sendable {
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
