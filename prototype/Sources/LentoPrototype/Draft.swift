import AppKit
import SwiftUI

@MainActor
final class TextTarget: InsertionTarget {
    weak var textView: NSTextView?

    var isFocused: Bool {
        guard let textView, let window = textView.window else { return false }
        return window.isKeyWindow && window.firstResponder === textView
    }

    var caretRect: NSRect? {
        guard let textView, textView.window != nil else { return nil }
        let rect = textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
        return rect.height > 0 ? rect : nil
    }

    var source: SourceApp {
        SourceApp(name: "试写", bundleID: Bundle.main.bundleIdentifier ?? "")
    }

    func insert(_ text: String) -> NSRange? {
        guard let textView else { return nil }
        let range = textView.selectedRange()
        textView.insertText(text, replacementRange: range)
        return NSRange(location: range.location, length: (text as NSString).length)
    }

    func remove(_ range: NSRange) {
        guard let textView, let storage = textView.textStorage, NSMaxRange(range) <= storage.length else { return }
        if textView.shouldChangeText(in: range, replacementString: "") {
            storage.replaceCharacters(in: range, with: "")
            textView.didChangeText()
        }
        textView.setSelectedRange(NSRange(location: range.location, length: 0))
    }
}

struct DraftView: View {
    @Environment(Dictation.self) private var dictation

    var body: some View {
        DraftTextView(dictation: dictation)
            .frame(minWidth: 420, minHeight: 300)
            .navigationTitle("试写")
            .navigationSubtitle("按住右侧 ⌥ 说话，松开后插入")
    }
}

struct DraftTextView: NSViewRepresentable {
    let dictation: Dictation

    func makeCoordinator() -> TextTarget {
        TextTarget()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        let body = NSFont.systemFont(ofSize: 15)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        let attributes: [NSAttributedString.Key: Any] = [
            .font: body,
            .paragraphStyle: paragraph,
            .foregroundColor: NSColor.textColor
        ]
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 30, height: 26)
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = attributes
        let text = "周会纪要\n\n结论：新版 onboarding 下周进入灰度。\n\n待办：\n"
        let content = NSMutableAttributedString(string: text, attributes: attributes)
        content.addAttribute(.font, value: NSFont.systemFont(ofSize: 20, weight: .semibold), range: NSRange(location: 0, length: 4))
        textView.textStorage?.setAttributedString(content)
        textView.setSelectedRange(NSRange(location: content.length, length: 0))
        context.coordinator.textView = textView
        dictation.target = context.coordinator
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            textView.window?.makeFirstResponder(textView)
        }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}
