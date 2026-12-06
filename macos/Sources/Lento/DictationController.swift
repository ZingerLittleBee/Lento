import AppKit
import Combine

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
        case inserted(appName: String?)
        case copied
        case empty
        case failed(Failure)

        var isCapturing: Bool {
            self == .waking || self == .listening
        }

        var isBusy: Bool {
            isCapturing || self == .finishing
        }
    }

    private enum Gesture {
        case none
        case arming
        case holding
        case locked
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var stableText = ""
    @Published private(set) var tailText = ""
    @Published private(set) var locked = false
    @Published private(set) var resultText = ""

    let meter = DictationMeter()
    var onOpenSection: ((MainSection) -> Void)?

    private let settings: AppSettings
    private let models: ModelManager
    private let history: HistoryStore
    private let vocabulary: VocabularyStore
    private let engine = VoiceEngine()
    private let audio = AudioCapture()

    private var gesture: Gesture = .none
    private var armTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var preRollTask: Task<Void, Never>?
    private var lastTapAt = Date.distantPast
    private var sessionStartedAt = Date.distantPast
    private var finishStartedAt = Date.distantPast
    private var sessionToken = 0
    private var committedText = ""
    private var previewText = ""
    private var targetAppName: String?
    private var hovering = false

    init(settings: AppSettings, models: ModelManager, history: HistoryStore, vocabulary: VocabularyStore) {
        self.settings = settings
        self.models = models
        self.history = history
        self.vocabulary = vocabulary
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
                cancel()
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
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, self.sessionToken == token, self.phase == .finishing else { return }
            self.audio.stop { [engine = self.engine] in
                engine.stop()
            }
        }
    }

    func cancel() {
        armTask?.cancel()
        preRollTask?.cancel()
        gesture = .none
        locked = false
        audio.stop()
        guard phase.isBusy else { return }
        sessionToken += 1
        pollTask?.cancel()
        engine.cancel()
        engine.end()
        phase = .idle
    }

    func dismiss() {
        guard !phase.isBusy else { return }
        hideTask?.cancel()
        phase = .idle
    }

    func undoInsertion() {
        TextInserter.undo()
        dismiss()
    }

    func copyResult() {
        guard !resultText.isEmpty else { return }
        TextInserter.copy(resultText)
        phase = .copied
        scheduleHide(after: 1.6)
    }

    func performFailureAction() {
        guard case let .failed(failure) = phase, let action = failure.action else { return }
        switch action {
        case .microphone:
            Permissions.openSettings(.microphone)
        case .accessibility:
            Permissions.openSettings(.accessibility)
        case .model:
            onOpenSection?(.model)
        }
        dismiss()
    }

    func setHovering(_ value: Bool) {
        hovering = value
    }

    func releaseModel() {
        if phase.isBusy {
            cancel()
        }
        engine.shutdown()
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
                cancel()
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
        sessionToken += 1
        committedText = ""
        previewText = ""
        stableText = ""
        tailText = ""
        resultText = ""
        meter.level = 0
        meter.elapsed = 0
        targetAppName = NSWorkspace.shared.frontmostApplication?.localizedName

        do {
            try engine.start(
                modelDirectory: modelDirectory,
                prompt: vocabulary.prompt,
                livePreview: settings.livePreview,
                maxSeconds: 600,
                style: settings.outputStyle
            )
        } catch {
            gesture = .none
            audio.stop()
            fail(Failure(message: "语音引擎没能启动", detail: error.localizedDescription, action: nil))
            return
        }

        gesture = locked ? .locked : .holding
        self.locked = locked
        sessionStartedAt = Date()
        phase = .listening
        playSound("Tink")

        let token = sessionToken
        audio.stream(
            deviceUID: settings.microphoneUID,
            to: { [engine] samples in
                engine.push(samples)
            },
            onError: { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.captureFailed(message, token: token)
                }
            }
        )
        startPolling()
    }

    private func captureFailed(_ message: String, token: Int) {
        guard token == sessionToken, phase.isBusy else { return }
        cancel()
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
        guard phase.isBusy, let snapshot = engine.snapshot() else { return }
        for chunk in snapshot.commitChunks {
            committedText = Self.join(committedText, chunk)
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
            }
            updatePreview(Self.join(committedText, snapshot.text))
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
                cancel()
                fail(Failure(message: "整理超时", detail: "这一段没有处理完，请再说一次", action: nil))
            }
        case .done:
            complete(snapshot)
        case .cancelled, .idle:
            cancel()
        }
    }

    private func updatePreview(_ text: String) {
        guard text != previewText else { return }
        let shared = zip(text, previewText).prefix { $0 == $1 }.count
        previewText = text
        stableText = String(text.prefix(shared))
        tailText = String(text.dropFirst(shared))
    }

    private func complete(_ snapshot: VoiceSnapshot) {
        pollTask?.cancel()
        audio.stop()
        engine.end()
        gesture = .none
        locked = false
        meter.level = 0

        let tail = snapshot.noop ? "" : snapshot.text
        let joined = Self.join(committedText, tail).trimmingCharacters(in: .whitespacesAndNewlines)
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
        resultText = text
        stableText = text
        tailText = ""

        let outcome = TextInserter.deliver(text, mode: settings.insertMode, restoreClipboard: settings.restoreClipboard)
        if settings.saveHistory {
            history.add(
                text: text,
                rawText: snapshot.debug?.pass1Draft,
                appName: targetAppName,
                duration: meter.elapsed
            )
        }
        switch outcome {
        case .inserted:
            phase = .inserted(appName: targetAppName)
        case .copied:
            phase = .copied
        }
        playSound("Pop")
        scheduleHide(after: 2.6)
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

    private static func join(_ existing: String, _ segment: String) -> String {
        guard !segment.isEmpty else { return existing }
        guard !existing.isEmpty else { return segment }
        let needsSpace = existing.last.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true
            && segment.first.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true
        return needsSpace ? "\(existing) \(segment)" : "\(existing)\(segment)"
    }
}
