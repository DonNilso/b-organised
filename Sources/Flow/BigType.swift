import SwiftUI

/// Design "D · Big type": tasks as big plain text with a dot in the area's
/// colour. Clicking one grows it and opens it in place while the others fade almost to the background.
/// No cards, dividers or boxes around rows: type does the work.

/// Left edge of the big-type pages: wider when the sidebar is hidden.
private struct BigLeadKey: EnvironmentKey { static let defaultValue: CGFloat = 150 }
extension EnvironmentValues {
    var bigLead: CGFloat { get { self[BigLeadKey.self] } set { self[BigLeadKey.self] = newValue } }
}

enum BigType {
    /// CSS letter-spacing in em, as points for SwiftUI.
    static func tracking(_ size: CGFloat, _ em: CGFloat = 0.03) -> CGFloat { -size * em }
    static let statusWidth: CGFloat = 200
    static let maxWidth: CGFloat = 900
    static let open = Animation.easeOut(duration: 0.25)
}

/// The marker before every task: a filled 10pt square with 3pt corners in the area's colour (
/// "the standard for every task").
struct TaskMark: View {
    let color: Color
    var size: CGFloat = 10
    var body: some View { RoundedRectangle(cornerRadius: 3).fill(color).frame(width: size, height: size) }
}

/// A task title in big type, with its area dot hanging in the margin to the left of the text.
struct BigTitle: View {
    @Environment(\.theme) var th
    let task: TaskItem
    var size: CGFloat = 48
    var color: Color? = nil
    var dotOpacity: Double = 1
    var weight: Font.Weight = .medium
    /// Project steps have no dot: the page is the project.
    var dot = true
    var showAI = true

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            if dot {
                TaskMark(color: th.tint(task.area)).opacity(dotOpacity)
                    // Centred on the capitals of the first line.
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + size * 0.35 - 5 }
            }
            Text(task.title)
                .font(.system(size: size, weight: weight)).tracking(BigType.tracking(size))
                .foregroundStyle(color ?? th.text)
                .fixedSize(horizontal: false, vertical: true)
            if task.followUpFor != nil { FollowUpBadge().fixedSize() }
            if showAI && task.ai != nil && !task.isDone {
                HStack(spacing: 6) {
                    RobotIcon(size: 18)
                    Text("AI").font(.system(size: 16))
                }
                .foregroundStyle(th.muted)
                .fixedSize()
            }
        }
        .padding(.leading, dot ? -28 : 0)
    }
}

/// One task in a big list. Closed: the title (and a status column if given). Open: the task in place.
/// `fade` is on while another row of the page is open.
struct BigRow: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    let task: TaskItem
    var size: CGFloat = 48
    var openSize: CGFloat = 76
    var status: String? = nil
    /// Muted instead of ink (blocked steps), or soft (the agent's).
    var tone: Tone = .ink
    @Binding var selected: String?
    var fade = false
    /// Instead of opening in place (a project in today's plan goes to its page).
    var action: (() -> Void)? = nil
    /// Small line under the title (a project's next step).
    var sub: String? = nil
    var dot = true
    var showAI = true
    /// Status in ink instead of muted (All tasks: the ones in today's plan).
    var statusInk = false
    var statusWidth: CGFloat = BigType.statusWidth

    enum Tone { case ink, soft, muted }
    @State private var over = false

    var body: some View {
        if selected == task.id && action == nil {
            TaskDetail(task: task, big: openSize, bigDot: dot) { withAnimation(BigType.open) { selected = nil } }
                .navItem(task.id)
                .transition(.opacity)
        } else {
            Button {
                if let action { action() } else { withAnimation(BigType.open) { selected = task.id } }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 24) {
                        BigTitle(task: task, size: size, color: color, dotOpacity: fade ? 0.18 : 1, dot: dot, showAI: showAI)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let status {
                            Text(status).font(.system(size: 17)).foregroundStyle(statusInk ? th.text : th.muted).lineLimit(1)
                                .frame(width: statusWidth, alignment: .leading)
                                .opacity(fade ? 0 : 1)
                        }
                    }
                    if let sub, !fade {
                        Text(sub).font(.system(size: 17)).foregroundStyle(th.muted).lineLimit(1)
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { over = $0 }
            .navItem(task.id)
            .animation(.easeOut(duration: 0.3), value: fade)
        }
    }

    private var color: Color {
        if fade { return over ? th.muted : th.faded }
        if task.isDone { return th.muted }
        switch tone {
        case .ink: return th.text
        case .soft: return th.soft
        case .muted: return th.muted
        }
    }
}

/// The small floating label over an icon: its name and its keys.
struct TipBubble: View {
    @Environment(\.theme) var th
    let label: String
    let keys: [String]
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 12)).foregroundStyle(th.text)
            if !keys.isEmpty { KeyCaps(keys: keys) }
        }
        .padding(.leading, 10).padding(.trailing, keys.isEmpty ? 10 : 6).padding(.vertical, 5)
        .background(th.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(th.line))
        .fixedSize()
    }
}

/// Shows a TipBubble above the view while the pointer is on it. `below` puts it underneath (top bar).
struct HoverTip: ViewModifier {
    let label: String
    let keys: [String]
    var below = false
    var trailing = false
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .onHover { over = $0 }
            .overlay(alignment: below ? (trailing ? .bottomTrailing : .bottomLeading) : .top) {
                if over {
                    TipBubble(label: label, keys: keys)
                        .alignmentGuide(below ? .bottom : .top) { d in below ? d[.top] - 8 : d[.bottom] + 8 }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: over)
            .zIndex(over ? 10 : 0)
    }
}

extension View {
    func tip(_ label: String, _ keys: [String] = [], below: Bool = false, trailing: Bool = false) -> some View {
        modifier(HoverTip(label: label, keys: keys, below: below, trailing: trailing))
    }
}

/// Icon-only button: borderless and muted, line background and ink on hover, name and keys above it.
struct IconTool<Icon: View>: View {
    @Environment(\.theme) var th
    let label: String
    var keys: [String] = []
    var size: CGFloat = 42
    /// Tooltip under the icon instead of above (the top bar), and right-aligned near the right edge.
    var tipBelow = false
    var tipTrailing = false
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon
    @State private var over = false

    var body: some View {
        Button(action: action) {
            icon()
                .foregroundStyle(over ? th.text : th.muted)
                .frame(width: size, height: size)
                .background(over ? th.line : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .tip(label, keys, below: tipBelow, trailing: tipTrailing)
        .accessibilityLabel(label)
    }
}

/// SF Symbol sized for the icon toolbars.
struct ToolSymbol: View {
    let name: String
    var size: CGFloat = 17
    var body: some View { Image(systemName: name).font(.system(size: size, weight: .regular)) }
}

/// A soft strip that holds icon tools.
struct ToolBar<Content: View>: View {
    @Environment(\.theme) var th
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing: 6) { content() }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(th.panel, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// The filled ink button: Start, Pause, Resume.
struct InkPill: View {
    @Environment(\.theme) var th
    let label: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                Text(label).font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(th.bg)
            .padding(.leading, 18).padding(.trailing, 24).frame(height: 50)
            .background(th.text, in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

/// The agent's note as a chat bubble in big type.
struct BigBubble: View {
    @Environment(\.theme) var th
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RobotIcon(size: 16).foregroundStyle(th.muted).padding(.top, 2)
            Text(text).font(.system(size: 16)).foregroundStyle(th.soft).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(th.panel, in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4,
                                                         bottomTrailingRadius: 14, topTrailingRadius: 14))
        .frame(maxWidth: 560, alignment: .leading)
    }
}

/// Small grey page label: "Today", "Needs you", "On it".
struct BigLabel: View {
    @Environment(\.theme) var th
    let text: String
    var ink = false
    var body: some View {
        Text(text).font(.system(size: 24, weight: .medium)).tracking(BigType.tracking(24, 0.01))
            .foregroundStyle(ink ? th.text : th.muted)
    }
}

/// Scrolling page with the big-type margins.
/// `d2`: All tasks, Review and area pages (spec D2): 96 left with the sidebar, 48 right.
struct BigPage<Content: View>: View {
    @Environment(\.bigLead) var lead
    var top: CGFloat = 76
    var d2 = false
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: BigType.maxWidth, alignment: .leading)
                .padding(.leading, d2 ? lead + 6 : lead).padding(.trailing, d2 ? 48 : 40)
                .padding(.top, top).padding(.bottom, 120)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
