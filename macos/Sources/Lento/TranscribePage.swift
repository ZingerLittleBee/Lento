import AppKit
import SwiftUI

struct TranscribePage: View {
    @EnvironmentObject private var transcriber: FileTranscriber
    @EnvironmentObject private var navigation: Navigation
    @State private var targeted = false
    @State private var path: [UUID] = []

    private var active: [TranscriptJob] {
        transcriber.jobs.filter { $0.status == .running } + transcriber.jobs.filter { $0.status == .queued }
    }

    private var finished: [TranscriptJob] {
        transcriber.jobs.filter { !$0.isActive }
    }

    var body: some View {
        NavigationStack(path: $path) {
            overview
                .navigationDestination(for: UUID.self) { id in
                    TranscriptView(jobID: id)
                }
        }
        .fileImporter(
            isPresented: $navigation.importRequested,
            allowedContentTypes: FileTranscriber.supportedTypes,
            allowsMultipleSelection: true
        ) { result in
            if case let .success(urls) = result {
                transcriber.add(urls)
            }
        }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            DropZone(targeted: targeted, expanded: transcriber.jobs.isEmpty) {
                navigation.importRequested = true
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, transcriber.jobs.isEmpty ? 20 : 8)
            if !transcriber.jobs.isEmpty {
                List {
                    if !active.isEmpty {
                        Section("进行中") {
                            ForEach(active) { job in
                                JobLink(job: job)
                            }
                        }
                    }
                    if !finished.isEmpty {
                        Section("已完成") {
                            ForEach(finished) { job in
                                JobLink(job: job)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .transition(.opacity)
            }
        }
        .animation(Motion.soft, value: transcriber.jobs.isEmpty)
        .dropDestination(for: URL.self) { urls, _ in
            transcriber.add(urls)
            return !urls.isEmpty
        } isTargeted: { value in
            withAnimation(Motion.soft) {
                targeted = value
            }
        }
        .toolbar {
            ToolbarItem {
                Button("选择文件…", systemImage: "plus") {
                    navigation.importRequested = true
                }
                .help("选择要转写的音频或视频")
            }
        }
        .navigationSubtitle("全程在这台 Mac 上完成")
    }
}

struct DropZone: View {
    let targeted: Bool
    let expanded: Bool
    let choose: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: expanded ? 40 : 28, weight: .light))
                .foregroundStyle(targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .symbolEffect(.bounce, value: targeted)
                .padding(.bottom, expanded ? 4 : 0)
            Text(targeted ? "松开开始转写" : "把音频或视频拖到这里")
                .font(.headline)
            HStack(spacing: 4) {
                Text("m4a、mp3、wav、mov 等格式都可以，或者")
                    .foregroundStyle(.secondary)
                Button("选择文件…", action: choose)
                    .buttonStyle(.link)
            }
            .font(.callout)
        }
        .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil)
        .frame(height: expanded ? nil : 138)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(targeted ? AnyShapeStyle(Color.accentColor.opacity(0.08)) : AnyShapeStyle(.fill.quinary))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                    style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [6, 4])
                )
        }
        .scaleEffect(targeted ? 1.01 : 1)
    }
}

struct JobLink: View {
    let job: TranscriptJob
    @EnvironmentObject private var transcriber: FileTranscriber

    var body: some View {
        NavigationLink(value: job.id) {
            JobRow(job: job)
        }
        .contextMenu {
            if !job.segments.isEmpty {
                Button("拷贝全文") {
                    TextInserter.copy(job.fullText)
                }
                Menu("导出") {
                    ForEach(TranscriptFormat.allCases) { format in
                        Button(format.title) {
                            transcriber.export(job, as: format)
                        }
                    }
                }
            }
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: job.path)])
            }
            Divider()
            if job.status == .failed || job.status == .cancelled {
                Button("重试") {
                    transcriber.retry(job.id)
                }
            }
            Button("移除", role: .destructive) {
                withAnimation(Motion.soft) {
                    transcriber.remove(job.id)
                }
            }
        }
    }
}

struct JobRow: View {
    let job: TranscriptJob
    @EnvironmentObject private var transcriber: FileTranscriber
    @State private var copied = false

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: Icons.file(job.path))
                .resizable()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if job.status == .running {
                    ProgressView(value: job.progress)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                }
                Text(status)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(job.status == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.vertical, 4)
        .animation(Motion.soft, value: job.status)
    }

    @ViewBuilder
    private var trailing: some View {
        switch job.status {
        case .queued, .running:
            Button("停止", systemImage: "xmark.circle.fill") {
                transcriber.cancel(job.id)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("停止转写")
        case .done:
            Button(copied ? "已拷贝" : "拷贝全文") {
                TextInserter.copy(job.fullText)
                withAnimation(Motion.soft) {
                    copied = true
                }
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    withAnimation(Motion.soft) {
                        copied = false
                    }
                }
            }
            .controlSize(.small)
        case .failed, .cancelled:
            Button("重试", systemImage: "arrow.clockwise") {
                transcriber.retry(job.id)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("重试")
        }
    }

    private var status: String {
        switch job.status {
        case .queued:
            return "排队中"
        case .running:
            guard job.duration > 0 else { return "正在读取…" }
            return "已转写 \(Int((job.progress * 100).rounded()))% · 共 \(Formatters.clock(job.duration))"
        case .done:
            let characters = job.segments.reduce(0) { $0 + $1.text.count }
            return "\(Formatters.clock(job.duration)) · \(characters.formatted()) 字"
        case .failed:
            return job.error ?? "转写失败"
        case .cancelled:
            return "已取消"
        }
    }
}

struct TranscriptView: View {
    let jobID: UUID
    @EnvironmentObject private var transcriber: FileTranscriber
    @EnvironmentObject private var navigation: Navigation
    @EnvironmentObject private var styles: StyleStore
    @EnvironmentObject private var rewriter: Rewriter
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var showsRewrite = false

    private var job: TranscriptJob? {
        transcriber.jobs.first { $0.id == jobID }
    }

    var body: some View {
        page
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("返回", systemImage: "chevron.backward") {
                        dismiss()
                    }
                    .keyboardShortcut("[", modifiers: .command)
                    .help("返回文件列表")
                }
            }
            .onAppear {
                navigation.detailTitle = job?.fileName
                showsRewrite = job?.rewrite != nil
            }
            .onDisappear {
                navigation.detailTitle = nil
            }
            .onChange(of: job?.rewrite == nil) { _, missing in
                if missing {
                    showsRewrite = false
                }
            }
    }

    @ViewBuilder
    private var page: some View {
        if let job {
            Group {
                if showsRewrite, let rewrite = job.rewrite {
                    RewriteView(job: job, rewrite: rewrite)
                } else {
                    content(job)
                }
            }
            .navigationSubtitle(summary(job))
            .toolbar {
                if let rewrite = job.rewrite {
                    ToolbarItem(placement: .principal) {
                        Picker("显示", selection: $showsRewrite) {
                            Text("原文").tag(false)
                            Text(rewrite.styleName).tag(true)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
                ToolbarItemGroup {
                    rewriteMenu(job)
                    Button(copied ? "已拷贝" : "拷贝全文", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        TextInserter.copy(visibleText(job))
                        withAnimation(Motion.soft) {
                            copied = true
                        }
                        Task {
                            try? await Task.sleep(for: .seconds(1.4))
                            withAnimation(Motion.soft) {
                                copied = false
                            }
                        }
                    }
                    .contentTransition(.symbolEffect(.replace))
                    .disabled(visibleText(job).isEmpty)
                    .help("拷贝全文")
                    Menu("导出", systemImage: "square.and.arrow.up") {
                        if showsRewrite, job.rewrite != nil {
                            ForEach([TranscriptFormat.txt, .md]) { format in
                                Button(format.title) {
                                    transcriber.exportRewrite(job, as: format)
                                }
                            }
                        } else {
                            ForEach(TranscriptFormat.allCases) { format in
                                Button(format.title) {
                                    transcriber.export(job, as: format)
                                }
                            }
                        }
                    }
                    .disabled(visibleText(job).isEmpty)
                    .help("导出")
                }
            }
        } else {
            ContentUnavailableView("这个文件已移除", systemImage: "doc")
        }
    }

    private func rewriteMenu(_ job: TranscriptJob) -> some View {
        Menu("改写", systemImage: "wand.and.stars") {
            if rewriter.readiness != .ready {
                Button("先准备改写模型…") {
                    navigation.openSettings?(.model)
                }
                Divider()
            }
            ForEach(styles.styles) { style in
                Button(style.name) {
                    transcriber.rewrite(job.id, with: style)
                    withAnimation(Motion.soft) {
                        showsRewrite = true
                    }
                }
                .disabled(rewriter.readiness != .ready)
            }
            if !styles.styles.isEmpty {
                Divider()
            }
            Button(styles.styles.isEmpty ? "新建风格…" : "管理风格…") {
                navigation.openSettings?(.styles)
            }
            if job.rewrite != nil {
                Button("移除改写结果", role: .destructive) {
                    transcriber.discardRewrite(job.id)
                }
            }
        }
        .disabled(job.segments.isEmpty || job.isActive)
        .help("按自定义风格改写全文")
    }

    private func visibleText(_ job: TranscriptJob) -> String {
        if showsRewrite, let rewrite = job.rewrite {
            return rewrite.status == .running ? "" : rewrite.text
        }
        return job.fullText
    }

    @ViewBuilder
    private func content(_ job: TranscriptJob) -> some View {
        if job.segments.isEmpty {
            switch job.status {
            case .queued:
                ContentUnavailableView("排队中", systemImage: "hourglass", description: Text("前面的文件转完就轮到它"))
            case .running:
                ContentUnavailableView {
                    Label("正在转写", systemImage: "waveform")
                } description: {
                    Text("文字会一段一段出现在这里")
                } actions: {
                    ProgressView(value: job.progress)
                        .frame(width: 160)
                }
            case .failed:
                ContentUnavailableView {
                    Label("没有转写成功", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(job.error ?? "可以再试一次")
                } actions: {
                    Button("重试") {
                        transcriber.retry(job.id)
                    }
                }
            case .cancelled:
                ContentUnavailableView {
                    Label("已取消", systemImage: "xmark.circle")
                } actions: {
                    Button("重新转写") {
                        transcriber.retry(job.id)
                    }
                }
            case .done:
                ContentUnavailableView("没有内容", systemImage: "waveform.slash", description: Text("这个文件里没有听到说话声"))
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(job.segments, id: \.self) { segment in
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text(Formatters.clock(segment.start))
                                .font(.callout)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 48, alignment: .leading)
                            Text(segment.text)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func summary(_ job: TranscriptJob) -> String {
        var parts: [String] = []
        if job.duration > 0 {
            parts.append("时长 \(Formatters.clock(job.duration))")
        }
        let characters = job.segments.reduce(0) { $0 + $1.text.count }
        if characters > 0 {
            parts.append("\(characters.formatted()) 字")
        }
        if job.status == .running {
            parts.append("转写中 \(Int((job.progress * 100).rounded()))%")
        }
        return parts.joined(separator: " · ")
    }
}

struct RewriteView: View {
    let job: TranscriptJob
    let rewrite: TranscriptRewrite
    @EnvironmentObject private var transcriber: FileTranscriber
    @EnvironmentObject private var styles: StyleStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                status
                if !rewrite.text.isEmpty {
                    Text(rewrite.text)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(Motion.soft, value: rewrite.status)
    }

    @ViewBuilder
    private var status: some View {
        switch rewrite.status {
        case .running:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(progress)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                Spacer(minLength: 12)
                Button("停止") {
                    transcriber.cancelRewrite(job.id)
                }
            }
            .transition(.blurReplace)
        case .failed:
            HStack(spacing: 10) {
                Label(rewrite.error ?? "改写失败", systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .lineLimit(2)
                Spacer(minLength: 12)
                retry
            }
            .transition(.blurReplace)
        case .cancelled:
            HStack(spacing: 10) {
                Text(rewrite.completed > 0 ? "已停止，改写了 \(rewrite.completed) / \(rewrite.total) 段" : "已停止")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                retry
            }
            .transition(.blurReplace)
        case .done:
            EmptyView()
        }
    }

    private var progress: String {
        guard rewrite.total > 1 else { return "正在按「\(rewrite.styleName)」改写" }
        return "正在按「\(rewrite.styleName)」改写 · 第 \(min(rewrite.completed + 1, rewrite.total)) / \(rewrite.total) 段"
    }

    private var retry: some View {
        Button("重新改写") {
            if let style = styles.style(rewrite.styleID) {
                transcriber.rewrite(job.id, with: style)
            }
        }
        .disabled(styles.style(rewrite.styleID) == nil)
    }
}

extension TranscriptFormat {
    var title: String {
        switch self {
        case .txt: "纯文本（.txt）"
        case .md: "Markdown（.md）"
        case .srt: "字幕（.srt）"
        }
    }
}
