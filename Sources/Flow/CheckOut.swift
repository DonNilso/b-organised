import SwiftUI
import AppKit

/// Evening check-out: the day as
/// one timeline from the private Focus sessions database. Timer sessions are fact. The agent fills gaps from
/// calendar and mail as guesses (Source = Check-out, Check-out = Guess) that I keep or drop. I can add what
/// I did (the soft add panel), comment on a row for the agent, send unfinished plan tasks to tomorrow, and confirm the day.
/// The agent's "How it went" comes from today's Day plans row; Confirm ticks Confirmed there and tells the agent.

/// One line of the day.
struct DayEntry: Identifiable, Equatable {
    enum Kind: String { case timer, guess, kept, dropped }
    var id: String              // the Focus sessions page ("local-…" when read from this Mac only)
    var title: String
    var taskID: String?
    var area: String
    var start: Date?            // nil: added by hand, no time yet
    var end: Date?
    var minutes: Double?
    var kind: Kind
    var from: String?           // Calendar, Mail, Call, Me
    var comment: String?

    var isLocal: Bool { id.hasPrefix("local-") }
    /// Minutes to show: what was booked, or the time between start and end (or now, while running).
    var shownMinutes: Double? {
        if let minutes { return minutes }
        guard let start else { return nil }
        return (end ?? Date()).timeIntervalSince(start) / 60
    }
}

extension DayEntry {
    /// A Focus sessions page from the Notion API.
    static func parse(_ page: [String: Any]) -> DayEntry? {
        guard let id = (page["id"] as? String)?.notionID,
              let props = page["properties"] as? [String: Any] else { return nil }
        func p(_ k: String) -> [String: Any]? { props[k] as? [String: Any] }
        func text(_ k: String, _ type: String) -> String? {
            let s = (p(k)?[type] as? [[String: Any]] ?? []).compactMap { $0["plain_text"] as? String }.joined()
            return s.isEmpty ? nil : s
        }
        func select(_ k: String) -> String? { (p(k)?["select"] as? [String: Any])?["name"] as? String }
        func date(_ k: String) -> (Date?, Bool) {
            guard let s = (p(k)?["date"] as? [String: Any])?["start"] as? String else { return (nil, false) }
            return (DateParse.notion(s), s.count <= 10)
        }
        let (start, dayOnly) = date("Start")
        let kind: Kind
        switch (select("Source"), select("Check-out")) {
        case ("Check-out", "Kept"): kind = .kept
        case ("Check-out", "Dropped"): kind = .dropped
        case ("Check-out", _): kind = .guess
        default: kind = .timer
        }
        return DayEntry(id: id, title: text("Session", "title") ?? "Untitled", taskID: text("Task ID", "rich_text"),
                        area: select("Area") ?? "Other", start: dayOnly ? nil : start, end: date("End").0,
                        minutes: p("Minutes")?["number"] as? Double, kind: kind, from: select("From"),
                        comment: text("Comment", "rich_text"))
    }

    /// "09:10–10:25", "14:05–now" or nothing.
    var timeRange: String {
        guard let start else { return "" }
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return f.string(from: start) + "–" + (end.map { f.string(from: $0) } ?? "now")
    }

    /// "1h 15m", "55m".
    static func duration(_ m: Double) -> String {
        let total = Int(m.rounded())
        let h = total / 60, mm = total % 60
        return h == 0 ? "\(mm)m" : (mm == 0 ? "\(h)h" : "\(h)h \(mm)m")
    }
}

extension NotionClient {
    /// The day's rows in Focus sessions: started since the day began (5:00), or dated that day with no time.
    func dayEntries(_ ds: String, day: String, from: Date) async throws -> [DayEntry] {
        var out: [DayEntry] = []
        var cursor: String?
        repeat {
            var body: [String: Any] = [
                "page_size": 100,
                "filter": ["property": "Start", "date": ["on_or_after": day]],
                "sorts": [["property": "Start", "direction": "ascending"]],
            ]
            if let cursor { body["start_cursor"] = cursor }
            let json = try await raw("POST", "data_sources/\(ds.trimmingCharacters(in: .whitespaces))/query", body)
            out += (json["results"] as? [[String: Any]] ?? []).compactMap(DayEntry.parse)
            cursor = json["has_more"] as? Bool == true ? json["next_cursor"] as? String : nil
        } while cursor != nil
        let until = from.addingTimeInterval(86_400)
        return out.filter { e in e.start.map { $0 >= from && $0 < until } ?? true }
    }

    func setCheckout(_ id: String, _ value: String) async throws {
        _ = try await raw("PATCH", "pages/\(id)", ["properties": ["Check-out": ["select": ["name": value]]]])
    }

    func setSessionComment(_ id: String, _ text: String) async throws {
        _ = try await raw("PATCH", "pages/\(id)", ["properties": ["Comment": ["rich_text": Self.chunks(text)]]])
    }

    /// Something I did that the timer didn't see: dated today without a time, for the agent to place.
    func addDone(_ ds: String, title: String, day: String) async throws -> String? {
        let page = try await raw("POST", "pages", [
            "parent": ["type": "data_source_id", "data_source_id": ds.trimmingCharacters(in: .whitespaces)],
            "properties": [
                "Session": ["title": [["text": ["content": String(title.prefix(200))]]]],
                "Start": ["date": ["start": day]],
                "Source": ["select": ["name": "Check-out"]],
                "Check-out": ["select": ["name": "Kept"]],
                "From": ["select": ["name": "Me"]],
            ] as [String: Any],
        ])
        return (page["id"] as? String)?.notionID
    }
}

/// Plan tasks I sent on to tomorrow at check-out; the morning check-in ticks them first.
enum CarryOver {
    private static let key = "carryTomorrow"
    /// The plan day after the current one.
    static var nextDay: String { DayPlan.key(DayPlan.dayStart().addingTimeInterval(25 * 3600)) }

    static var saved: (day: String, ids: [String])? {
        get {
            guard let d = UserDefaults.standard.dictionary(forKey: key), let day = d["day"] as? String,
                  let ids = d["ids"] as? [String] else { return nil }
            return (day, ids)
        }
        set {
            if let newValue { UserDefaults.standard.set(["day": newValue.day, "ids": newValue.ids], forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    /// What's carried into today's plan (empty once that day has passed).
    static var forToday: [String] { saved.flatMap { $0.day == DayPlan.key() ? $0.ids : nil } ?? [] }
}

@MainActor
final class CheckOutModel: ObservableObject {
    static let shared = CheckOutModel()

    @Published var entries: [DayEntry] = []
    @Published var howItWent: String?
    @Published var confirmed = false
    @Published var loaded = false
    @Published var hovered: String?
    @Published var commenting: String?
    @Published var tomorrow: Set<String> = []
    private var planPage: String?
    private var day = ""

    private var store: TaskStore { TaskStore.shared }
    private var client: NotionClient { store.client }
    private var ds: String { Config.focusSessionsDataSourceID }

    /// Rows shown in THE DAY: everything but what I dropped.
    var shown: [DayEntry] { entries.filter { $0.kind != .dropped } }

    func load() async {
        let today = DayPlan.key()
        if today != day {                       // a new day: start fresh
            day = today; entries = []; howItWent = nil; planPage = nil
            confirmed = UserDefaults.standard.string(forKey: "checkoutConfirmed") == today
            tomorrow = Set(CarryOver.saved.flatMap { $0.day == CarryOver.nextDay ? $0.ids : nil } ?? [])
        }
        let from = DayPlan.dayStart()
        if !ds.isEmpty, let rows = try? await client.dayEntries(ds, day: today, from: from) {
            // Keep a local "added" row until Notion has it.
            let pending = entries.filter { $0.isLocal && $0.kind == .kept && $0.from == "Me" }
            entries = rows + pending
        } else if entries.isEmpty || entries.allSatisfy(\.isLocal) {
            // No Notion: the timer sessions this Mac logged.
            entries = FocusLog.all.filter { $0.end >= from }.enumerated().map { i, e in
                DayEntry(id: "local-\(i)", title: e.title, taskID: e.taskID, area: e.area,
                         start: e.end.addingTimeInterval(-e.minutes * 60), end: e.end, minutes: e.minutes, kind: .timer)
            }
        }
        if !Config.plansDataSourceID.isEmpty, let row = try? await client.dayPlan(Config.plansDataSourceID, day: today) {
            planPage = row.page
            howItWent = row.howItWent
            if row.confirmed { confirmed = true }
        }
        loaded = true
    }

    // MARK: Actions

    func keep(_ e: DayEntry) { set(e, .kept, "Kept") }
    func drop(_ e: DayEntry) { set(e, .dropped, "Dropped") }

    private func set(_ e: DayEntry, _ kind: DayEntry.Kind, _ value: String) {
        guard let i = entries.firstIndex(where: { $0.id == e.id }) else { return }
        entries[i].kind = kind
        if hovered == e.id, kind == .dropped { hovered = nil }
        guard !e.isLocal else { return }
        Task { do { try await client.setCheckout(e.id, value) } catch { store.error = error.localizedDescription } }
    }

    func comment(_ e: DayEntry, _ text: String) {
        commenting = nil
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = entries.firstIndex(where: { $0.id == e.id }), t != (e.comment ?? "") else { return }
        entries[i].comment = t.isEmpty ? nil : t
        guard !e.isLocal else { return }
        Task { do { try await client.setSessionComment(e.id, t) } catch { store.error = error.localizedDescription } }
    }

    /// "Add something you did": a Kept row with no time, and the agent is told so it can place it in the day.
    func add(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let local = DayEntry(id: "local-add-\(UUID().uuidString)", title: t, area: "Other", kind: .kept, from: "Me")
        entries.append(local)
        let today = day
        Task {
            var rowID: String?
            if !ds.isEmpty { rowID = try? await client.addDone(ds, title: t, day: today) }
            if let rowID, let i = entries.firstIndex(where: { $0.id == local.id }) { entries[i].id = rowID }
            var m = AgentClient.Message(kind: .checkout, text: "Also did today: \(t)")
            m.action = "added"; m.sessionID = rowID; m.day = today
            try? await AgentClient.send(m)
        }
    }

    func toggleTomorrow(_ id: String) {
        if tomorrow.contains(id) { tomorrow.remove(id) } else { tomorrow.insert(id) }
        CarryOver.saved = (CarryOver.nextDay, Array(tomorrow))
    }

    /// Confirm the day: Confirmed in Day plans, the carry-over saved, and the agent gets the whole day.
    func confirm() {
        guard !confirmed else { return }
        confirmed = true
        UserDefaults.standard.set(day, forKey: "checkoutConfirmed")
        let carried = plannedLeft.map(\.id).filter(tomorrow.contains)
        CarryOver.saved = (CarryOver.nextDay, carried)
        let today = day, page = planPage
        let ds = Config.plansDataSourceID
        if !ds.isEmpty {
            Task { do { try await client.confirmDay(ds, day: today, page: page) } catch { store.error = error.localizedDescription } }
        }
        var m = AgentClient.Message(kind: .checkout, text: summaryForAgent(carried), items: carried)
        m.action = "confirmed"; m.day = today
        Task { try? await AgentClient.send(m) }
    }

    /// The confirmed day in plain lines: what happened (with comments), then what moves to tomorrow.
    func summaryForAgent(_ carried: [String]) -> String {
        var lines = ["Day confirmed: \(day)"]
        for e in shown where e.kind != .guess {
            var l = "- " + (e.timeRange.isEmpty ? "" : e.timeRange + " ") + e.title
            if let m = e.shownMinutes, e.start != nil { l += " (\(DayEntry.duration(m)))" }
            if e.kind == .kept { l += e.from == "Me" ? " [added by me]" : " [kept guess]" }
            if let c = e.comment { l += "\n  Comment: \(c)" }
            lines.append(l)
        }
        let unconfirmed = shown.filter { $0.kind == .guess }
        if !unconfirmed.isEmpty { lines.append("Guesses left open (not confirmed): " + unconfirmed.map(\.title).joined(separator: "; ")) }
        let titles = carried.compactMap { store.task($0)?.title }
        if !titles.isEmpty { lines.append("To tomorrow: " + titles.joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }

    // MARK: Plan and figures

    /// Today's plan tasks that aren't done.
    var plannedLeft: [TaskItem] { (store.todayPlan ?? []).compactMap { store.task($0) }.filter { !$0.isDone } }

    /// Without the agent's words: "3 of 4 planned tasks done, 3h 20m focused."
    var figures: String {
        let plan = (store.todayPlan ?? []).compactMap { store.task($0) }
        let mins = shown.filter { $0.kind != .guess }.compactMap(\.shownMinutes).reduce(0, +)
        var parts: [String] = []
        if !plan.isEmpty { parts.append("\(plan.filter(\.isDone).count) of \(plan.count) planned tasks done") }
        parts.append(mins >= 1 ? "\(DayEntry.duration(mins)) focused" : "no focus time logged")
        let s = parts.joined(separator: ", ")
        return s.prefix(1).uppercased() + s.dropFirst() + "."
    }

    // MARK: Keys (from the main window's key handler, never while typing)

    func key(_ e: NSEvent) -> Bool {
        let row = hovered.flatMap { id in entries.first { $0.id == id } }
        switch e.keyCode {
        case 36, 76:                                        // ↩ keeps the guess under the pointer, else confirms
            if let row, row.kind == .guess { keep(row); return true }
            if !confirmed { confirm(); return true }
            return false
        case 51, 117:                                       // ⌫ drops it
            if let row, row.kind == .guess { drop(row); return true }
            return false
        default:
            if e.charactersIgnoringModifiers?.lowercased() == "c", let row { commenting = row.id; return true }
            return false
        }
    }
}

extension NotionClient {
    /// Ticks Confirmed on the day's Day plans row (adds the row if the day had no plan).
    func confirmDay(_ ds: String, day: String, page: String?) async throws {
        if let page {
            _ = try await raw("PATCH", "pages/\(page)", ["properties": ["Confirmed": ["checkbox": true]]])
            return
        }
        let existing = try await dayPlan(ds, day: day)
        if let existing {
            _ = try await raw("PATCH", "pages/\(existing.page)", ["properties": ["Confirmed": ["checkbox": true]]])
        } else {
            _ = try await raw("POST", "pages", [
                "parent": ["type": "data_source_id", "data_source_id": ds.trimmingCharacters(in: .whitespaces)],
                "properties": [
                    "Day": ["title": [["text": ["content": day]]]],
                    "Date": ["date": ["start": day]],
                    "Set by": ["select": ["name": "Me"]],
                    "Confirmed": ["checkbox": true],
                ] as [String: Any],
            ])
        }
    }
}

// MARK: Page

struct CheckOutPage: View {
    @Environment(\.theme) var th
    @Environment(\.bigLead) var lead
    @EnvironmentObject var store: TaskStore
    @ObservedObject private var model = CheckOutModel.shared
    @State private var draft = ""
    @FocusState private var commentFocused: Bool

    private let timeWidth: CGFloat = 150
    private let rightWidth: CGFloat = 230

    var body: some View {
        ZStack(alignment: .bottom) {
            BigPage(top: 36, d2: true) {
                Text("Check out")
                    .font(.system(size: 56, weight: .semibold)).tracking(BigType.tracking(56, 0.035))
                    .foregroundStyle(th.text)
                Text(DayPlan.dayStart().formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
                    .font(.system(size: 17)).foregroundStyle(th.muted).padding(.top, 10)
                summary.padding(.top, 30)
                CapsLabel(text: "The day").padding(.top, 34).padding(.bottom, 14)
                VStack(alignment: .leading, spacing: 10) {
                    if model.loaded && model.shown.isEmpty {
                        Text("Nothing logged yet today.").font(.system(size: 17)).foregroundStyle(th.muted)
                    }
                    ForEach(model.shown) { e in
                        row(e)
                        if model.commenting == e.id || e.comment != nil { commentLine(e) }
                    }
                }
                let left = model.plannedLeft
                if !left.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Rectangle().fill(th.line).frame(height: 1)
                        CapsLabel(text: "Not done").padding(.top, 22).padding(.bottom, 12)
                        VStack(alignment: .leading, spacing: 10) { ForEach(left) { notDone($0) } }
                    }
                    .padding(.top, 46)
                }
                Color.clear.frame(height: 170)
            }
            confirmBar
        }
        .overlay(alignment: .bottomLeading) {
            // Above the confirm bar, so the open panel never covers its button.
            AddDock(placeholder: "Add something you did", done: "Added") { model.add($0) }
                .padding(.leading, lead + 6).padding(.bottom, 116)
        }
        .onAppear { Task { await model.load() } }
        .onChange(of: store.lastRefresh) { _, _ in Task { await model.load() } }
        .onChange(of: model.commenting) { _, id in
            draft = model.entries.first { $0.id == id }?.comment ?? ""
            commentFocused = id != nil
        }
    }

    /// The agent's "How it went", or the day's figures until it has written.
    @ViewBuilder private var summary: some View {
        if let words = model.howItWent {
            HStack(alignment: .top, spacing: 12) {
                RobotIcon(size: 18).foregroundStyle(th.muted).padding(.top, 5)
                Text(words).font(.system(size: 22)).foregroundStyle(th.soft).lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 900, alignment: .leading)
        } else if model.loaded {
            Text(model.figures).font(.system(size: 22)).foregroundStyle(th.soft)
        }
    }

    // MARK: Rows

    private func row(_ e: DayEntry) -> some View {
        let guess = e.kind == .guess
        let over = model.hovered == e.id
        return HStack(alignment: .center, spacing: 20) {
            Text(e.timeRange).font(.system(size: 17).monospacedDigit()).foregroundStyle(th.muted)
                .frame(width: timeWidth, alignment: .leading)
            HStack(alignment: .center, spacing: 16) {
                if guess {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(th.tint(e.area), style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2]))
                        .frame(width: 10, height: 10)
                } else {
                    TaskMark(color: th.tint(e.area))
                }
                Text(guess && !e.title.hasSuffix("?") ? e.title + "?" : e.title)
                    .font(.system(size: 28, weight: .medium)).tracking(BigType.tracking(28, 0.02))
                    .italic(guess)
                    .foregroundStyle(guess ? th.muted : th.text)
                    .lineLimit(2)
            }
            .padding(.leading, -26)
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if guess {
                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            RobotIcon(size: 14)
                            Text("from " + (e.from ?? "agent").lowercased())
                        }
                        .font(.system(size: 14)).foregroundStyle(th.hint)
                        ToolBar {
                            IconTool(label: "Keep", keys: ["↩"], size: 32, action: { model.keep(e) }) {
                                ToolSymbol(name: "checkmark", size: 14)
                            }
                            IconTool(label: "Drop", keys: ["⌫"], size: 32, action: { model.drop(e) }) {
                                ToolSymbol(name: "xmark", size: 13)
                            }
                        }
                    }
                } else {
                    HStack(spacing: 12) {
                        if over && model.commenting != e.id {
                            ToolBar {
                                IconTool(label: "Comment for the AI agent", keys: ["C"], size: 32,
                                         action: { model.commenting = e.id }) {
                                    ToolSymbol(name: "text.bubble", size: 14)
                                }
                            }
                        }
                        if let m = e.shownMinutes, e.start != nil {
                            Text(DayEntry.duration(m)).font(.system(size: 17)).foregroundStyle(th.muted)
                        }
                    }
                }
            }
            .frame(width: rightWidth, alignment: .trailing)
        }
        .frame(minHeight: 40)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { model.hovered = e.id } else if model.hovered == e.id { model.hovered = nil }
        }
    }

    /// ↳ the comment under its row, or the field while writing one.
    private func commentLine(_ e: DayEntry) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Color.clear.frame(width: timeWidth + 20 - 26)
            SubtaskConnector().stroke(th.hint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 16, height: 16).padding(.top, -6)
            if model.commenting == e.id {
                TextField("", text: $draft, prompt: Text("Comment for the AI agent").foregroundStyle(th.hint))
                    .textFieldStyle(.plain).font(.system(size: 17)).foregroundStyle(th.text)
                    .focused($commentFocused)
                    .onSubmit { model.comment(e, draft) }
                    .onExitCommand { model.commenting = nil }
            } else if let c = e.comment {
                Text(c).font(.system(size: 17)).foregroundStyle(th.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { model.commenting = e.id }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, -4)
    }

    private func notDone(_ t: TaskItem) -> some View {
        let on = model.tomorrow.contains(t.id)
        return HStack(alignment: .center, spacing: 20) {
            Color.clear.frame(width: timeWidth)
            HStack(alignment: .center, spacing: 16) {
                TaskMark(color: th.tint(t.area))
                Text(t.title).font(.system(size: 28, weight: .medium)).tracking(BigType.tracking(28, 0.02))
                    .foregroundStyle(th.muted).lineLimit(2)
            }
            .padding(.leading, -26)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { model.toggleTomorrow(t.id) } label: {
                HStack(spacing: 8) {
                    Image(systemName: on ? "checkmark" : "arrow.right").font(.system(size: 12, weight: .semibold))
                    Text("Tomorrow")
                }
                .font(.system(size: 15)).foregroundStyle(on ? th.text : th.soft)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(th.panel, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: rightWidth, alignment: .trailing)
        }
        .frame(minHeight: 40)
    }

    /// Bottom centre: Confirm the day ↩, or a quiet note once it's done.
    private var confirmBar: some View {
        Group {
            if model.confirmed {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold))
                    Text("Day confirmed")
                }
                .font(.system(size: 17)).foregroundStyle(th.muted)
            } else {
                Button { model.confirm() } label: {
                    HStack(spacing: 10) {
                        Text("Confirm the day").font(.system(size: 16, weight: .semibold))
                        KeyCap("↩", onInk: true)
                    }
                    .foregroundStyle(th.bg)
                    .padding(.horizontal, 18).frame(height: 44)
                    .background(th.text, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 40).padding(.bottom, 44)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(stops: [.init(color: th.bg.opacity(0), location: 0),
                                           .init(color: th.bg, location: 0.35)],
                                   startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
    }
}

/// The add box ("Soft panel"): a borderless 720pt panel with a white + square, a field
/// and a faint "↩ add" at the right. Check-out: something I did; area page: a task or project for the agent to
/// sort; project page: a step. After ↩ the hint briefly says what happened.
struct AddPanel: View {
    @Environment(\.theme) var th
    let placeholder: String
    var done = "Sent to the AI agent"
    /// Focus the field as soon as it shows (the add box opened from its + or N).
    var autofocus = false
    let onAdd: (String) -> Void
    /// Esc: when set, closes the box (the add box at the bottom of area and project pages).
    var onEscape: (() -> Void)? = nil
    @State private var text = ""
    @State private var flash: String?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(th.text)
                Image(systemName: "plus").font(.system(size: 15, weight: .semibold)).foregroundStyle(th.bg)
            }
            .frame(width: 28, height: 28)
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(th.soft))
                .textFieldStyle(.plain)
                .font(.system(size: 20, weight: .medium)).foregroundStyle(th.text)
                .focused($focused)
                .onSubmit(submit)
                .onExitCommand { text = ""; focused = false; onEscape?() }
            Group {
                if let flash {
                    Text(flash).font(.system(size: 12)).foregroundStyle(th.muted)
                } else {
                    HStack(spacing: 6) {
                        KeyCap("↩", fill: th.dark ? Color(hex: 0x141414) : th.bg, edge: th.dark ? th.faint : th.line)
                        Text("add").font(.system(size: 12)).foregroundStyle(th.muted)
                    }
                }
            }
            .fixedSize()
        }
        .padding(.vertical, 16).padding(.horizontal, 18)
        .frame(maxWidth: 720, alignment: .leading)
        // "Lifted + edge" (for contrast on black): a lighter fill and a 1pt edge.
        .background(th.dark ? Color(hex: 0x1F1F1F) : th.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(th.dark ? Color(hex: 0x3E3E3E) : th.line, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture { focused = true }
        .onAppear { if autofocus { DispatchQueue.main.async { focused = true } } }
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        onAdd(t)
        text = ""
        flash = done
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { flash = nil }
    }
}

extension Notification.Name {
    /// N on an area or project page: open the add box at the bottom.
    static let openAddDock = Notification.Name("FlowOpenAddDock")
}

/// The add box on area and project pages (simplify pass): a small bordered + and an N key cap
/// at the bottom of the page. Clicking it or pressing N opens the lifted add panel in the same spot with
/// the field focused; esc closes it.
struct AddDock: View {
    @Environment(\.theme) var th
    let placeholder: String
    var done = "Sent to the AI agent"
    let onAdd: (String) -> Void
    @State private var open = false

    var body: some View {
        Group {
            if open {
                AddPanel(placeholder: placeholder, done: done, autofocus: true, onAdd: onAdd,
                         onEscape: { withAnimation(.easeOut(duration: 0.15)) { open = false } })
                    .padding(.leading, -18)
                    .transition(.opacity)
            } else {
                Button { withAnimation(.easeOut(duration: 0.15)) { open = true } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(th.muted)
                            .frame(width: 22, height: 22)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(th.dark ? th.faint : th.line, lineWidth: 1))
                        KeyCap("N")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAddDock)) { _ in
            withAnimation(.easeOut(duration: 0.15)) { open = true }
        }
    }
}
