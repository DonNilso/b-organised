import SwiftUI

/// Little robot: antenna, rounded head, two eyes, ears. Marks everything the agent (AI) has.
struct RobotIcon: View {
    var size: CGFloat = 14
    var body: some View {
        Canvas { ctx, s in
            let u = s.width / 16
            let line = StrokeStyle(lineWidth: 1.4 * u, lineCap: .round)
            var antenna = Path(); antenna.move(to: CGPoint(x: 8 * u, y: 4.2 * u)); antenna.addLine(to: CGPoint(x: 8 * u, y: 2.4 * u))
            ctx.stroke(antenna, with: .foreground, style: line)
            ctx.fill(Path(ellipseIn: CGRect(x: 6.9 * u, y: 0.8 * u, width: 2.2 * u, height: 2.2 * u)), with: .foreground)
            ctx.stroke(Path(roundedRect: CGRect(x: 2.2 * u, y: 4.6 * u, width: 11.6 * u, height: 8.6 * u), cornerRadius: 2.6 * u),
                       with: .foreground, style: line)
            for x in [5.8, 10.2] {
                ctx.fill(Path(ellipseIn: CGRect(x: (x - 1.15) * u, y: 7.75 * u, width: 2.3 * u, height: 2.3 * u)), with: .foreground)
            }
            var ears = Path()
            ears.move(to: CGPoint(x: 1 * u, y: 8 * u)); ears.addLine(to: CGPoint(x: 1 * u, y: 10.4 * u))
            ears.move(to: CGPoint(x: 15 * u, y: 8 * u)); ears.addLine(to: CGPoint(x: 15 * u, y: 10.4 * u))
            ctx.stroke(ears, with: .foreground, style: line)
        }
        .frame(width: size, height: size)
    }
}

/// Robot plus "AI": the one label for anything the agent has.
struct AILabel: View {
    @Environment(\.theme) var th
    var size: CGFloat = 13
    var body: some View {
        HStack(spacing: 6) {
            RobotIcon(size: size + 1)
            Text("AI").font(.system(size: size, weight: .semibold))
        }
        .foregroundStyle(th.text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("AI agent")
    }
}

/// The agent's note as a chat bubble: what it needs from me, or what it prepped.
struct AIBubble: View {
    @Environment(\.theme) var th
    let text: String
    var needsYou = false
    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(needsYou ? th.text : th.soft)
            .lineLimit(3)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(th.panel, in: UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 12,
                                                              bottomTrailingRadius: 12, topTrailingRadius: 12))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 12,
                                            bottomTrailingRadius: 12, topTrailingRadius: 12)
                .stroke(needsYou ? th.muted.opacity(0.7) : th.line))
            .frame(maxWidth: 560, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Label plus bubble, for under a task title. Shows only when the agent needs me or prepped the task.
struct AINoteLine: View {
    let task: TaskItem
    static func shows(_ t: TaskItem) -> Bool { t.ai == .needsYou || (t.ai == nil && t.aiNote != nil) }
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            AILabel()
            AIBubble(text: task.aiNote ?? "Needs you", needsYou: task.ai == .needsYou)
        }
    }
}

/// What the agent has, in big type: what needs me (with its bubble), what it's on, how much it finished
/// today. Its work comes back through the agent itself; this only shows how much it's doing.
struct AgentPage: View {
    @Environment(\.theme) var th
    @Environment(\.bigLead) var lead
    @EnvironmentObject var store: TaskStore
    @Binding var selected: String?

    var body: some View {
        let today = ReviewNumbers.cal.startOfDay(for: Date())
        let need = store.aiNeedsYou
        let onIt = store.aiOnIt
        let done = store.aiDone(in: today..<today.addingTimeInterval(86_400))
        let openHere = (need + onIt).contains { $0.id == selected }
        BigPage(top: 68) {
            HStack(spacing: 10) {
                RobotIcon(size: 24)
                Text("AI agent").font(.system(size: 24, weight: .medium)).tracking(BigType.tracking(24, 0.01))
            }
            .foregroundStyle(th.muted)
            if need.isEmpty && onIt.isEmpty && done.isEmpty {
                HStack(spacing: 6) {
                    Text("Nothing handed over. Turn on AI in quick capture, or press")
                    KeyCaps("A")
                    Text("on a task.")
                }
                .font(.system(size: 17)).foregroundStyle(th.muted).padding(.top, 40)
            }
            if !need.isEmpty {
                BigLabel(text: "Needs you", ink: true).padding(.top, 40).padding(.bottom, 14)
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(need) { t in
                        VStack(alignment: .leading, spacing: 14) {
                            BigRow(task: t, status: since(t.edited), selected: $selected,
                                   fade: openHere && selected != t.id, showAI: false)
                            if selected != t.id, !openHere, let note = t.aiNote { BigBubble(text: note) }
                        }
                    }
                }
            }
            if !onIt.isEmpty {
                BigLabel(text: "On it").padding(.top, 56).padding(.bottom, 14)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(onIt) { t in
                        BigRow(task: t, size: 36, openSize: 60, status: t.ai == .queued ? "Queued" : "On it",
                               tone: .soft, selected: $selected, fade: openHere && selected != t.id, showAI: false)
                    }
                }
            }
            if !done.isEmpty {
                BigLabel(text: "\(done.count) done today").padding(.top, 52)
            }
        }
        .overlay(alignment: .bottomLeading) {
            // Something for the agent to do: filed in Notion as its own (Queued) and handed over.
            AddDock(placeholder: "Ask the AI agent to…", done: "Handed to the AI agent") { text in
                Task { _ = await store.capture(text, area: nil, partOf: nil, ai: true) }
            }
            .padding(.leading, lead).padding(.bottom, 28)
            .opacity(openHere ? 0.25 : 1)
        }
        .preference(key: NavIDsKey.self, value: (need + onIt).map(\.id))
    }

    /// "since 14:20" today, "for 3 days" before that.
    private func since(_ d: Date?) -> String? {
        guard let d else { return nil }
        if Calendar.current.isDateInToday(d) { return "since " + d.formatted(date: .omitted, time: .shortened) }
        let days = max(1, Calendar.current.dateComponents([.day], from: d, to: Date()).day ?? 1)
        return days == 1 ? "since yesterday" : "for \(days) days"
    }
}
