import AppKit
import SwiftUI

struct TranscribePage: View {
    @EnvironmentObject private var transcriber: FileTranscriber
    @State private var dropTargeted = false

    var body: some View {
        Page(title: "文件转写", subtitle: "把录音或视频拖进来，在这台 Mac 上转成文字") {
            Button("选择文件…") {
                transcriber.pickFiles()
            }
            .buttonStyle(PrimaryButtonStyle())
        } content: {
            if transcriber.jobs.isEmpty {
                DropZone(targeted: dropTargeted) {
                    transcriber.pickFiles()
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 28)
            } else {
                HStack(spacing: 0) {
                    jobList
                        .frame(width: 288)
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(width: 1)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 1)
                }
                .overlay {
                    if dropTargeted {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                            .background(Theme.tint.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                Text("松开开始转写")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Theme.accentText)
                            )
                            .padding(12)
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            transcriber.add(urls)
            return true
        } isTargeted: { targeted in
            dropTargeted = targeted
        }
    }

    private var jobList: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(transcriber.jobs) { job in
                    JobRow(job: job, selected: job.id == transcriber.selectedJobID)
                }
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let job = transcriber.selectedJob {
            TranscriptDetail(job: job)
        } else {
            EmptyState(symbol: "doc.text", title: "选一个文件", message: "左边选中一条，就能看到它的文字。")
        }
    }
}

private struct DropZone: View {
    let targeted: Bool
    let pick: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(targeted ? Theme.accentText : Theme.tertiary)
            Text(targeted ? "松开开始转写" : "把音频或视频拖到这里")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("支持 m4a、mp3、wav、mp4、mov 等常见格式，长录音会自动分段")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.secondary)
            Button("选择文件…", action: pick)
                .buttonStyle(SecondaryButtonStyle())
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(targeted ? Theme.tint : Theme.field.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    targeted ? Theme.accent : Theme.border,
                    style: StrokeStyle(lineWidth: targeted ? 2 : 1.5, dash: [6, 5])
                )
        )
    }
}

private struct JobRow: View {
    let job: TranscriptJob
    let selected: Bool

    @EnvironmentObject private var transcriber: FileTranscriber
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(job.fileName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if job.status == .running {
                    ProgressView(value: job.progress)
                        .progressViewStyle(.linear)
                        .tint(Theme.accent)
                        .controlSize(.small)
                }
                Text(statusLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(job.status == .failed ? Theme.danger : Theme.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            if hovering {
                actions
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Theme.tint : (hovering ? Theme.field : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? Theme.tintBorder : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            transcriber.selectedJobID = job.id
        }
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var actions: some View {
        if job.isActive {
            iconButton("xmark", help: "取消") {
                transcriber.cancel(job.id)
            }
        } else {
            if job.status != .done {
                iconButton("arrow.clockwise", help: "重试") {
                    transcriber.retry(job.id)
                }
            }
            iconButton("trash", help: "移除") {
                transcriber.remove(job.id)
            }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var statusLine: String {
        switch job.status {
        case .queued:
            return "排队中"
        case .running:
            let percent = Int((job.progress * 100).rounded())
            return job.duration > 0 ? "转写中 \(percent)% · 共 \(Formatters.clock(job.duration))" : "正在读取…"
        case .done:
            return "已完成 · \(Formatters.clock(job.duration))"
        case .failed:
            return job.error ?? "转写失败"
        case .cancelled:
            return "已取消"
        }
    }
}

private struct TranscriptDetail: View {
    let job: TranscriptJob

    @EnvironmentObject private var transcriber: FileTranscriber
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.fileName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 8)
                Button(copied ? "已复制" : "复制全文") {
                    TextInserter.copy(job.fullText)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        copied = false
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(job.segments.isEmpty)
                Menu {
                    Button("纯文本（.txt）") {
                        transcriber.export(job, as: .txt)
                    }
                    Button("Markdown（.md）") {
                        transcriber.export(job, as: .md)
                    }
                    Button("字幕（.srt）") {
                        transcriber.export(job, as: .srt)
                    }
                } label: {
                    Text("导出")
                }
                .menuStyle(.button)
                .fixedSize()
                .disabled(job.segments.isEmpty)
            }
            .padding(.horizontal, 22)
            .frame(height: 58)
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if job.segments.isEmpty {
            switch job.status {
            case .queued:
                EmptyState(symbol: "hourglass", title: "排队中", message: "前面的文件转完就轮到它。")
            case .running:
                EmptyState(symbol: "waveform", title: "正在转写", message: "文字会一段一段出现在这里。")
            case .failed:
                EmptyState(symbol: "exclamationmark.triangle", title: "这个文件没有转成功", message: job.error ?? "可以重试一次。")
            case .cancelled:
                EmptyState(symbol: "xmark.circle", title: "已取消", message: "在左边点重试可以重新开始。")
            case .done:
                EmptyState(symbol: "waveform.slash", title: "没有内容", message: "这个文件里没有听到说话声。")
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(job.segments, id: \.self) { segment in
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text(Formatters.clock(segment.start))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(Theme.tertiary)
                                .frame(width: 44, alignment: .leading)
                            Text(segment.text)
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.ink)
                                .lineSpacing(5)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
            }
        }
    }

    private var summary: String {
        let characters = job.segments.reduce(0) { $0 + $1.text.count }
        var parts: [String] = []
        if job.duration > 0 {
            parts.append("时长 \(Formatters.clock(job.duration))")
        }
        if characters > 0 {
            parts.append("\(characters) 字")
        }
        if job.status == .running {
            parts.append("转写中")
        }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}
