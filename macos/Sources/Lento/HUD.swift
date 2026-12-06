import AppKit
import Combine
import SwiftUI

final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(size: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = true
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class HUDController {
    private let dictation: DictationController
    private let model: HUDModel
    private let panel = HUDPanel(size: NSSize(width: 760, height: 300))
    private var cancellables: Set<AnyCancellable> = []
    private var hideTask: Task<Void, Never>?
    private var pointerTask: Task<Void, Never>?

    init(dictation: DictationController, settings: AppSettings) {
        self.dictation = dictation
        model = HUDModel(dictation: dictation, settings: settings)
        let host = FirstMouseHostingView(rootView: CapsuleHUD(model: model, dictation: dictation))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        model.$stage
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] visible in
                self?.setVisible(visible)
            }
            .store(in: &cancellables)
    }

    private func setVisible(_ visible: Bool) {
        hideTask?.cancel()
        if visible {
            place()
            panel.orderFrontRegardless()
            trackPointer()
            return
        }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled else { return }
            self.pointerTask?.cancel()
            self.pointerTask = nil
            self.panel.ignoresMouseEvents = true
            self.dictation.setHovering(false)
            self.panel.orderOut(nil)
        }
    }

    private func place() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 8))
    }

    private func trackPointer() {
        guard pointerTask == nil else { return }
        pointerTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.updatePointer()
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    private func updatePointer() {
        let bounds = model.capsuleBounds
        let frame = panel.frame
        let capsule = NSRect(x: frame.minX + bounds.minX, y: frame.maxY - bounds.maxY, width: bounds.width, height: bounds.height)
        let inside = model.stage != nil && capsule.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation)
        let accepts = inside && model.isInteractive
        if panel.ignoresMouseEvents == accepts {
            panel.ignoresMouseEvents = !accepts
        }
        dictation.setHovering(inside)
    }
}

@MainActor
final class HUDModel: ObservableObject {
    typealias Stage = DictationController.Phase

    @Published private(set) var stage: Stage?
    @Published private(set) var lines: [HUDLine] = []
    @Published private(set) var overflow = false
    @Published private(set) var lastTokenID = -1
    @Published private(set) var levels: [CGFloat] = Array(repeating: 0, count: 5)
    @Published private(set) var timer = Formatters.clock(0)
    @Published private(set) var locked = false
    @Published private(set) var styleName: String?
    @Published private(set) var note: String?

    var capsuleBounds: CGRect = .zero

    private let dictation: DictationController
    private let settings: AppSettings
    private var cancellables: Set<AnyCancellable> = []
    private var levelTask: Task<Void, Never>?

    private static let profile: [CGFloat] = [0.55, 0.8, 1, 0.8, 0.55]

    init(dictation: DictationController, settings: AppSettings) {
        self.dictation = dictation
        self.settings = settings
        dictation.$phase
            .removeDuplicates()
            .sink { [weak self] phase in
                self?.apply(phase)
            }
            .store(in: &cancellables)
        dictation.$previewText
            .removeDuplicates()
            .sink { [weak self] text in
                self?.applyText(text)
            }
            .store(in: &cancellables)
        dictation.$locked
            .removeDuplicates()
            .sink { [weak self] value in
                withAnimation(Motion.soft) {
                    self?.locked = value
                }
            }
            .store(in: &cancellables)
        dictation.meter.$elapsed
            .sink { [weak self] value in
                self?.applyElapsed(value)
            }
            .store(in: &cancellables)
        dictation.$styleName
            .removeDuplicates()
            .sink { [weak self] value in
                self?.styleName = value
            }
            .store(in: &cancellables)
        dictation.$fallbackNote
            .removeDuplicates()
            .sink { [weak self] value in
                self?.note = value
            }
            .store(in: &cancellables)
    }

    var isInteractive: Bool {
        switch stage {
        case .inserted, .rewriting:
            true
        case let .failed(failure):
            failure.action != nil
        case .waking, .listening:
            locked
        default:
            false
        }
    }

    func showsText(in stage: Stage) -> Bool {
        stage.isBusy && settings.livePreview && !lines.isEmpty
    }

    func opacity(for id: Int) -> Double {
        guard stage?.isCapturing == true || stage == .rewriting else { return 1 }
        switch lastTokenID - id {
        case 0: return 0.4
        case 1: return 0.7
        default: return 1
        }
    }

    private func apply(_ phase: DictationController.Phase) {
        let next: Stage? = phase == .idle ? nil : phase
        guard next != stage else { return }
        if stage == nil {
            timer = Formatters.clock(0)
            levels = Array(repeating: 0, count: 5)
        }
        let animation = stage == nil ? Motion.pop : next == nil ? Motion.exit : Motion.soft
        withAnimation(animation) {
            stage = next
        }
        if next?.isBusy == true {
            startLevels()
        } else {
            levelTask?.cancel()
            levelTask = nil
        }
    }

    private func applyText(_ text: String) {
        let tokens = TokenLayout.tokens(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
        let all = TokenLayout.lines(from: tokens)
        withAnimation(stage == nil ? nil : Motion.soft) {
            lines = Array(all.suffix(TokenLayout.maxLines))
            overflow = all.count > TokenLayout.maxLines
            lastTokenID = tokens.last?.id ?? -1
        }
    }

    private func applyElapsed(_ value: TimeInterval) {
        let text = Formatters.clock(value)
        guard text != timer else { return }
        withAnimation(Motion.settle) {
            timer = text
        }
    }

    private func startLevels() {
        guard levelTask == nil else { return }
        levelTask = Task { [weak self] in
            var clock = 0.0
            while !Task.isCancelled {
                self?.stepLevels(clock)
                clock += 0.05
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func stepLevels(_ clock: Double) {
        let next: [CGFloat]
        switch stage {
        case .waking, .listening:
            let level = CGFloat(min(1, max(0, dictation.meter.level))).squareRoot()
            next = Self.profile.map { 0.18 + 0.82 * level * $0 * CGFloat.random(in: 0.72...1) }
        case .finishing:
            next = Motion.reduce
                ? Array(repeating: 0.45, count: 5)
                : (0..<5).map { 0.3 + 0.34 * CGFloat(0.5 + 0.5 * sin(clock * 7 - Double($0) * 0.85)) }
        default:
            return
        }
        withAnimation(Motion.level) {
            levels = next
        }
    }
}

struct HUDToken: Identifiable {
    let id: Int
    var text: String
    let glue: Bool
}

struct HUDLine: Identifiable {
    let id: Int
    let tokens: [HUDToken]
}

@MainActor
enum TokenLayout {
    static let fontSize: CGFloat = 15
    static let lineHeight: CGFloat = 22
    static let maxWidth: CGFloat = 440
    static let maxLines = 3

    private struct WidthKey: Hashable {
        let text: String
        let size: CGFloat
    }

    private static let closing = Set("，。、；：！？）」』》〉】…—,.;:!?)]}%”’·")
    private static var widths: [WidthKey: CGFloat] = [:]

    static func width(of text: String, size: CGFloat = fontSize) -> CGFloat {
        let key = WidthKey(text: text, size: size)
        if let cached = widths[key] {
            return cached
        }
        let measured = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)])
        let value = ceil(measured.width)
        widths[key] = value
        return value
    }

    static func tokens(from text: String) -> [HUDToken] {
        var tokens: [HUDToken] = []
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            tokens.append(HUDToken(id: tokens.count, text: word, glue: false))
            word = ""
        }
        for character in text {
            if character.isWhitespace {
                flush()
                if let last = tokens.indices.last, tokens[last].text.last != " " {
                    tokens[last].text.append(" ")
                }
            } else if character.isASCII, character.isLetter || character.isNumber || "'_-".contains(character) {
                word.append(character)
            } else if character == ".", word.last?.isNumber == true {
                word.append(character)
            } else {
                flush()
                tokens.append(HUDToken(id: tokens.count, text: String(character), glue: closing.contains(character)))
            }
        }
        flush()
        return tokens
    }

    static func lines(from tokens: [HUDToken]) -> [HUDLine] {
        var lines: [HUDLine] = []
        var current: [HUDToken] = []
        var used: CGFloat = 0
        for token in tokens {
            let span = width(of: token.text)
            if let first = current.first, !token.glue, used + span > maxWidth {
                lines.append(HUDLine(id: first.id, tokens: current))
                current = []
                used = 0
            }
            current.append(token)
            used += span
        }
        if let first = current.first {
            lines.append(HUDLine(id: first.id, tokens: current))
        }
        return lines
    }
}

struct CapsuleHUD: View {
    @ObservedObject var model: HUDModel
    let dictation: DictationController

    var body: some View {
        ZStack(alignment: .bottom) {
            if let stage = model.stage {
                CapsuleBody(model: model, stage: stage, dictation: dictation)
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onChange(of: proxy.frame(in: .global), initial: true) { _, frame in
                                    model.capsuleBounds = frame
                                }
                        }
                    }
                    .transition(Motion.materialize(anchor: .bottom, scale: 0.6, offset: CGSize(width: 0, height: 12)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 26)
    }
}

struct CapsuleBody: View {
    @ObservedObject var model: HUDModel
    let stage: HUDModel.Stage
    let dictation: DictationController

    var body: some View {
        let showsText = model.showsText(in: stage)
        HStack(alignment: .top, spacing: 12) {
            LeadGlyph(levels: model.levels, stage: stage)
            ZStack(alignment: .topLeading) {
                if showsText {
                    TokenFlow(model: model)
                        .transition(.blurReplace)
                } else {
                    StatusLine(model: model, stage: stage, dictation: dictation)
                        .transition(.blurReplace)
                }
            }
            if model.locked, stage.isCapturing {
                Button("完成") {
                    dictation.finish()
                }
                .buttonStyle(HUDActionStyle())
                .frame(height: showsText ? TokenLayout.lineHeight : 20)
                .transition(.blurReplace)
            } else if stage == .rewriting {
                Button("用原文") {
                    dictation.skipRewrite()
                }
                .buttonStyle(HUDActionStyle())
                .frame(height: showsText ? TokenLayout.lineHeight : 20)
                .transition(.blurReplace)
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, 18)
        .padding(.vertical, showsText ? 11 : 12)
        .hudSurface(cornerRadius: 22)
    }
}

struct TokenFlow: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.lines) { line in
                HStack(spacing: 0) {
                    ForEach(line.tokens) { token in
                        TokenView(token: token, opacity: model.opacity(for: token.id))
                            .transition(.blurReplace)
                    }
                }
                .frame(height: TokenLayout.lineHeight, alignment: .leading)
                .transition(.blurReplace)
            }
        }
        .frame(height: model.overflow ? TokenLayout.lineHeight * CGFloat(TokenLayout.maxLines) : nil, alignment: .bottom)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: model.overflow ? 12 : 0)
                Rectangle()
            }
            .padding(.top, model.overflow ? 0 : -8)
            .padding([.horizontal, .bottom], -8)
        }
    }
}

struct TokenView: View {
    let token: HUDToken
    let opacity: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Text(token.text)
                .font(.system(size: TokenLayout.fontSize))
                .fixedSize()
                .id(token.text)
                .transition(.blurReplace)
        }
        .frame(width: TokenLayout.width(of: token.text), height: TokenLayout.lineHeight, alignment: .leading)
        .opacity(opacity)
    }
}

struct LevelBars: View {
    let levels: [CGFloat]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule()
                    .frame(width: 3, height: max(3, 16 * levels[index]))
            }
        }
        .frame(height: 16)
    }
}

struct LeadGlyph: View {
    let levels: [CGFloat]
    let stage: HUDModel.Stage

    var body: some View {
        ZStack {
            switch stage {
            case .waking, .listening, .finishing:
                LevelBars(levels: levels)
                    .transition(.blurReplace)
            case .rewriting:
                Image(systemName: "wand.and.stars")
                    .fontWeight(.medium)
                    .foregroundStyle(.tint)
                    .symbolEffect(.pulse.byLayer, isActive: !Motion.reduce)
                    .transition(.blurReplace)
            case .inserted:
                DrawnCheckmark()
            case .copied:
                Image(systemName: "doc.on.clipboard")
                    .foregroundStyle(.secondary)
                    .transition(.blurReplace)
            case .undone:
                Image(systemName: "arrow.uturn.backward")
                    .fontWeight(.medium)
                    .transition(.blurReplace)
            case .cancelled:
                Image(systemName: "xmark")
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                    .transition(.blurReplace)
            case .empty:
                Image(systemName: "mic.slash")
                    .foregroundStyle(.secondary)
                    .transition(.blurReplace)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .transition(.blurReplace)
            case .idle:
                Color.clear
            }
        }
        .font(.system(size: 14))
        .frame(width: 22, height: 20)
    }
}

struct DrawnCheckmark: View {
    var body: some View {
        let mark = Image(systemName: "checkmark")
            .fontWeight(.semibold)
            .foregroundStyle(.green)
        if #available(macOS 26, *) {
            mark.transition(.symbolEffect(.drawOn))
        } else {
            mark.transition(.symbolEffect(.appear))
        }
    }
}

struct StatusLine: View {
    @ObservedObject var model: HUDModel
    let stage: HUDModel.Stage
    let dictation: DictationController

    var body: some View {
        ZStack(alignment: .leading) {
            switch stage {
            case .waking:
                HStack(spacing: 8) {
                    Text("正在唤醒模型")
                    Text("可以直接说")
                        .foregroundStyle(.secondary)
                }
                .transition(.blurReplace)
            case .listening:
                HStack(spacing: 8) {
                    Text("正在听")
                    Text(model.timer)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                    if let styleName = model.styleName {
                        StyleTag(name: styleName)
                    }
                }
                .transition(.blurReplace)
            case .finishing:
                Text("整理中")
                    .transition(.blurReplace)
            case .rewriting:
                HStack(spacing: 8) {
                    Text("改写中")
                    if let styleName = model.styleName {
                        StyleTag(name: styleName)
                    }
                }
                .transition(.blurReplace)
            case .inserted:
                NoteLine(note: model.note) {
                    HStack(spacing: 12) {
                        Text(model.note == nil ? "已插入" : "已插入原文")
                        Button("撤销") {
                            dictation.undoInsertion()
                        }
                        .buttonStyle(HUDActionStyle())
                    }
                }
                .transition(.blurReplace)
            case .copied:
                NoteLine(note: model.note) {
                    Text(model.note == nil ? "已复制到剪贴板" : "已把原文复制到剪贴板")
                }
                .transition(.blurReplace)
            case .undone:
                Text("已撤销")
                    .transition(.blurReplace)
            case .cancelled:
                Text("已取消")
                    .transition(.blurReplace)
            case .empty:
                Text("没有听到声音")
                    .transition(.blurReplace)
            case let .failed(failure):
                FailureLine(failure: failure, dictation: dictation)
                    .transition(.blurReplace)
            case .idle:
                EmptyView()
            }
        }
        .font(.system(size: 14, weight: .medium))
        .fixedSize()
        .frame(minHeight: 20)
    }
}

struct StyleTag: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.quaternary, in: .capsule)
    }
}

struct NoteLine<Title: View>: View {
    let note: String?
    @ViewBuilder let title: Title

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            title
                .frame(height: 20)
            if let note {
                DetailText(text: note)
            }
        }
    }
}

struct DetailText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .frame(width: min(TokenLayout.width(of: text, size: 12), 380), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct FailureLine: View {
    let failure: DictationController.Failure
    let dictation: DictationController

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Text(failure.message)
                if let action = failure.action {
                    Button(action.title) {
                        dictation.performFailureAction()
                    }
                    .buttonStyle(HUDActionStyle())
                }
            }
            .frame(height: 20)
            if let detail = failure.detail {
                DetailText(text: detail)
            }
        }
    }
}

struct HUDActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.tint)
            .opacity(configuration.isPressed ? 0.55 : 1)
            .contentShape(.rect)
    }
}

struct HUDMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

extension View {
    @ViewBuilder
    func hudSurface(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            background {
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                HUDMaterial()
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
            }
        }
    }
}
