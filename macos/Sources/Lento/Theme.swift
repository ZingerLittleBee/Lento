import AppKit
import SwiftUI

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(nsColor: NSColor(hex: hex))
    }

    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

enum Theme {
    static let accent = Color(hex: 0xF5871F)
    static let onAccent = Color(hex: 0x16181B)
    static let accentText = Color(light: 0xB4530A, dark: 0xFFB36B)
    static let tint = Color(light: 0xFFF7EE, dark: 0x33261A)
    static let tintBorder = Color(light: 0xF9D3A8, dark: 0x6B4A26)
    static let ink = Color(light: 0x16181B, dark: 0xF1F2F4)
    static let secondary = Color(light: 0x5B626B, dark: 0xA4ABB4)
    static let tertiary = Color(light: 0x8B929A, dark: 0x737A83)
    static let border = Color(light: 0xE3E6E9, dark: 0x30343A)
    static let hairline = Color(light: 0xECEEF0, dark: 0x282C31)
    static let sidebar = Color(light: 0xEEF1F3, dark: 0x1E2125)
    static let surface = Color(light: 0xFFFFFF, dark: 0x17191C)
    static let raised = Color(light: 0xFFFFFF, dark: 0x24272C)
    static let field = Color(light: 0xF5F6F7, dark: 0x202327)
    static let danger = Color(light: 0xB83A2B, dark: 0xFF8A78)
    static let success = Color(light: 0x2C7A4B, dark: 0x62CF8D)
    static let hudBackground = Color(nsColor: NSColor(hex: 0x17191C, alpha: 0.94))
}

private struct PressableLabel<Background: View>: View {
    let configuration: ButtonStyleConfiguration
    let horizontalPadding: CGFloat
    let height: CGFloat
    let background: (Bool, Bool) -> Background

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(background(hovering, configuration.isPressed))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View {
        PressableLabel(configuration: configuration, horizontalPadding: 14, height: height) { hovering, pressed in
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.accent)
                .brightness(pressed ? -0.08 : (hovering ? 0.04 : 0))
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Theme.onAccent)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View {
        PressableLabel(configuration: configuration, horizontalPadding: 12, height: height) { hovering, pressed in
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(pressed ? Theme.hairline : (hovering ? Theme.field : Theme.raised))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Theme.ink)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var color: Color = Theme.secondary

    func makeBody(configuration: Configuration) -> some View {
        PressableLabel(configuration: configuration, horizontalPadding: 8, height: 26) { hovering, pressed in
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(pressed ? Theme.border : (hovering ? Theme.hairline : Color.clear))
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(color)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: 1)
            .padding(.leading, 14)
    }
}

struct SettingRow<Trailing: View>: View {
    let title: String
    var caption: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                if let caption {
                    Text(caption)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
    }
}

struct ToggleRow: View {
    let title: String
    var caption: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, caption: caption) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Theme.accent)
        }
    }
}

struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.secondary)
            .padding(.leading, 2)
    }
}

struct Keycap: View {
    let text: String
    var dark = false

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(dark ? Color.white.opacity(0.85) : Theme.secondary)
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 20)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(dark ? Color.white.opacity(0.12) : Theme.field)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(dark ? Color.white.opacity(0.14) : Theme.border, lineWidth: 1)
            )
    }
}

struct Page<Accessory: View, Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                Spacer(minLength: 12)
                accessory()
            }
            .padding(.horizontal, 28)
            .padding(.top, 30)
            .padding(.bottom, 18)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ScrollingPage<Accessory: View, Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        Page(title: title, subtitle: subtitle, accessory: accessory) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    content()
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 28)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

extension Page where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

extension ScrollingPage where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

struct SettingsGroup<Content: View>: View {
    let label: String
    var footnote: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: label)
            Card(content: content)
            if let footnote {
                Text(footnote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.leading, 2)
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y),
                    proposal: ProposedViewSize(item.size)
                )
            }
        }
    }

    private struct Item {
        let index: Int
        let x: CGFloat
        let size: CGSize
    }

    private struct Row {
        var items: [Item] = []
        var y: CGFloat = 0
        var height: CGFloat = 0
        var width: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        var x: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                rows.append(current)
                current = Row(y: current.y + current.height + spacing)
                x = 0
            }
            current.items.append(Item(index: index, x: x, size: size))
            current.height = max(current.height, size.height)
            current.width = x + size.width
            x += size.width + spacing
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Theme.tertiary)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
