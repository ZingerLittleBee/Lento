import AppKit
import SwiftUI

struct VocabularyPage: View {
    @EnvironmentObject private var vocabulary: VocabularyStore
    @State private var draft = ""
    @State private var notice: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ScrollingPage(title: "词库", subtitle: "人名、产品名、行话，加进来之后就按你的写法来写") {
            Button("从文件导入…") {
                importFile()
            }
            .buttonStyle(SecondaryButtonStyle())
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("输入一个词，按回车添加", text: $draft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .focused($fieldFocused)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(fieldFocused ? Theme.accent : Theme.border, lineWidth: 1)
                        )
                        .onSubmit(add)
                    Button("添加", action: add)
                        .buttonStyle(PrimaryButtonStyle(height: 32))
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text(notice ?? "多个词可以用逗号隔开，一次加完。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(notice == nil ? Theme.tertiary : Theme.accentText)
                    .padding(.leading, 2)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionLabel(text: "我的词")
                    Spacer()
                    Text("\(vocabulary.terms.count) / \(VocabularyStore.maxTerms)")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.tertiary)
                }
                if vocabulary.terms.isEmpty {
                    Text("还没有词。先加几个你常说、但总被听错的。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Theme.field.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    FlowLayout(spacing: 8) {
                        ForEach(vocabulary.terms, id: \.self) { term in
                            TermChip(term: term) {
                                vocabulary.remove(term)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "它是怎么起作用的")
                Card {
                    HStack(alignment: .top, spacing: 0) {
                        example(label: "没加词库", text: "把会议纪要发给陈子萱，再同步到 github 上", highlight: false)
                        Rectangle()
                            .fill(Theme.hairline)
                            .frame(width: 1)
                        example(label: "加了「陈梓萱」「GitHub」", text: "把会议纪要发给陈梓萱，再同步到 GitHub 上", highlight: true)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                Text("词库只在本机使用。读音相同的中文会改成词库里的写法，英文会统一成词库里的大小写。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.leading, 2)
            }
        }
    }

    private func example(label: String, text: String, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(highlight ? Theme.accentText : Theme.tertiary)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(highlight ? Theme.ink : Theme.secondary)
                .lineSpacing(3)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(highlight ? Theme.tint : Color.clear)
    }

    private func add() {
        let separators = CharacterSet(charactersIn: ",，、;；\n")
        let pieces = draft.components(separatedBy: separators)
        var added = 0
        var skipped = 0
        for piece in pieces where !piece.trimmingCharacters(in: .whitespaces).isEmpty {
            if vocabulary.add(piece) {
                added += 1
            } else {
                skipped += 1
            }
        }
        if added > 0 {
            draft = ""
        }
        notice = skipped > 0 ? "有 \(skipped) 个词已经在词库里了。" : nil
        fieldFocused = true
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText]
        panel.allowsMultipleSelection = false
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let count = vocabulary.importTerms(from: url)
        notice = count > 0 ? "导入了 \(count) 个词。" : "这个文件里没有新词。"
    }
}

private struct TermChip: View {
    let term: String
    let remove: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(term)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(hovering ? Theme.danger : Theme.tertiary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("删除")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 28)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .onHover { hovering = $0 }
    }
}
