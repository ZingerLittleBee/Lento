import AppKit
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
        let view = OnboardingView { [weak self] in
            self?.finish()
        }
        let controller = NSHostingController(rootView: view.appContext(context))
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.title = "欢迎使用 Lento"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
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

    private var modelReady: Bool {
        models.activeTier != nil
    }

    private var canReuse: Bool {
        models.importable.contains { $0.tier != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                Text("欢迎使用 Lento")
                    .font(.title.weight(.semibold))
                Text("按住一个键说话，松开就变成文字。准备好下面三件事就能开始。")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 34)
            .padding(.horizontal, 40)

            Form {
                Section {
                    LabeledContent {
                        PermissionStatus(granted: microphoneGranted) {
                            requestMicrophone()
                        }
                    } label: {
                        Text("麦克风")
                        Text("用来听你说话，声音不会离开这台 Mac")
                    }
                    LabeledContent {
                        PermissionStatus(granted: accessibilityGranted) {
                            Permissions.promptAccessibility()
                            Permissions.openSettings(.accessibility)
                        }
                    } label: {
                        Text("辅助功能")
                        Text("用来响应快捷键，并把文字放到光标所在的位置")
                    }
                    LabeledContent {
                        modelAction
                    } label: {
                        Text("语音模型")
                        Text(modelCaption)
                    }
                }
                Section {
                    TextField("试一试", text: $sample, prompt: Text(modelReady ? "说出来的话会出现在这里" : "模型准备好之后就能试了"), axis: .vertical)
                        .lineLimit(3, reservesSpace: true)
                        .labelsHidden()
                } header: {
                    Text("试一试")
                } footer: {
                    Text("点一下输入框，按住 \(settings.triggerKey.shortLabel) 说一句话，松开后文字会出现在框里。")
                        .formFooter()
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Text(footnote)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .padding(.leading, 10)
                Spacer(minLength: 12)
                Button("开始使用", action: finish)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!modelReady)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .frame(width: 560)
        .animation(Motion.soft, value: modelReady)
        .task {
            while !Task.isCancelled {
                microphoneGranted = Permissions.microphoneGranted
                accessibilityGranted = Permissions.accessibilityGranted
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var footnote: String {
        if !modelReady {
            return "模型准备好之后就可以开始。"
        }
        if !microphoneGranted || !accessibilityGranted {
            return "权限可以稍后在设置里补上。"
        }
        return "之后 Lento 会待在菜单栏里。"
    }

    private var modelCaption: String {
        if let tier = models.activeTier {
            return "\(tier.title)，只在本机运行"
        }
        if models.importing {
            return "正在复用 Chime 已下载的模型"
        }
        if let failure = models.failures[.standard] {
            return failure
        }
        if canReuse {
            return "这台 Mac 上已有 Chime 下载的模型，可以直接使用"
        }
        return "只在本机运行，下载约 \(Formatters.megabytes(ModelItem.standard.archiveBytes + ModelItem.editTagger.archiveBytes))"
    }

    private var modelState: String {
        if modelReady {
            return "ready"
        }
        if models.importing {
            return "importing"
        }
        if models.downloads[.standard] != nil {
            return "downloading"
        }
        return canReuse ? "reuse" : "download"
    }

    private var modelAction: some View {
        ZStack(alignment: .trailing) {
            if modelReady {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("已就绪")
                        .foregroundStyle(.secondary)
                }
                .transition(.blurReplace)
            } else if models.importing {
                ProgressView()
                    .controlSize(.small)
                    .transition(.blurReplace)
            } else if let state = models.downloads[.standard] {
                HStack(spacing: 8) {
                    Text("\(Int((state.fraction * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                    ProgressView(value: state.fraction)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    Button("取消下载", systemImage: "xmark.circle.fill") {
                        models.cancelDownload(.standard)
                        models.cancelDownload(.editTagger)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("取消下载")
                }
                .transition(.blurReplace)
            } else if canReuse {
                HStack(spacing: 8) {
                    Button("重新下载") {
                        downloadStandard()
                    }
                    Button("直接使用") {
                        models.importFromChime()
                    }
                }
                .transition(.blurReplace)
            } else {
                Button("下载") {
                    downloadStandard()
                }
                .transition(.blurReplace)
            }
        }
        .animation(Motion.soft, value: modelState)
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
