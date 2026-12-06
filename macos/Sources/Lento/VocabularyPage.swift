import AppKit
import SwiftUI

struct VocabularyPage: View {
    @EnvironmentObject private var vocabulary: VocabularyStore
    @State private var draft = ""
    @State private var notice: String?
    @State private var importing = false
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("添加词条", text: $draft, prompt: Text("输入人名、产品名或行话，按回车添加"))
                    .labelsHidden()
                    .focused($focused)
                    .onSubmit(add)
            } footer: {
                ZStack(alignment: .topLeading) {
                    if let notice {
                        Text(notice)
                            .transition(.blurReplace)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("识别成「把会议纪要发给陈子萱，再同步到 github 上」")
                            Text("会写成「把会议纪要发给\(Text("陈梓萱").fontWeight(.semibold))，再同步到 \(Text("GitHub").fontWeight(.semibold)) 上」")
                        }
                        .transition(.blurReplace)
                    }
                }
                .font(.callout)
                .formFooter()
            }
            Section {
                if vocabulary.terms.isEmpty {
                    Text("还没有词条。先加几个你常说、但总被听错的词。")
                        .foregroundStyle(.secondary)
                }
                ForEach(vocabulary.terms, id: \.self) { term in
                    TermRow(term: term) {
                        withAnimation(Motion.soft) {
                            vocabulary.remove(term)
                        }
                    }
                }
            } header: {
                Text("\(vocabulary.terms.count) 个词条")
            } footer: {
                Text("读音相同的中文会改成词库里的写法，英文会统一成词库里的大小写。多个词可以用逗号隔开一次添加，最多 \(VocabularyStore.maxTerms) 个。词库只在这台 Mac 上使用。")
                    .formFooter()
            }
        }
        .formStyle(.grouped)
        .onChange(of: draft) {
            guard notice != nil else { return }
            withAnimation(Motion.soft) {
                notice = nil
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .commaSeparatedText]) { result in
            guard case let .success(url) = result else { return }
            let count = withAnimation(Motion.soft) {
                vocabulary.importTerms(from: url)
            }
            show(count > 0 ? "从文件导入了 \(count) 个词条" : "这个文件里没有新的词条")
        }
        .toolbar {
            ToolbarItemGroup {
                Button("从文件导入…", systemImage: "square.and.arrow.down") {
                    importing = true
                }
                .help("从文本文件导入词条")
                Button("添加词条", systemImage: "plus") {
                    focused = true
                }
                .help("添加词条")
            }
        }
        .navigationSubtitle("让人名和术语按你的写法出现")
    }

    private func add() {
        let separators = CharacterSet(charactersIn: ",，、;；\n")
        var added = 0
        var duplicates: [String] = []
        withAnimation(Motion.soft) {
            for piece in draft.components(separatedBy: separators).reversed() {
                let term = piece.trimmingCharacters(in: .whitespaces)
                guard !term.isEmpty else { continue }
                if vocabulary.add(term) {
                    added += 1
                } else {
                    duplicates.append(term)
                }
            }
        }
        if added > 0 {
            draft = ""
        }
        if let first = duplicates.first {
            show(duplicates.count == 1 ? "「\(first)」已经在词库里了" : "有 \(duplicates.count) 个词已经在词库里了")
        }
        focused = true
    }

    private func show(_ message: String) {
        withAnimation(Motion.soft) {
            notice = message
        }
    }
}

struct TermRow: View {
    let term: String
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack {
            Text(term)
            Spacer()
            Button("删除", systemImage: "minus.circle.fill", action: remove)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .opacity(hovering ? 1 : 0)
                .help("删除")
        }
        .contentShape(.rect)
        .onHover { value in
            withAnimation(.easeOut(duration: 0.15)) {
                hovering = value
            }
        }
        .contextMenu {
            Button("删除", role: .destructive, action: remove)
        }
    }
}
