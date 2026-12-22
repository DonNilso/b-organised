import SwiftUI

/// Waiting too long and open too long.
/// - A wait counts from "Waiting since" (Flow sets it on Waiting, clears it on Ready again). Past the limit
///   (3 days) its clock chip fills, and the agent adds a follow-up task ("Follow-up for" points at the wait).
/// - A task of mine with no progress for 2 weeks (no focus time, note or status change) goes in the
///   "Open too long" box at the top of the check-in and All tasks. Snooze hides it for a week.
extension Config {
    /// Days of waiting before a wait counts as too long (the chip fills, the agent follows up).
    static var waitLimitDays: Int {
        get { (defaults.object(forKey: "waitLimitDays") as? Int) ?? 3 }
        set { defaults.set(max(1, newValue), forKey: "waitLimitDays") }
    }
    static let staleDays = 14
}

enum Aging {
    static func days(since d: Date, now: Date = Date(), cal: Calendar = .current) -> Int {
        max(0, cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0)
    }

    /// "1 day", "6 days", then whole weeks from 2 weeks: "3 weeks".
    static func label(_ days: Int) -> String {
        if days >= 14 { return "\(days / 7) weeks" }
        return days == 1 ? "1 day" : "\(days) days"
    }

    /// Last time I did something on a task in Flow (focus, a note, a status change), kept on this Mac.
    private static let progressKey = "taskProgress"
    static var progress: [String: Double] {
        get { defaults.dictionary(forKey: progressKey) as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: progressKey) }
    }
    static func touch(_ id: String) { progress[id] = Date().timeIntervalSince1970 }

    static let snoozeKey = "snoozedUntil"
    private static var defaults: UserDefaults { Config.defaults }
}

extension TaskStore {
    /// Days a waiting task has waited, or nil if it isn't waiting.
    func waitDays(_ t: TaskItem) -> Int? {
        guard t.status == .waiting, let since = t.waitingSince ?? t.edited else { return nil }
        return Aging.days(since: since)
    }

    func waitTooLong(_ t: TaskItem) -> Bool { (waitDays(t) ?? 0) >= Config.waitLimitDays }

    /// Newest of: created, last focus session, last note or status change made in Flow.
    func lastProgress(_ t: TaskItem) -> Date? {
        let focus = FocusLog.all.last { $0.taskID == t.id }?.end
        let touched = Aging.progress[t.id].map { Date(timeIntervalSince1970: $0) }
        return [t.created, focus, touched].compactMap { $0 }.max()
    }

    /// Days since the last progress, for my own open tasks (not waits, not the agent's, not projects).
    func openDays(_ t: TaskItem) -> Int? {
        guard !t.isDone, !t.external, t.ai == nil, t.status != .waiting, t.followUpFor == nil,
              !graph.isProject(t), let last = lastProgress(t) else { return nil }
        return Aging.days(since: last)
    }

    /// Open too long, oldest first. Snoozed ones stay out for a week unless `includeSnoozed`.
    func openTooLong(includeSnoozed: Bool = false) -> [(task: TaskItem, days: Int)] {
        let now = Date()
        return tasks.compactMap { t -> (task: TaskItem, days: Int)? in
            guard let d = openDays(t), d >= Config.staleDays else { return nil }
            if !includeSnoozed, let until = snoozed[t.id], until > now { return nil }
            return (t, d)
        }
        .sorted { $0.days > $1.days }
    }

    func snooze(_ t: TaskItem) {
        withAnimation(.easeOut(duration: 0.2)) {
            snoozed = snoozed.filter { $0.value > Date() }
            snoozed[t.id] = Date().addingTimeInterval(7 * 86_400)
        }
        say("Snoozed for a week", undo: false)
    }

    nonisolated static func loadSnoozed() -> [String: Date] {
        let raw = Config.defaults.dictionary(forKey: Aging.snoozeKey) as? [String: Double] ?? [:]
        return raw.mapValues { Date(timeIntervalSince1970: $0) }
    }

    nonisolated static func saveSnoozed(_ s: [String: Date]) {
        Config.defaults.set(s.mapValues { $0.timeIntervalSince1970 }, forKey: Aging.snoozeKey)
    }
}

extension NotionClient {
    func setWaitingSince(_ t: TaskItem, _ d: Date?, m: SourceMapping) async throws {
        let value: Any = d.map { ["start": DueParse.notionDay($0)] as [String: Any] } ?? NSNull()
        _ = try await raw("PATCH", "pages/\(t.id)", ["properties": [m.waitingSinceField: ["date": value]]])
    }
}

// MARK: Marks

/// Clock and days (or weeks). Filled off-white past the limit, a quiet grey outline under it. Never coral.
struct AgeChip: View {
    @Environment(\.theme) var th
    let text: String
    var filled = true

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "clock").font(.system(size: 11, weight: .semibold))
            Text(text).font(.system(size: 13, weight: filled ? .semibold : .medium))
        }
        .foregroundStyle(filled ? th.bg : th.muted)
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(filled ? th.text : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(filled ? th.text : th.line))
        .fixedSize()
    }
}

/// Deep red, text only: a follow-up task the agent made for a wait that went too long.
struct FollowUpBadge: View {
    var body: some View {
        Text("Follow-up").font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color(hex: 0xF3E3DF))
            .padding(.horizontal, 9).padding(.vertical, 2)
            .background(Color(hex: 0x5A2A26), in: RoundedRectangle(cornerRadius: 6))
            .fixedSize()
    }
}

struct SnoozeButton: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    let task: TaskItem
    @State private var over = false

    var body: some View {
        Button { store.snooze(task) } label: {
            Text("Snooze").font(.system(size: 12)).foregroundStyle(over ? th.text : th.soft)
                .padding(.horizontal, 10).frame(minHeight: 24)
                .background(th.panel, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(over ? th.muted : th.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help("Hide it for a week. It comes back if nothing changed.")
    }
}

/// The bordered box at the very top of the check-in and All tasks.
struct OpenTooLongBox<Row: View>: View {
    @Environment(\.theme) var th
    let items: [(task: TaskItem, days: Int)]
    @ViewBuilder let row: (TaskItem, Int) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Open too long").font(.system(size: 13, weight: .semibold)).foregroundStyle(th.text)
                .padding(.top, 12).padding(.bottom, 2)
            ForEach(items, id: \.task.id) { x in
                row(x.task, x.days)
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(th.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(th.line))
    }
}

/// Across the top of a waiting task's card: who, and for how long. Nothing else on the card says waiting.
struct WaitStrip: View {
    let who: String
    let days: Int

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock").font(.system(size: 12, weight: .semibold))
            Text(days == 0 ? "Waiting for \(who) since today" : "Waiting for \(who) for \(Aging.label(days))")
                .font(.system(size: 14, weight: .semibold))
        }
        .foregroundStyle(Color(hex: 0xF3E3DF))
        .padding(.horizontal, 24).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: 0x5A2A26))
    }
}
