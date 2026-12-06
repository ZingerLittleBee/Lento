import AppKit
import Combine
import SwiftUI

@MainActor
final class OnboardingWindowController {
    private let context: AppContext
    private var window: NSWindow?

    var onFinish: (() -> Void)?

    init(context: AppContext) {
        self.context = context
    }

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 608),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "欢迎使用 Lento"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        let view = OnboardingView { [weak self] in
            self?.finish()
        }
        let hosting = NSHostingView(rootView: view.appContext(context))
        hosting.sizingOptions = []
        window.contentView = hosting
        window.center()
        return window
    }

    private func finish() {
        context.settings.onboardingDone = true
        window?.close()
        onFinish?()
    }
}

struct OnboardingView: View {
    let finish: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var models: ModelManager
    @State private var microphoneGranted = Permissions.microphoneGranted
    @State private var accessibilityGranted = Permissions.accessibilityGranted
    @State private var sample = ""

    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var modelReady: Bool {
        models.activeTier != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                AppGlyph(size: 44)
                Text("欢迎使用 Lento")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("按住一个键说话，松开就变成文字。准备好下面三件事就能开始。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.top, 44)
            .padding(.bottom, 22)

            Card {
                OnboardingStep(
                    index: 1,
                    title: "允许使用麦克风",
                    caption: "用来听你说话，声音不会离开这台 Mac",
                    done: microphoneGranted
                ) {
                    Button("允许") {
                        requestMicrophone()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                RowDivider()
                OnboardingStep(
                    index: 2,
                    title: "允许辅助功能",
                    caption: "用来响应快捷键，并把文字放到光标所在的位置",
                    done: accessibilityGranted
                ) {
                    Button("打开系统设置") {
                        Permissions.promptAccessibility()
                        Permissions.openSettings(.accessibility)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                RowDivider()
                OnboardingStep(
                    index: 3,
                    title: "准备语音模型",
                    caption: modelCaption,
                    done: modelReady
                ) {
                    modelActions
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    SectionLabel(text: "试一试")
                    Text("点一下输入框，按住")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                    Keycap(text: settings.triggerKey.shortLabel)
                    Text("说一句话")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                }
                TextEditor(text: $sample)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(height: 92)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                    .overlay(alignment: .topLeading) {
                        if sample.isEmpty {
                            Text(modelReady ? "说出来的话会出现在这里…" : "模型准备好之后就能试了")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.tertiary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .padding(.top, 22)

            Spacer(minLength: 16)

            HStack(spacing: 12) {
                Text(footnote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.tertiary)
                Spacer()
                Button("开始使用", action: finish)
                    .buttonStyle(PrimaryButtonStyle(height: 34))
                    .disabled(!modelReady)
            }
        }
        .padding(.horizontal, 36)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.surface)
        .ignoresSafeArea()
        .onReceive(refresh) { _ in
            microphoneGranted = Permissions.microphoneGranted
            accessibilityGranted = Permissions.accessibilityGranted
        }
    }

    private var footnote: String {
        if !modelReady {
            return "模型准备好之后就可以开始。"
        }
        if !microphoneGranted || !accessibilityGranted {
            return "权限可以稍后在「通用」里补上。"
        }
        return "之后 Lento 会待在菜单栏里。"
    }

    private var modelCaption: String {
        if let tier = models.activeTier {
            return "\(tier.title) 已就绪"
        }
        if models.importing {
            return "正在复用现有模型…"
        }
        if let failure = models.failures[.standard] {
            return failure
        }
        if models.importable.contains(where: { $0.tier != nil }) {
            return "检测到 Chime 已下载的模型，可以直接复用"
        }
        return "只在本机运行，下载约 \(Formatters.megabytes(ModelItem.standard.archiveBytes + ModelItem.editTagger.archiveBytes))"
    }

    @ViewBuilder
    private var modelActions: some View {
        if models.importing {
            ProgressView()
                .controlSize(.small)
        } else if let state = models.downloads[.standard] {
            HStack(spacing: 8) {
                ProgressView(value: state.fraction)
                    .progressViewStyle(.linear)
                    .tint(Theme.accent)
                    .frame(width: 110)
                Text("\(Int((state.fraction * 100).rounded()))%")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 34, alignment: .trailing)
                Button("取消") {
                    models.cancelDownload(.standard)
                    models.cancelDownload(.editTagger)
                }
                .buttonStyle(QuietButtonStyle())
            }
        } else if models.importable.contains(where: { $0.tier != nil }) {
            HStack(spacing: 8) {
                Button("重新下载") {
                    downloadStandard()
                }
                .buttonStyle(SecondaryButtonStyle())
                Button("复用现有模型") {
                    models.importFromChime()
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        } else {
            Button("下载") {
                downloadStandard()
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    private func downloadStandard() {
        models.download(.standard)
        if !models.installed.contains(.editTagger) {
            models.download(.editTagger)
        }
    }

    private func requestMicrophone() {
        if Permissions.microphoneStatus == .notDetermined {
            Task {
                microphoneGranted = await Permissions.requestMicrophone()
            }
        } else {
            Permissions.openSettings(.microphone)
        }
    }
}

private struct OnboardingStep<Action: View>: View {
    let index: Int
    let title: String
    let caption: String
    let done: Bool
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(done ? Theme.success : Theme.field)
                    .frame(width: 24, height: 24)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Text("\(index)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(caption)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            if !done {
                action()
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 62)
    }
}
