import AppKit
import Observation
import SwiftUI

struct Token: Identifiable, Equatable {
    let id: Int
    var text: String
    var punct: String
    var filler: Bool
    var settled = false
    var tail = true
    var collapsed = false
}

struct Script {
    struct Step {
        let text: String
        let punct: String
        let filler: Bool
        let delay: Double

        init(_ text: String, _ punct: String = "", filler: Bool = false, after delay: Double = 230) {
            self.text = text
            self.punct = punct
            self.filler = filler
            self.delay = delay
        }
    }

    let steps: [Step]
    let polished: [String]
}

@MainActor
protocol InsertionTarget: AnyObject {
    var isFocused: Bool { get }
    var caretRect: NSRect? { get }
    var source: SourceApp { get }
    func insert(_ text: String) -> NSRange?
    func remove(_ range: NSRange)
}

@MainActor
@Observable
final class Dictation {
    enum Phase: Equatable {
        case idle
        case listening
        case finishing
        case done
        case undone
        case cancelled
        case silent
    }

    private(set) var phase: Phase = .idle
    private(set) var presentation: HUDStyle = .capsule
    private(set) var tokens: [Token] = []
    private(set) var textVersion = 0
    private(set) var levels: [Double] = Array(repeating: 0.12, count: 5)
    private(set) var elapsed = 0
    private(set) var startCaret: NSRect?
    private(set) var endCaret: NSRect?

    @ObservationIgnored weak var target: (any InsertionTarget)?
    @ObservationIgnored var phaseObservers: [(Phase) -> Void] = []
    @ObservationIgnored let store: Store
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var scriptIndex = 0
    @ObservationIgnored private var pressedAt = Date()
    @ObservationIgnored private var speaking = false
    @ObservationIgnored private var burst = 0.0
    @ObservationIgnored private var autoRelease = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var inserted: (range: NSRange?, entry: UUID)?
    @ObservationIgnored private var activeTarget: (any InsertionTarget)?
    @ObservationIgnored private var script: Script?

    init(store: Store) {
        self.store = store
    }

    var isActive: Bool {
        phase == .listening || phase == .finishing
    }

    var showsText: Bool {
        store.livePreview && !tokens.isEmpty && isActive
    }

    var timerText: String {
        String(format: "%d:%02d", elapsed / 60, elapsed % 60)
    }

    func press() {
        guard phase != .listening else { return }
        begin(autoRelease: false)
    }

    func demo() {
        begin(autoRelease: true)
    }

    func release() {
        guard phase == .listening else { return }
        let session = self.session
        speaking = false
        if tokens.isEmpty {
            cancelTasks()
            setPhase(.silent, Motion.soft)
            dismiss(after: 1500, session)
            return
        }
        setPhase(.finishing, Motion.soft)
        tasks.append(Task { [weak self] in
            await self?.finish(session)
        })
    }

    func cancel() {
        guard isActive else { return }
        cancelTasks()
        session += 1
        setPhase(.cancelled, Motion.soft)
        dismiss(after: 1300, session)
    }

    func undo() {
        guard phase == .done, let inserted else { return }
        if let range = inserted.range {
            activeTarget?.remove(range)
        }
        withAnimation(Motion.soft) {
            store.entries.removeAll { $0.id == inserted.entry }
        }
        self.inserted = nil
        cancelTasks()
        session += 1
        setPhase(.undone, Motion.soft)
        dismiss(after: 1400, session)
    }

    private func begin(autoRelease: Bool) {
        cancelTasks()
        session += 1
        self.autoRelease = autoRelease
        pressedAt = .now
        let focused = target?.isFocused == true ? target : nil
        activeTarget = focused
        startCaret = focused?.caretRect
        endCaret = nil
        inserted = nil
        presentation = store.hudStyle == .caret && startCaret == nil ? .capsule : store.hudStyle
        tokens = []
        textVersion += 1
        elapsed = 0
        levels = Array(repeating: 0.12, count: 5)
        let script = Self.scripts[scriptIndex % Self.scripts.count]
        scriptIndex += 1
        self.script = script
        setPhase(.listening, Motion.pop)
        let session = self.session
        tasks.append(Task { [weak self] in
            await self?.stream(script, session)
        })
        tasks.append(Task { [weak self] in
            await self?.animateLevels(session)
        })
    }

    private func stream(_ script: Script, _ session: Int) async {
        speaking = true
        try? await Task.sleep(for: Motion.delay(520))
        for (index, step) in script.steps.enumerated() {
            if index > 0 {
                try? await Task.sleep(for: Motion.delay(step.delay))
            }
            guard self.session == session, phase == .listening else { return }
            burst = 0.45
            withAnimation(Motion.soft) {
                tokens.append(Token(id: session * 1000 + index, text: step.text, punct: step.punct, filler: step.filler))
                markTail()
            }
        }
        speaking = false
        guard autoRelease else { return }
        try? await Task.sleep(for: Motion.delay(700))
        guard self.session == session else { return }
        release()
    }

    private func markTail() {
        let count = tokens.count
        for index in tokens.indices {
            let tail = index >= count - 2
            tokens[index].tail = tail
            tokens[index].settled = !tail
        }
    }

    private func finish(_ session: Int) async {
        let style = store.outputStyle
        try? await Task.sleep(for: Motion.delay(240))
        guard self.session == session else { return }
        withAnimation(Motion.soft) {
            for index in tokens.indices {
                tokens[index].tail = false
                tokens[index].settled = true
                if tokens[index].filler {
                    if style == .raw {
                        tokens[index].punct = "，"
                    } else {
                        tokens[index].collapsed = true
                    }
                }
            }
            if style != .raw, let last = tokens.indices.last(where: { !tokens[$0].filler }) {
                tokens[last].punct = "。"
            }
        }
        try? await Task.sleep(for: Motion.delay(420))
        guard self.session == session else { return }
        tokens.removeAll { $0.collapsed }
        if style == .polish, let script, tokens.count == script.steps.filter({ !$0.filler }).count {
            withAnimation(Motion.soft) {
                textVersion += 1
                tokens = script.polished.enumerated().map { offset, text in
                    Token(id: session * 1000 + 500 + offset, text: text, punct: "", filler: false, settled: true, tail: false)
                }
            }
            try? await Task.sleep(for: Motion.delay(620))
            guard self.session == session else { return }
        }
        try? await Task.sleep(for: Motion.delay(280))
        guard self.session == session else { return }
        let text = tokens.map { $0.text + $0.punct }.joined()
        let range = activeTarget?.insert(text)
        endCaret = activeTarget?.caretRect
        let source = activeTarget?.source ?? SourceApp(name: "Lento", bundleID: Bundle.main.bundleIdentifier ?? "")
        let entry = Entry(text: text, date: .now, app: source, seconds: max(1, elapsed))
        withAnimation(Motion.soft) {
            store.entries.insert(entry, at: 0)
        }
        inserted = (range, entry.id)
        setPhase(.done, presentation == .caret ? Motion.pop : Motion.soft)
        dismiss(after: 2400, session)
    }

    private func animateLevels(_ session: Int) async {
        var energy = 0.15
        var clock = 0.0
        while self.session == session, isActive {
            clock += 0.05 / Motion.factor
            let goal = speaking ? 0.42 + 0.22 * (sin(clock * 3.1) * 0.5 + 0.5) : 0.07
            energy += (goal - energy) * 0.25 + burst
            burst = 0
            energy = min(1, max(0.06, energy))
            let next: [Double]
            if phase == .finishing {
                next = (0..<5).map { index in
                    0.24 + 0.32 * (sin(clock * 7 - Double(index) * 0.8) * 0.5 + 0.5)
                }
            } else {
                let weights = [0.5, 0.82, 1.0, 0.78, 0.48]
                next = weights.enumerated().map { index, weight in
                    let wobble = 0.72 + 0.4 * (sin(clock * (6.1 + Double(index) * 1.9) + Double(index)) * 0.5 + 0.5)
                    return min(1, max(0.1, energy * weight * wobble))
                }
            }
            withAnimation(Motion.level) {
                levels = next
            }
            let seconds = Int(Date.now.timeIntervalSince(pressedAt) / Motion.factor)
            if seconds != elapsed, phase == .listening {
                withAnimation(Motion.settle) {
                    elapsed = seconds
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func setPhase(_ next: Phase, _ animation: Animation) {
        withAnimation(animation) {
            phase = next
        }
        for observer in phaseObservers {
            observer(next)
        }
    }

    private func dismiss(after milliseconds: Double, _ session: Int) {
        tasks.append(Task { [weak self] in
            try? await Task.sleep(for: Motion.delay(milliseconds))
            guard let self, self.session == session else { return }
            self.setPhase(.idle, Motion.exit)
        })
    }

    private func cancelTasks() {
        for task in tasks {
            task.cancel()
        }
        tasks.removeAll()
    }

    static let scripts: [Script] = [
        Script(
            steps: [
                .init("嗯", filler: true),
                .init("明天", after: 300),
                .init("上午", after: 190),
                .init("十点", after: 210),
                .init("和设计组", after: 260),
                .init("过一下", after: 220),
                .init("新版 ", after: 200),
                .init("onboarding", "，", after: 300),
                .init("那个", filler: true, after: 380),
                .init("记得", after: 240),
                .init("带上", after: 180),
                .init("用户访谈", after: 260),
                .init("的结论", "。", after: 240)
            ],
            polished: ["明天上午十点", "与设计组", "评审新版 onboarding，", "请带上", "用户访谈的结论。"]
        ),
        Script(
            steps: [
                .init("这个"),
                .init("接口的", after: 200),
                .init("超时", after: 220),
                .init("先调到", after: 240),
                .init("三十秒", "，", after: 260),
                .init("嗯", filler: true, after: 360),
                .init("重试", after: 260),
                .init("用", after: 160),
                .init("指数退避", "，", after: 280),
                .init("上线后", after: 300),
                .init("观察", after: 200),
                .init("一天", after: 180),
                .init("再说", "。", after: 220)
            ],
            polished: ["接口超时", "先调整为三十秒，", "重试采用", "指数退避，", "上线后", "观察一天再定。"]
        ),
        Script(
            steps: [
                .init("收到", "，"),
                .init("我", after: 260),
                .init("下午", after: 200),
                .init("把", after: 160),
                .init("合同的", after: 220),
                .init("修改意见", after: 260),
                .init("那个", filler: true, after: 360),
                .init("整理好", after: 260),
                .init("发你", "。", after: 220)
            ],
            polished: ["收到，", "今天下午", "我会整理好", "合同的修改意见", "发给你。"]
        )
    ]
}
