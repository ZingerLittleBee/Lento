import AppKit
import Combine
import SwiftUI

final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class HUDController {
    private static let size = NSSize(width: 668, height: 176)
    private static let bottomInset: CGFloat = 20

    private let panel: HUDPanel
    private var cancellable: AnyCancellable?
    private var visible = false
    private var hideToken = 0

    init(dictation: DictationController) {
        panel = HUDPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let host = FirstMouseHostingView(rootView: HUDView(dictation: dictation, meter: dictation.meter))
        host.frame = NSRect(origin: .zero, size: Self.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        cancellable = dictation.$phase
            .map { $0 != .idle }
            .removeDuplicates()
            .sink { [weak self] shouldShow in
                self?.setVisible(shouldShow)
            }
    }

    private func setVisible(_ shouldShow: Bool) {
        guard shouldShow != visible else { return }
        visible = shouldShow
        hideToken += 1
        if shouldShow {
            position()
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                panel.animator().alphaValue = 1
            }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }
        let token = hideToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, self.hideToken == token, !self.visible else { return }
            self.panel.orderOut(nil)
        }
    }

    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen else { return }
        let area = screen.visibleFrame
        let origin = NSPoint(
            x: area.midX - Self.size.width / 2,
            y: area.minY + Self.bottomInset
        )
        panel.setFrame(NSRect(origin: origin, size: Self.size), display: true)
    }
}

struct HUDView: View {
    @ObservedObject var dictation: DictationController
    let meter: DictationMeter

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            capsule
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 22)
        .frame(width: 668, height: 176, alignment: .bottom)
    }

    private var capsule: some View {
        HStack(alignment: .center, spacing: 14) {
            leading
                .frame(width: 44, height: 32)
            message
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 13)
        .frame(width: 620)
        .frame(minHeight: 58)
        .background(Theme.hudBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        .environment(\.colorScheme, .dark)
        .onHover { dictation.setHovering($0) }
        .animation(.easeOut(duration: 0.16), value: dictation.phase)
    }

    @ViewBuilder
    private var leading: some View {
        switch dictation.phase {
        case .idle:
            Color.clear
        case .waking, .finishing:
            ProgressView()
                .controlSize(.small)
                .tint(.white)
        case .listening:
            Waveform(meter: meter)
        case .inserted:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(Theme.accent)
        case .copied:
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 19))
                .foregroundStyle(Theme.accent)
        case .empty:
            Image(systemName: "waveform.slash")
                .font(.system(size: 20))
                .foregroundStyle(.white.opacity(0.55))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20))
                .foregroundStyle(Theme.accent)
        }
    }

    @ViewBuilder
    private var message: some View {
        switch dictation.phase {
        case .idle:
            EmptyView()
        case .waking:
            titled("正在唤醒模型…", detail: "第一次会慢几秒，可以直接开始说")
        case .listening:
            if dictation.stableText.isEmpty, dictation.tailText.isEmpty {
                titled("正在聆听", detail: listeningHint)
            } else {
                preview(dimmed: false)
            }
        case .finishing:
            if dictation.stableText.isEmpty, dictation.tailText.isEmpty {
                titled("整理中…", detail: nil)
            } else {
                preview(dimmed: true)
            }
        case let .inserted(appName):
            titled(appName.map { "已插入到 \($0)" } ?? "已插入", detail: dictation.resultText)
        case .copied:
            titled("已复制到剪贴板", detail: "按 ⌘V 粘贴到任何地方")
        case .empty:
            titled("没有听到声音", detail: "按住 \(dictation.triggerLabel) 再说一次")
        case let .failed(failure):
            titled(failure.message, detail: failure.detail)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch dictation.phase {
        case .listening, .waking:
            HStack(spacing: 8) {
                if dictation.locked {
                    Text("已锁定")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                ElapsedLabel(meter: meter)
                if dictation.locked {
                    HUDButton(title: "取消", key: "esc", prominent: false) {
                        dictation.cancel()
                    }
                    HUDButton(title: "完成", key: dictation.triggerLabel, prominent: true) {
                        dictation.finish()
                    }
                }
            }
        case .finishing:
            Text("整理中")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
        case .inserted:
            HStack(spacing: 8) {
                HUDButton(title: "撤销", key: nil, prominent: false) {
                    dictation.undoInsertion()
                }
                HUDButton(title: "复制", key: nil, prominent: false) {
                    dictation.copyResult()
                }
            }
        case let .failed(failure):
            if let action = failure.action {
                HUDButton(title: action.title, key: nil, prominent: true) {
                    dictation.performFailureAction()
                }
            }
        case .idle, .copied, .empty:
            EmptyView()
        }
    }

    private var listeningHint: String {
        if dictation.locked {
            return "免按模式，再按一次 \(dictation.triggerLabel) 完成"
        }
        return "松开 \(dictation.triggerLabel) 完成，esc 取消"
    }

    private func titled(_ title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func preview(dimmed: Bool) -> some View {
        var stable = AttributedString(dictation.stableText)
        stable.foregroundColor = Color.white.opacity(dimmed ? 0.6 : 0.96)
        var tail = AttributedString(dictation.tailText)
        tail.foregroundColor = Color.white.opacity(dimmed ? 0.4 : 0.5)
        return Text(stable + tail)
            .font(.system(size: 15))
            .lineSpacing(3)
            .lineLimit(3)
            .truncationMode(.head)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct HUDButton: View {
    let title: String
    let key: String?
    let prominent: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                if let key {
                    Text(key)
                        .font(.system(size: 10.5, weight: .medium))
                        .opacity(0.7)
                }
            }
            .foregroundStyle(prominent ? Theme.onAccent : Color.white.opacity(0.92))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(prominent ? Theme.accent : Color.white.opacity(hovering ? 0.2 : 0.12))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct ElapsedLabel: View {
    @ObservedObject var meter: DictationMeter

    var body: some View {
        Text(Formatters.clock(meter.elapsed))
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
    }
}

struct Waveform: View {
    @ObservedObject var meter: DictationMeter
    var color: Color = Theme.accent
    var maxHeight: CGFloat = 26

    private static let shape: [CGFloat] = [0.34, 0.58, 0.82, 0.62, 1, 0.7, 0.88, 0.52, 0.3]

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Self.shape.indices, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: 2.5, height: height(for: index))
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.09), value: meter.level)
    }

    private func height(for index: Int) -> CGFloat {
        let level = CGFloat(min(1, max(0, meter.level)))
        let eased = level.squareRoot()
        return 4 + (maxHeight - 4) * eased * Self.shape[index]
    }
}
