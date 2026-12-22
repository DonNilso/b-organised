import SwiftUI

/// Today: the plan from the morning check-in, nothing else. Before the check-in it is the check-in.
struct TodayPage: View {
    @Environment(\.theme) var th
    @Environment(\.bigLead) var lead
    @EnvironmentObject var store: TaskStore
    @Binding var selected: String?
    @Binding var page: Page
    @State private var editing = false

    var body: some View {
        if let ids = store.todayPlan, !editing {
            plan(ids.compactMap { store.task($0) })
        } else {
            CheckInView(editing: editing) { editing = false }
        }
    }

    /// The plan in big type, with projects shown as on All tasks: the project row (opens its page) and
    /// today's tasks from it under ↳. A task opens in place. Plan order is kept: a group sits where its
    /// first item was.
    private func plan(_ items: [TaskItem]) -> some View {
        let groups = PlanGroups.make(items, store.graph)
        let shown = groups.flatMap { g -> [TaskItem] in
            switch g {
            case .task(let t): return [t]
            case .project(_, let steps): return steps
            }
        }
        let openHere = shown.contains { $0.id == selected }
        return BigPage {
            HStack(alignment: .firstTextBaseline) {
                BigLabel(text: "Today")
                Spacer()
                ChangePlanButton { editing = true }
            }
            .padding(.bottom, 24)
            if items.isEmpty {
                Text("Nothing planned. Change plan to pick something, or see All tasks.")
                    .font(.system(size: 17)).foregroundStyle(th.muted)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(groups) { g in
                    switch g {
                    case .task(let t):
                        BigRow(task: t, selected: $selected, fade: openHere && selected != t.id)
                    case .project(let p, let steps):
                        projectGroup(p, steps, openHere: openHere)
                    }
                }
            }
            if !openHere, let line = elsewhere {
                Text(line).font(.system(size: 13)).foregroundStyle(th.muted).padding(.top, 34)
            }
        }
        .overlay(alignment: .bottomLeading) {
            // Filed in Notion and put straight into today's plan.
            AddDock(placeholder: "Add a task for today", done: "Added to today") { text in
                Task { _ = await store.addForToday(text) }
            }
            .padding(.leading, lead).padding(.bottom, 28)
            .opacity(openHere ? 0.25 : 1)
        }
        .overlay(alignment: .bottomTrailing) {
            // On the same line as the add box, opposite it (option 1a).
            CheckOutPill { page = .checkout; selected = nil }
                .padding(.trailing, 40).padding(.bottom, 20)
                .opacity(openHere ? 0.25 : 1)
        }
        .onReceive(NotificationCenter.default.publisher(for: .changePlan)) { _ in editing = true }
        .animation(.easeOut(duration: 0.3), value: openHere)
        .preference(key: NavIDsKey.self, value: shown.map(\.id))
    }

    /// The project row at the plan's size, today's tasks from it under ↳ at two thirds of that.
    @ViewBuilder private func projectGroup(_ p: TaskItem, _ steps: [TaskItem], openHere: Bool) -> some View {
        let mine = steps.contains { $0.id == selected }
        VStack(alignment: .leading, spacing: 12) {
            ProjectHead(project: p, size: 48, statusWidth: BigType.statusWidth) { page = .project(p.id); selected = nil }
                .opacity(openHere && !mine ? 0.25 : 1)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(steps) { t in
                    HStack(alignment: .top, spacing: 12) {
                        SubtaskConnector().stroke(th.hint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .frame(width: 20, height: 20).padding(.top, 8)
                        BigRow(task: t, size: 32, openSize: 64, selected: $selected,
                               fade: openHere && selected != t.id, dot: false)
                    }
                    .padding(.leading, 2)
                }
            }
        }
        .padding(.vertical, 10)
    }

    /// "Waiting on 2 · the agent on 3": what's out of my hands, only when nothing is open.
    private var elsewhere: String? {
        let w = store.lane(.waiting).count, g = store.aiOnIt.count
        let parts = [w > 0 ? "Waiting on \(w)" : nil, g > 0 ? "AI agent on \(g)" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Morning check-in: the agent's first plan comes ticked and numbered; untick, or tick anything else.
/// Projects first, then single tasks. The number is the order, and the order is today's priority.
struct CheckInView: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    var editing = false
    let started: () -> Void
    @State private var picks: [String] = []
    @State private var loaded = false
    @State private var showAll = false

    var body: some View {
        let projects = ordered(store.graph.projects)
        let pickedTasks = picks.compactMap { store.task($0) }.filter { !store.graph.isProject($0) && !$0.isDone }
        let old = Array(store.openTooLong().prefix(5))
        let oldIDs = Set(old.map(\.task.id))
        let ready = store.graph.items(in: .now).filter { store.graph.parent($0) == nil }
        let tasks = unique(pickedTasks + ordered(ready)).filter { !oldIDs.contains($0.id) }
        let shown = showAll ? tasks : Array(tasks.prefix(max(10, pickedTasks.count)))
        ZStack(alignment: .bottom) {
            BigPage {
                BigLabel(text: Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
                Text(editing ? "Change the plan" : "Plan your day")
                    .font(.system(size: 52, weight: .semibold)).tracking(BigType.tracking(52, 0.035))
                    .foregroundStyle(th.text).padding(.top, 6)
                VStack(alignment: .leading, spacing: 14) {
                    if !old.isEmpty {
                        Text("Open too long").font(.system(size: 17)).foregroundStyle(th.muted)
                        ForEach(old, id: \.task.id) { o in row(o.task, age: o.days) }
                        Color.clear.frame(height: 18)
                    }
                    ForEach(projects) { p in row(p) }
                    if !projects.isEmpty { Color.clear.frame(height: 14) }
                    if tasks.isEmpty {
                        Text("Nothing ready right now.").font(.system(size: 17)).foregroundStyle(th.muted)
                    }
                    ForEach(shown) { t in row(t) }
                    if tasks.count > shown.count || showAll {
                        Button { withAnimation { showAll.toggle() } } label: {
                            Text(showAll ? "Show less" : "Show \(tasks.count - shown.count) more")
                                .font(.system(size: 17)).foregroundStyle(th.muted).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).padding(.top, 6)
                    }
                }
                .padding(.top, 40)
                Color.clear.frame(height: 150)
            }
            VStack(spacing: 12) {
                Button {
                    store.startDay(picks)
                    started()
                } label: {
                    Text(editing ? "Save the plan" : "Start the day").font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(th.bg)
                        .padding(.horizontal, 26).padding(.vertical, 12)
                        .background(th.text, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                Text(picks.isEmpty ? "Nothing picked yet" : "\(picks.count) for today")
                    .font(.system(size: 17)).foregroundStyle(th.muted)
            }
            .padding(.top, 40).padding(.bottom, 56)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(stops: [.init(color: th.bg.opacity(0), location: 0),
                                               .init(color: th.bg, location: 0.35)],
                                       startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
        }
        .onAppear {
            guard !loaded else { return }
            picks = editing ? (store.todayPlan ?? []) : store.firstPicks()
            loaded = true
        }
    }

    /// The agent's suggestions first, in its order, then the usual order.
    private func ordered(_ items: [TaskItem]) -> [TaskItem] {
        let sug = items.filter(store.freshPick).sorted { ($0.aiPick ?? 0) < ($1.aiPick ?? 0) }
        return sug + items.filter { !store.freshPick($0) }
    }

    private func unique(_ items: [TaskItem]) -> [TaskItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    private func toggle(_ id: String) {
        if let i = picks.firstIndex(of: id) { picks.remove(at: i) } else { picks.append(id) }
    }

    /// Square box hanging left (filled and numbered when picked), the title at 36pt with its area dot,
    /// the status column on the right; the agent's why under the title.
    private func row(_ t: TaskItem, age: Int? = nil) -> some View {
        let n = picks.firstIndex(of: t.id).map { $0 + 1 }
        return Button { toggle(t.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 20) {
                    ZStack {
                        if let n {
                            RoundedRectangle(cornerRadius: 7).fill(th.text)
                            Text("\(n)").font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(th.bg)
                        } else {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(th.muted, lineWidth: 1.5)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .frame(width: 30)
                    HStack(alignment: .center, spacing: 16) {
                        TaskMark(color: th.tint(t.area))
                        Text(t.title).font(.system(size: 36, weight: .medium)).tracking(BigType.tracking(36, 0.025))
                            .foregroundStyle(n == nil ? th.muted : th.text).lineLimit(2)
                        if t.followUpFor != nil { FollowUpBadge() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Group {
                        if let age {
                            HStack(spacing: 10) {
                                Text("Open " + Aging.label(age))
                                SnoozeButton(task: t)
                            }
                        } else {
                            Text(status(t))
                        }
                    }
                    .font(.system(size: 17)).foregroundStyle(th.muted).lineLimit(1)
                    .frame(width: BigType.statusWidth, alignment: .leading)
                }
                .padding(.leading, -50)
                if store.freshPick(t), let why = t.aiWhy {
                    HStack(spacing: 8) {
                        RobotIcon(size: 16)
                        Text(why).lineLimit(2)
                    }
                    .font(.system(size: 16)).foregroundStyle(th.muted)
                    .padding(.leading, 26)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func status(_ t: TaskItem) -> String {
        if store.graph.isProject(t) {
            let pr = store.graph.progress(t)
            return "Project · \(pr.done) of \(pr.total)"
        }
        if t.status == .waiting { return "Waiting on \(t.waitingOn ?? "someone")" }
        return t.due.map { DueParse.word($0) } ?? ""
    }
}

/// One entry of today's plan: a task on its own, or a project with today's tasks from it.
enum PlanGroup: Identifiable {
    case project(TaskItem, [TaskItem])
    case task(TaskItem)
    var id: String { switch self { case .project(let p, _): "p." + p.id; case .task(let t): t.id } }
}

enum PlanGroups {
    /// Tasks from the same project go under it, where the first of them (or the project) was in the plan.
    /// A project planned as a whole, with none of its tasks picked, shows its next ready one.
    static func make(_ items: [TaskItem], _ g: TaskGraph) -> [PlanGroup] {
        var out: [PlanGroup] = []
        var at: [String: Int] = [:]
        func add(_ p: TaskItem, _ step: TaskItem?) {
            if let i = at[p.id], case .project(let pp, let steps) = out[i] {
                if let step, !steps.contains(where: { $0.id == step.id }) { out[i] = .project(pp, steps + [step]) }
            } else {
                at[p.id] = out.count
                out.append(.project(p, step.map { [$0] } ?? []))
            }
        }
        for t in items {
            if g.isProject(t) { add(t, nil) }
            else if let p = g.parent(t), g.isProject(p) { add(p, t) }
            else { out.append(.task(t)) }
        }
        return out.map { grp in
            guard case .project(let p, let steps) = grp, steps.isEmpty else { return grp }
            return .project(p, g.steps(of: p).first { g.lane($0) == .now }.map { [$0] } ?? [])
        }
    }
}

extension Notification.Name {
    /// P on Today: open the plan for changes.
    static let changePlan = Notification.Name("FlowChangePlan")
}

/// Top right of Today: quiet grey text with a small list icon; name and key on hover.
struct ChangePlanButton: View {
    @Environment(\.theme) var th
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet").font(.system(size: 12))
                Text("Change plan").font(.system(size: 12))
            }
            .foregroundStyle(over ? th.soft : th.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .tip("Change plan", ["P"], below: true, trailing: true)
    }
}

/// Bottom right of Today: a bordered pill with the sunset icon, "Check out" and its key.
struct CheckOutPill: View {
    @Environment(\.theme) var th
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "sunset").font(.system(size: 14)).foregroundStyle(th.text)
                Text("Check out").font(.system(size: 14, weight: .medium)).foregroundStyle(th.soft)
                KeyCap("O")
            }
            .padding(.vertical, 8).padding(.leading, 14).padding(.trailing, 12)
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(over ? th.text : (th.dark ? th.faint : th.line), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .animation(.easeOut(duration: 0.12), value: over)
        .accessibilityLabel("Check out")
    }
}
