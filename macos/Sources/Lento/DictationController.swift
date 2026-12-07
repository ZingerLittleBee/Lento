import AppKit
import Combine

private final class SessionAudioBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var lease: VoiceLease?
    private var buffered: [Float] = []
    private var stopRequested = false
    private var closed = false

    func push(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        if let lease {
            lease.push(samples)
        } else {
            buffered.append(contentsOf: samples)
        }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        if let lease {
            lease.stop()
        } else {
            stopRequested = true
        }
    }

    func attach(_ lease: VoiceLease) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return false }
        self.lease = lease
        if !buffered.isEmpty {
            lease.push(buffered)
            buffered.removeAll(keepingCapacity: false)
        }
        if stopRequested {
            stopRequested = false
            lease.stop()
        }
        return true
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        lease = nil
        stopRequested = false
        buffered.removeAll(keepingCapacity: false)
    }
}

@MainActor
final class DictationMeter: ObservableObject {
    @Published var level: Float = 0
    @Published var elapsed: TimeInterval = 0
}

@MainActor
final class DictationController: ObservableObject {
    enum FailureAction: Equatable {
        case microphone
        case accessibility
        case model

        var title: String {
            switch self {
            case .microphone, .accessibility: "打开系统设置"
            case .model: "去下载模型"
            }
        }
    }

    struct Failure: Equatable {
        let message: String
        var detail: String?
        var action: FailureAction?
    }

    enum Phase: Equatable {
        case idle
        case waking
        case listening
        case finishing
        case rewriting
        case inserted
        case copied
        case undone
        case cancelled
        case empty
        case failed(Failure)

        var isCapturing: Bool {
            self == .waking || self == .listening
        }

        var isBusy: Bool {
            isCapturing || self == .finishing || self == .rewriting
        }
    }

    private enum Gesture {
        case none
        case arming
        case holding
        case locked
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var previewText = ""
    @Published private(set) var locked = false
    @Published private(set) var styleName: String?
    @Published private(set) var fallbackNote: String?

    let meter = DictationMeter()
    var onOpenModelSettings: (() -> Void)?

    private let settings: AppSettings
    private let models: ModelManager
    private let history: HistoryStore
    private let vocabulary: VocabularyStore
    private let styles: StyleStore
    private let rewriter: Rewriter
    private let engine: SharedVoiceEngine
    private let audio = AudioCapture()

    private var gesture: Gesture = .none
    private var armTask: Task<Void, Never>?
    private var acquireTask: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var preRollTask: Task<Void, Never>?
    private var rewriteTask: Task<Void, Never>?
    private var rewriteWatchdog: Task<Void, Never>?
    private var activeLease: VoiceLease?
    private var activeBridge: SessionAudioBridge?
    private var engineStarted = false
    private var lastTapAt = Date.distantPast
    private var sessionStartedAt = Date.distantPast
    private var finishStartedAt = Date.distantPast
    private var sessionToken = 0
    private var committedText = ""
    private var targetAppName: String?
    private var targetBundleID: String?
    private var activeStyle: WritingStyle?
    private var original: (text: String, rawText: String?)?
    private var hovering = false

    init(
        settings: AppSettings,
        models: ModelManager,
        history: HistoryStore,
        vocabulary: VocabularyStore,
        styles: StyleStore,
        rewriter: Rewriter,
        engine: SharedVoiceEngine
    ) {
        self.settings = settings
        self.models = models
        self.history = history
        self.vocabulary = vocabulary
        self.styles = styles
        self.rewriter = rewriter
        self.engine = engine
    }

    var triggerLabel: String {
        settings.triggerKey.shortLabel
    }

    func handle(_ event: HotkeyMonitor.Event) -> Bool {
        switch event {
        case .triggerDown:
            triggerDown()
            return false
        case .triggerUp:
            triggerUp()
            return false
        case .otherKeyDown:
            otherKeyDown()
            return false
        case .escape:
            if phase.isBusy {
                cancel()
                return true
            }
            if gesture == .arming {
                abort()
            } else if phase != .idle {
                dismiss()
            }
            return false
        }
    }

    func toggleHandsFree() {
        if phase.isCapturing {
            finish()
            return
        }
        guard !phase.isBusy, gesture == .none, checkPrerequisites() else { return }
        begin(locked: true)
    }

    func finish() {
        guard phase.isCapturing else { return }
        gesture = .none
        finishStartedAt = Date()
        phase = .finishing
        let token = sessionToken
        let bridge = activeBridge
        finishTask?.cancel()
        finishTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled, self.sessionToken == token, self.phase == .finishing else { return }
            self.audio.stop {
                bridge?.stop()
            }
        }
    }

    func cancel() {
        let wasBusy = phase.isBusy
        abort(then: .cancelled)
        if wasBusy {
            scheduleHide(after: 1.2)
        }
    }

    func dismiss() {
        guard !phase.isBusy else { return }
        hideTask?.cancel()
        phase = .idle
    }

    func skipRewrite() {
        guard phase == .rewriting, let original else { return }
        stopRewrite()
        deliver(original.text, rawText: original.rawText, styleName: nil, note: nil)
    }

    func undoInsertion() {
        guard phase == .inserted else { return }
        TextInserter.undo()
        phase = .undone
        scheduleHide(after: 1.2)
    }

    func performFailureAction() {
        guard case let .failed(failure) = phase, let action = failure.action else { return }
        switch action {
        case .microphone:
            Permissions.openSettings(.microphone)
        case .accessibility:
            Permissions.openSettings(.accessibility)
        case .model:
            onOpenModelSettings?()
        }
        dismiss()
    }

    func setHovering(_ value: Bool) {
        hovering = value
    }

    func releaseModel() {
        abort()
    }

    private func abort(then next: Phase = .idle) {
        armTask?.cancel()
        armTask = nil
        preRollTask?.cancel()
        preRollTask = nil
        acquireTask?.cancel()
        acquireTask = nil
        finishTask?.cancel()
        finishTask = nil
        gesture = .none
        locked = false
        audio.stop()
        guard phase.isBusy else {
            releaseActiveLease(cancelSession: true)
            return
        }
        sessionToken += 1
        if phase == .rewriting {
            stopRewrite()
            releaseActiveLease(cancelSession: true)
        } else {
            pollTask?.cancel()
            pollTask = nil
            releaseActiveLease(cancelSession: true)
        }
        phase = next
    }

    private func releaseActiveLease(cancelSession: Bool) {
        activeBridge?.close()
        activeBridge = nil
        guard let lease = activeLease else {
            engineStarted = false
            return
        }
        let started = engineStarted
        activeLease = nil
        engineStarted = false
        if started {
            if cancelSession {
                lease.cancel()
            }
            lease.end()
        }
        lease.release()
    }

    private func stopRewrite() {
        rewriteTask?.cancel()
        rewriteTask = nil
        rewriteWatchdog?.cancel()
        rewriteWatchdog = nil
    }

    private func triggerDown() {
        switch gesture {
        case .locked:
            finish()
            return
        case .arming, .holding:
            return
        case .none:
            break
        }
        guard !phase.isBusy, checkPrerequisites() else { return }
        preRollTask?.cancel()
        if settings.doubleTapLock, Date().timeIntervalSince(lastTapAt) < 0.45 {
            lastTapAt = .distantPast
            begin(locked: true)
            return
        }
        audio.startPreRoll(deviceUID: settings.microphoneUID)
        gesture = .arming
        armTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled, self.gesture == .arming else { return }
            self.begin(locked: false)
        }
    }

    private func triggerUp() {
        switch gesture {
        case .arming:
            armTask?.cancel()
            gesture = .none
            lastTapAt = Date()
            guard settings.doubleTapLock else {
                audio.stop()
                return
            }
            preRollTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled, self.gesture == .none, !self.phase.isBusy else { return }
                self.audio.stop()
            }
        case .holding:
            finish()
        case .locked, .none:
            break
        }
    }

    private func otherKeyDown() {
        switch gesture {
        case .arming:
            armTask?.cancel()
            gesture = .none
            audio.stop()
        case .holding:
            let early = Date().timeIntervalSince(sessionStartedAt) < 0.6
            if early, previewText.isEmpty, committedText.isEmpty {
                abort()
            }
        case .locked, .none:
            break
        }
    }

    private func checkPrerequisites() -> Bool {
        guard models.activeModelDirectory != nil else {
            fail(Failure(message: "还没有语音模型", detail: "下载或导入一个模型后就能开始听写", action: .model))
            return false
        }
        switch Permissions.microphoneStatus {
        case .authorized:
            return true
        case .notDetermined:
            Task {
                _ = await Permissions.requestMicrophone()
            }
            return false
        default:
            fail(Failure(message: "麦克风权限未开启", detail: "在系统设置里允许 Lento 使用麦克风", action: .microphone))
            return false
        }
    }

    private func begin(locked: Bool) {
        hideTask?.cancel()
        guard let modelDirectory = models.activeModelDirectory else {
            gesture = .none
            audio.stop()
            return
        }
        acquireTask?.cancel()
        acquireTask = nil
        finishTask?.cancel()
        finishTask = nil
        pollTask?.cancel()
        pollTask = nil
        releaseActiveLease(cancelSession: true)

        sessionToken += 1
        let token = sessionToken
        committedText = ""
        previewText = ""
        meter.level = 0
        meter.elapsed = 0
        let target = NSWorkspace.shared.frontmostApplication
        targetAppName = target?.localizedName
        targetBundleID = target?.bundleIdentifier
        let rule = styles.rule(for: targetBundleID)
        let choice = rule?.style ?? settings.style
        activeStyle = styles.custom(for: choice)
        styleName = activeStyle != nil || rule != nil ? styles.title(for: choice) : nil
        fallbackNote = nil
        original = nil
        if activeStyle != nil, rewriter.readiness == .ready {
            rewriter.prepare()
        }

        let prompt = vocabulary.prompt
        let livePreview = settings.livePreview
        let engineStyle = choice.engineStyle
        let bridge = SessionAudioBridge()
        activeBridge = bridge

        gesture = locked ? .locked : .holding
        self.locked = locked
        sessionStartedAt = Date()
        phase = .listening
        playSound("Tink")

        audio.stream(
            deviceUID: settings.microphoneUID,
            to: { samples in
                bridge.push(samples)
            },
            onError: { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.captureFailed(message, token: token)
                }
            }
        )
        startPolling()

        acquireTask = Task { [weak self, engine = self.engine] in
            let lease: VoiceLease
            do {
                lease = try await engine.acquire(priority: .high)
            } catch is CancellationError {
                if let self, self.sessionToken == token, self.phase.isBusy {
                    self.abort()
                }
                return
            } catch {
                guard let self, self.sessionToken == token, self.phase.isBusy else { return }
                self.abort()
                self.fail(Failure(message: "语音引擎没能启动", detail: error.localizedDescription, action: nil))
                return
            }

            guard let self, !Task.isCancelled, self.sessionToken == token, self.phase.isBusy, self.phase != .rewriting else {
                lease.release()
                return
            }
            self.acquireTask = nil
            self.activeLease = lease
            do {
                try lease.start(
                    modelDirectory: modelDirectory,
                    prompt: prompt,
                    livePreview: livePreview,
                    maxSeconds: 600,
                    style: engineStyle
                )
            } catch is CancellationError {
                self.abort()
                return
            } catch {
                self.abort()
                self.fail(Failure(message: "语音引擎没能启动", detail: error.localizedDescription, action: nil))
                return
            }
            self.engineStarted = true
            guard bridge.attach(lease) else {
                self.abort()
                return
            }
        }
    }

    private func captureFailed(_ message: String, token: Int) {
        guard token == sessionToken, phase.isBusy else { return }
        abort()
        fail(Failure(message: "麦克风没能启动", detail: message, action: nil))
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard phase.isBusy else { return }
        guard let lease = activeLease, engineStarted else {
            if phase.isCapturing, Date().timeIntervalSince(sessionStartedAt) > 0.35, phase != .waking {
                phase = .waking
            } else if phase == .finishing, Date().timeIntervalSince(finishStartedAt) > 60 {
                abort()
                fail(Failure(message: "整理超时", detail: "这一段没有处理完，请再说一次", action: nil))
            }
            return
        }
        if lease.isReleased {
            abort()
            return
        }
        guard let snapshot = lease.snapshot() else { return }
        for chunk in snapshot.commitChunks {
            committedText = TranscriptJoin.join(committedText, chunk)
        }

        switch snapshot.state {
        case .recording:
            meter.level = snapshot.level
            meter.elapsed = Double(snapshot.elapsedMs) / 1000
            if phase.isCapturing {
                let waking = snapshot.busy && Date().timeIntervalSince(sessionStartedAt) > 0.35
                let next: Phase = waking ? .waking : .listening
                if phase != next {
                    phase = next
                }
            } else if phase == .finishing, Date().timeIntervalSince(finishStartedAt) > 60 {
                abort()
                fail(Failure(message: "整理超时", detail: "这一段没有处理完，请再说一次", action: nil))
                return
            }
            updatePreview(TranscriptJoin.join(committedText, snapshot.text))
        case .finishing:
            if phase.isCapturing {
                gesture = .none
                finishStartedAt = Date()
                phase = .finishing
                audio.stop()
            }
            if meter.level != 0 {
                meter.level = 0
            }
            if Date().timeIntervalSince(finishStartedAt) > 60 {
                abort()
                fail(Failure(message: "整理超时", detail: "这一段没有处理完，请再说一次", action: nil))
            }
        case .done:
            complete(snapshot)
        case .cancelled, .idle:
            abort()
        }
    }

    private func updatePreview(_ text: String) {
        guard text != previewText else { return }
        previewText = text
    }

    private func complete(_ snapshot: VoiceSnapshot) {
        acquireTask?.cancel()
        acquireTask = nil
        finishTask?.cancel()
        finishTask = nil
        pollTask?.cancel()
        pollTask = nil
        audio.stop()
        releaseActiveLease(cancelSession: false)
        gesture = .none
        locked = false
        meter.level = 0

        let tail = snapshot.noop ? "" : snapshot.text
        let joined = TranscriptJoin.join(committedText, tail).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else {
            if let error = snapshot.error {
                fail(Failure(message: "这一段没有识别出来", detail: error, action: nil))
            } else {
                phase = .empty
                scheduleHide(after: 1.6)
            }
            return
        }

        let text = ScriptSpacing.apply(vocabulary.corrector.apply(joined), insertSpaces: settings.spaceBetweenScripts)
        let rawText = snapshot.debug?.pass1Draft
        guard let style = activeStyle else {
            deliver(text, rawText: rawText, styleName: nil, note: nil)
            return
        }
        guard rewriter.readiness == .ready else {
            deliver(text, rawText: rawText, styleName: nil, note: "\(rewriter.readinessMessage)，没有按「\(style.name)」改写")
            return
        }
        rewrite(text, rawText: rawText, style: style)
    }

    private func rewrite(_ text: String, rawText: String?, style: WritingStyle) {
        original = (text, rawText)
        previewText = ""
        phase = .rewriting
        let token = sessionToken
        rewriteTask = Task { [weak self, rewriter] in
            do {
                let output = try await rewriter.rewrite(text, instruction: style.prompt) { partial in
                    guard let self, self.sessionToken == token, self.phase == .rewriting else { return }
                    self.updatePreview(partial)
                }
                guard let self, self.sessionToken == token, self.phase == .rewriting else { return }
                self.stopRewrite()
                let result = ScriptSpacing.apply(output, insertSpaces: self.settings.spaceBetweenScripts)
                if result.isEmpty {
                    self.deliver(text, rawText: rawText, styleName: nil, note: "改写结果是空的")
                } else {
                    self.deliver(result, rawText: text, styleName: style.name, note: nil)
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.sessionToken == token, self.phase == .rewriting else { return }
                self.stopRewrite()
                self.deliver(text, rawText: rawText, styleName: nil, note: "改写没有完成：\(error.localizedDescription)")
            }
        }
        rewriteWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard let self, !Task.isCancelled, self.sessionToken == token, self.phase == .rewriting else { return }
            self.stopRewrite()
            self.deliver(text, rawText: rawText, styleName: nil, note: "改写超时")
        }
    }

    private func deliver(_ text: String, rawText: String?, styleName: String?, note: String?) {
        fallbackNote = note
        let outcome = TextInserter.deliver(text, mode: settings.insertMode, restoreClipboard: settings.restoreClipboard)
        if settings.saveHistory {
            history.add(
                text: text,
                rawText: rawText,
                appName: targetAppName,
                bundleID: targetBundleID,
                duration: meter.elapsed,
                styleName: styleName
            )
        }
        switch outcome {
        case .inserted:
            phase = .inserted
        case .copied:
            phase = .copied
        }
        playSound("Pop")
        scheduleHide(after: note == nil ? 2.6 : 5)
    }

    private func fail(_ failure: Failure) {
        phase = .failed(failure)
        scheduleHide(after: 6)
    }

    private func scheduleHide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            while let self, !Task.isCancelled, self.hovering {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard let self, !Task.isCancelled, !self.phase.isBusy else { return }
            self.phase = .idle
        }
    }

    private func playSound(_ name: String) {
        guard settings.playSounds, let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = 0.3
        sound.play()
    }
}
