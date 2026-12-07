import AppKit
import SwiftUI

struct APISettings: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var api: LocalAPIServer
    @EnvironmentObject private var models: ModelManager
    @EnvironmentObject private var navigation: Navigation

    private var baseURL: String {
        "http://127.0.0.1:\(settings.apiPort)/v1"
    }

    private var example: String {
        "curl \(baseURL)/audio/transcriptions \\\n  -F file=@recording.m4a"
    }

    var body: some View {
        SettingsForm {
            Section {
                Toggle(isOn: $settings.apiEnabled) {
                    Text("启用本地接口")
                    Text("其他程序可以用 OpenAI 的语音转文字接口调用 Lento")
                }
                LabeledContent {
                    TextField("端口", value: $settings.apiPort, format: .number.grouping(.never))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 72)
                } label: {
                    Text("端口")
                    Text("修改后按回车生效")
                }
                LabeledContent("状态") {
                    APIStatusLabel(status: api.status)
                }
                if settings.apiEnabled, models.activeTier == nil {
                    LabeledContent {
                        Button("去下载") {
                            navigation.openSettings?(.model)
                        }
                    } label: {
                        Text("还没有语音模型")
                        Text("下载之前，转写请求都会失败")
                    }
                }
            } footer: {
                Text("只接受这台 Mac 上的请求。转写使用当前的语音模型、词库和输出风格，结果不会存进「记录」。")
                    .formFooter()
            }
            Section {
                LabeledContent {
                    CopyButton(text: baseURL)
                } label: {
                    Text("接口地址")
                    Text(baseURL)
                        .monospaced()
                        .textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("示例")
                        Spacer()
                        CopyButton(text: example)
                    }
                    Text(example)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } header: {
                Text("用法")
            } footer: {
                Text("在 OpenAI SDK 里把 base_url 设成上面的地址，API Key 随便填一个即可。支持 json、text、verbose_json、srt、vtt 几种返回格式，以及 stream 流式输出。")
                    .formFooter()
            }
        }
    }
}

private struct APIStatusLabel: View {
    let status: LocalAPIServer.Status

    var body: some View {
        HStack(spacing: 5) {
            switch status {
            case .off:
                Text("未开启")
                    .foregroundStyle(.secondary)
            case .starting:
                ProgressView()
                    .controlSize(.small)
                Text("正在启动")
                    .foregroundStyle(.secondary)
            case .running:
                Image(systemName: "circle.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(.green)
                Text("正在运行")
                    .foregroundStyle(.secondary)
            case let .failed(message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .animation(Motion.soft, value: status)
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "已拷贝" : "拷贝") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
