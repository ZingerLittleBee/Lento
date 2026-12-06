import AppKit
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

    func host<Content: View>(_ view: Content) {
        let host = FirstMouseHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        contentView = host
    }

    func place(topLeft point: NSPoint) {
        setFrameOrigin(NSPoint(x: point.x, y: point.y - frame.height))
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class HUDController {
    private let dictation: Dictation
    private let status: StatusItemController
    private let bottom = HUDPanel(size: NSSize(width: 760, height: 360))
    private let bubble = HUDPanel(size: NSSize(width: 560, height: 320))
    private let pill = HUDPanel(size: NSSize(width: 280, height: 80))
    private let drop = HUDPanel(size: NSSize(width: 560, height: 400))
    private var hideToken = 0

    init(dictation: Dictation, status: StatusItemController) {
        self.dictation = dictation
        self.status = status
        bottom.host(CapsuleHUD(dictation: dictation))
        bubble.host(CaretBubble(dictation: dictation))
        pill.host(CaretPill(dictation: dictation))
        drop.host(MenuBarHUD(dictation: dictation))
        dictation.phaseObservers.append { [weak self] phase in
            self?.update(phase)
        }
    }

    private var panels: [HUDPanel] {
        [bottom, bubble, pill, drop]
    }

    private var interactivePanel: HUDPanel {
        switch dictation.presentation {
        case .capsule: bottom
        case .caret: pill
        case .menuBar: drop
        }
    }

    private func update(_ phase: Dictation.Phase) {
        hideToken += 1
        switch phase {
        case .listening:
            switch dictation.presentation {
            case .capsule:
                placeBottom()
                bottom.orderFrontRegardless()
            case .caret:
                if let caret = dictation.startCaret {
                    bubble.place(topLeft: NSPoint(x: caret.minX - 12, y: caret.minY - 2))
                }
                bubble.orderFrontRegardless()
            case .menuBar:
                placeDrop()
                drop.orderFrontRegardless()
            }
        case .done, .undone:
            if dictation.presentation == .caret, let caret = dictation.endCaret ?? dictation.startCaret {
                if phase == .done {
                    pill.place(topLeft: NSPoint(x: caret.minX - 12, y: caret.minY - 2))
                }
                pill.orderFrontRegardless()
            }
        case .idle:
            let token = hideToken
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: Motion.delay(450))
                guard let self, self.hideToken == token else { return }
                for panel in self.panels {
                    panel.orderOut(nil)
                }
            }
        case .finishing, .cancelled, .silent:
            break
        }
        let interactive = interactivePanel
        for panel in panels {
            panel.ignoresMouseEvents = !(phase == .done && panel === interactive)
        }
    }

    private func placeBottom() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        bottom.setFrameOrigin(NSPoint(x: frame.midX - bottom.frame.width / 2, y: frame.minY + 8))
    }

    private func placeDrop() {
        guard let button = status.buttonFrame else {
            placeBottom()
            return
        }
        let screen = NSScreen.screens.first { $0.frame.intersects(button) } ?? NSScreen.main
        let limit = screen?.frame.maxX ?? button.maxX + 40
        let right = min(button.maxX + 14, limit - 4)
        drop.place(topLeft: NSPoint(x: right - drop.frame.width, y: button.minY))
    }
}

struct TokenView: View {
    let token: Token
    let size: CGFloat
    let lineHeight: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Text(token.text)
            if token.settled, !token.punct.isEmpty {
                Text(token.punct)
                    .transition(.blurReplace)
            }
        }
        .font(.system(size: size))
        .fixedSize()
        .frame(width: Self.width(of: token, size: size), height: lineHeight, alignment: .leading)
        .opacity(token.collapsed ? 0 : token.tail ? 0.42 : 1)
        .blur(radius: token.collapsed ? 3 : 0)
    }

    static func width(of token: Token, size: CGFloat) -> CGFloat {
        guard !token.collapsed else { return 0 }
        let text = token.text + (token.settled ? token.punct : "")
        let measured = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)])
        return ceil(measured.width)
    }
}

struct TokenFlow: View {
    let tokens: [Token]
    let size: CGFloat
    let lineHeight: CGFloat
    let maxWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 0) {
                    ForEach(line) { token in
                        TokenView(token: token, size: size, lineHeight: lineHeight)
                            .transition(.blurReplace)
                    }
                }
            }
        }
    }

    private var lines: [[Token]] {
        var result: [[Token]] = [[]]
        var x: CGFloat = 0
        for token in tokens {
            let width = TokenView.width(of: token, size: size)
            if x > 0, width > 0, x + width > maxWidth {
                result.append([])
                x = 0
            }
            result[result.count - 1].append(token)
            x += width
        }
        return result
    }
}

struct LevelBars: View {
    let levels: [Double]
    var count = 5
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2.5
    var height: CGFloat = 16

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<count, id: \.self) { index in
                let level = levels[(index + (levels.count - count) / 2) % levels.count]
                Capsule()
                    .frame(width: barWidth, height: max(barWidth, height * level))
            }
        }
        .frame(height: height)
    }
}

struct LeadGlyph: View {
    let dictation: Dictation
    var compact = false

    var body: some View {
        ZStack {
            switch dictation.phase {
            case .listening, .finishing:
                LevelBars(
                    levels: dictation.levels,
                    count: compact ? 3 : 5,
                    barWidth: compact ? 2.5 : 3,
                    spacing: compact ? 2 : 2.5,
                    height: compact ? 12 : 16
                )
                .transition(.blurReplace)
            case .done:
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(.green)
                    .transition(.symbolEffect(.drawOn))
            case .undone:
                Image(systemName: "arrow.uturn.backward")
                    .fontWeight(.medium)
                    .transition(.blurReplace)
            case .cancelled:
                Image(systemName: "xmark")
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                    .transition(.blurReplace)
            case .silent:
                Image(systemName: "mic.slash")
                    .foregroundStyle(.secondary)
                    .transition(.blurReplace)
            case .idle:
                Color.clear
            }
        }
        .font(.system(size: compact ? 12 : 14))
        .frame(width: compact ? 16 : 22, height: compact ? 18 : 20)
    }
}

struct UndoButton: View {
    let dictation: Dictation

    var body: some View {
        Button("撤销") {
            dictation.undo()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .fontWeight(.semibold)
    }
}

struct StatusLine: View {
    let dictation: Dictation

    var body: some View {
        ZStack(alignment: .leading) {
            switch dictation.phase {
            case .listening:
                HStack(spacing: 8) {
                    Text("正在听")
                    Text(dictation.timerText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                .transition(.blurReplace)
            case .finishing:
                Text("整理中")
                    .transition(.blurReplace)
            case .done:
                HStack(spacing: 12) {
                    Text("已插入")
                    UndoButton(dictation: dictation)
                }
                .transition(.blurReplace)
            case .undone:
                Text("已撤销")
                    .transition(.blurReplace)
            case .cancelled:
                Text("已取消")
                    .transition(.blurReplace)
            case .silent:
                Text("没有听到声音")
                    .transition(.blurReplace)
            case .idle:
                EmptyView()
            }
        }
        .font(.system(size: 14, weight: .medium))
        .fixedSize()
    }
}

struct CapsuleHUD: View {
    let dictation: Dictation

    var body: some View {
        ZStack(alignment: .bottom) {
            if dictation.presentation == .capsule, dictation.phase != .idle {
                CapsuleBody(dictation: dictation)
                    .transition(Materialize(anchor: .bottom, scale: 0.6, offset: CGSize(width: 0, height: 12)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 26)
    }
}

struct CapsuleBody: View {
    let dictation: Dictation

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            LeadGlyph(dictation: dictation)
            ZStack(alignment: .topLeading) {
                if dictation.showsText {
                    TokenFlow(tokens: dictation.tokens, size: 15, lineHeight: 22, maxWidth: 440)
                        .id(dictation.textVersion)
                        .transition(.blurReplace)
                } else {
                    StatusLine(dictation: dictation)
                        .frame(height: 20)
                        .transition(.blurReplace)
                }
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, 18)
        .padding(.vertical, dictation.showsText ? 11 : 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}

struct CaretBubble: View {
    let dictation: Dictation

    private var visible: Bool {
        guard dictation.presentation == .caret else { return false }
        switch dictation.phase {
        case .listening, .finishing, .cancelled, .silent: return true
        case .idle, .done, .undone: return false
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if visible {
                HStack(alignment: .top, spacing: 7) {
                    LeadGlyph(dictation: dictation, compact: true)
                    if dictation.showsText {
                        TokenFlow(tokens: dictation.tokens, size: 13, lineHeight: 18, maxWidth: 320)
                            .id(dictation.textVersion)
                            .transition(.blurReplace)
                    } else if dictation.phase == .cancelled || dictation.phase == .silent {
                        Text(dictation.phase == .cancelled ? "已取消" : "没有听到声音")
                            .font(.system(size: 13, weight: .medium))
                            .frame(height: 18)
                            .fixedSize()
                            .transition(.blurReplace)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, dictation.showsText || dictation.phase == .cancelled || dictation.phase == .silent ? 12 : 8)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .rect(cornerRadius: 15))
                .transition(Materialize(anchor: .topLeading, scale: 0.25))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, 12)
        .padding(.top, 6)
    }
}

struct CaretPill: View {
    let dictation: Dictation

    private var visible: Bool {
        dictation.presentation == .caret && (dictation.phase == .done || dictation.phase == .undone)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if visible {
                HStack(spacing: 6) {
                    LeadGlyph(dictation: dictation, compact: true)
                    if dictation.phase == .done {
                        UndoButton(dictation: dictation)
                            .transition(.blurReplace)
                    } else {
                        Text("已撤销")
                            .transition(.blurReplace)
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.leading, 8)
                .padding(.trailing, 11)
                .frame(height: 28)
                .glassEffect(.regular, in: .capsule)
                .transition(Materialize(anchor: .topLeading, scale: 0.5))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, 12)
        .padding(.top, 6)
    }
}

struct MenuBarHUD: View {
    let dictation: Dictation

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if dictation.presentation == .menuBar, dictation.phase != .idle {
                MenuBarBody(dictation: dictation)
                    .transition(Materialize(anchor: .top, scale: 0.7, offset: CGSize(width: 0, height: -14)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, 8)
        .padding(.trailing, 8)
    }
}

struct MenuBarBody: View {
    let dictation: Dictation

    private var title: String {
        switch dictation.phase {
        case .listening: "正在听"
        case .finishing: "整理中"
        case .done: "已插入"
        case .undone: "已撤销"
        case .cancelled: "已取消"
        case .silent: "没有听到声音"
        case .idle: ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LeadGlyph(dictation: dictation)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .contentTransition(.interpolate)
                Spacer(minLength: 18)
                if dictation.phase == .listening {
                    Text(dictation.timerText)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .transition(.blurReplace)
                } else if dictation.phase == .done {
                    UndoButton(dictation: dictation)
                        .font(.system(size: 13))
                        .transition(.blurReplace)
                }
            }
            if dictation.showsText {
                TokenFlow(tokens: dictation.tokens, size: 14, lineHeight: 21, maxWidth: 330)
                    .frame(width: 330, alignment: .leading)
                    .id(dictation.textVersion)
                    .transition(.blurReplace)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .fixedSize()
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}
