import SwiftUI

/// Small, exact edits from the task card or the list: due date, waiting, title and description.
/// They go straight to Notion (never via the agent). ⌘Z undoes any change made in Flow, ⌘⇧Z redoes it.
@MainActor
final class QuickEdit: ObservableObject {
    enum Field { case due, waiting }
    enum What { case due, waiting, text, status, ai }
    /// One change: the task as it was, which fields changed, and how to say it ("Due → Fri").
    struct Undo { let before: TaskItem; let what: What; let label: String }

    /// The one-line field that is open (D or W), and on which task.
    @Published var field: Field?
    @Published var taskID: String?
    @Published var text = ""
    /// Asks the open task to show its note box (N).
    @Published var noting: String?
    /// A on a task: open its comment box for handing it to the agent.
    @Published var handing: String?
    /// Task whose title and description are open for editing in its card (E or the pencil).
    @Published var editing: String?
    /// Asks the card of this task to open its "How did it go?" box (⌘F).
    @Published var finishing: String?

    func open(_ f: Field, _ id: String) { editing = nil; taskID = id; text = ""; field = f }
    func close() { field = nil; taskID = nil; text = "" }
}

/// The line at the bottom after a quick edit.
struct EditToast: Equatable {
    var id = UUID()
    var text: String
    var undo: Bool
}

// MARK: Due dates as typed

enum DueParse {
    enum Result: Equatable { case date(Date), clear, invalid, empty }

    private static let months: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "mär": 3, "apr": 4, "may": 5, "mai": 5, "jun": 6, "jul": 7,
        "aug": 8, "sep": 9, "oct": 10, "okt": 10, "nov": 11, "dec": 12, "dez": 12,
    ]
    private static let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    /// "fri", "tomorrow", "12 jan", "12.1.", "+3", "today" or "none". A weekday means the next one
    /// (a week ahead if it's today); a day and month that already passed this year means next year.
    static func parse(_ raw: String, today: Date = Date(), cal: Calendar = .current) -> Result {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s.isEmpty { return .empty }
        if ["none", "no", "-", "clear"].contains(s) { return .clear }
        let day = cal.startOfDay(for: today)
        func plus(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: day) ?? day }
        if s == "today" { return .date(day) }
        if ["tomorrow", "tmr", "tmrw"].contains(s) { return .date(plus(1)) }
        if s.hasPrefix("+"), let n = Int(s.dropFirst()), n >= 0, n < 3650 { return .date(plus(n)) }
        if s.count >= 3, s.allSatisfy(\.isLetter), let i = weekdays.firstIndex(where: { s.hasPrefix($0) }) {
            let now = cal.component(.weekday, from: day) - 1
            let n = (i - now + 7) % 7
            return .date(plus(n == 0 ? 7 : n))
        }
        let digits = s.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 2, let d = Int(digits) else { return .invalid }
        var rest = s.dropFirst(digits.count)
        if rest.first == "." {
            rest = rest.dropFirst()
            let md = rest.prefix(while: \.isNumber)
            let tail = rest.dropFirst(md.count)
            guard let m = Int(md), tail.isEmpty || tail == "." else { return .invalid }
            return make(d, m, from: day, cal: cal)
        }
        let word = rest.trimmingCharacters(in: .whitespaces)
        guard word.count >= 3, let m = months[String(word.prefix(3))] else { return .invalid }
        return make(d, m, from: day, cal: cal)
    }

    private static func make(_ d: Int, _ m: Int, from day: Date, cal: Calendar) -> Result {
        let year = cal.component(.year, from: day)
        for y in [year, year + 1] {
            guard let date = cal.date(from: DateComponents(year: y, month: m, day: d)),
                  cal.component(.day, from: date) == d, cal.component(.month, from: date) == m else { return .invalid }
            if date >= day { return .date(date) }
        }
        return .invalid
    }

    /// Notion's date-only format.
    static func notionDay(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// "Tomorrow", "Fri", "12 Jan": for the toast and the due chip.
    static func word(_ d: Date) -> String {
        Calendar.current.isDateInTomorrow(d) ? "Tomorrow" : Fmt.due(d)
    }

    /// "Friday 12 Dec": the preview next to the due field.
    static func long(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEEE d MMM"
        return f.string(from: d)
    }
}

// MARK: Notion writes

extension NotionClient {
    func setDue(_ t: TaskItem, _ d: Date?, m: SourceMapping) async throws {
        let value: Any = d.map { ["start": DueParse.notionDay($0)] as [String: Any] } ?? NSNull()
        _ = try await raw("PATCH", "pages/\(t.id)", ["properties": [m.due: ["date": value]]])
    }

    func setWaitingOn(_ t: TaskItem, _ who: String?, m: SourceMapping) async throws {
        _ = try await raw("PATCH", "pages/\(t.id)", ["properties": [m.waitingOn: ["rich_text": Self.chunks(who ?? "")]]])
    }

    func setText(_ t: TaskItem, title: String, notes: String, m: SourceMapping) async throws {
        _ = try await raw("PATCH", "pages/\(t.id)", ["properties": [
            m.title: ["title": Self.chunks(title)],
            m.notes: ["rich_text": Self.chunks(notes)],
        ]])
    }
}

// MARK: Store

extension TaskStore {
    func setDue(_ t: TaskItem, _ d: Date?) async {
        guard let m = mapping(t) else { return }
        let label = d.map { "Due → " + DueParse.word($0) } ?? "Due date removed"
        _ = m
        record(t, .due, label)
        say(label)
        await change(t, [.due(d)])
    }

    func setWaiting(_ t: TaskItem, on who: String) async {
        record(t, .waiting, "Waiting on \(who)")
        say("Waiting on \(who)")
        await setStatus(t, .waiting, waitingOn: who)
    }

    func readyAgain(_ t: TaskItem) async {
        record(t, .waiting, "Ready again")
        say("Ready again")
        await setStatus(t, .notStarted)
    }

    func saveText(_ t: TaskItem, title: String, notes: String) async {
        guard let m = mapping(t), !title.isEmpty, title != t.title || notes != (t.notes ?? "") else { return }
        _ = m
        record(t, .text, "Edited \(t.title)")
        if focus?.taskID == t.id { focus?.title = title }
        say("Saved")
        await change(t, [.text(title: title, notes: notes)])
    }

    /// Remembers the task as it is before a change, for ⌘Z. A new change clears redo.
    func record(_ t: TaskItem, _ what: QuickEdit.What, _ label: String) {
        undoStack.append(QuickEdit.Undo(before: task(t.id) ?? t, what: what, label: label))
        if undoStack.count > 30 { undoStack.removeFirst(undoStack.count - 30) }
        redoStack.removeAll()
    }

    var canUndo: Bool { !undoStack.isEmpty }

    /// ⌘Z: puts back the last change made in Flow, in Notion too. Works through the last 30.
    func undoLastEdit() async {
        guard let u = undoStack.popLast() else { say("Nothing to undo", undo: false); return }
        redoStack.append(QuickEdit.Undo(before: task(u.before.id) ?? u.before, what: u.what, label: u.label))
        say("Undone: " + u.label, undo: false)
        await restore(u)
    }

    /// ⌘⇧Z: does the last undone change again.
    func redoLastEdit() async {
        guard let r = redoStack.popLast() else { say("Nothing to redo", undo: false); return }
        undoStack.append(QuickEdit.Undo(before: task(r.before.id) ?? r.before, what: r.what, label: r.label))
        say("Redone: " + r.label, undo: false)
        await restore(r)
    }

    /// Writes the snapshot's fields for this kind of change back, here and in Notion.
    private func restore(_ u: QuickEdit.Undo) async {
        let b = u.before
        guard mapping(b) != nil else { return }
        let now = task(b.id) ?? b
        switch u.what {
        case .due:
            await change(now, [.due(b.due)])
        case .waiting, .status:
            var cs: [FieldChange] = [.status(b.status), .waitingSince(b.waitingSince)]
            if u.what == .waiting { cs.append(.waitingOn(b.waitingOn)) }
            await change(now, cs)
        case .text:
            if focus?.taskID == b.id { focus?.title = b.title }
            await change(now, [.text(title: b.title, notes: b.notes ?? "")])
        case .ai:
            await change(now, [.ai(b.ai?.rawValue)])
        }
        await refresh()
    }

    /// Shows the line for 5 seconds (2 for a plain notice).
    func say(_ text: String, undo: Bool = true) {
        let t = EditToast(text: text, undo: undo)
        toast = t
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: undo ? 5_000_000_000 : 2_000_000_000)
            guard let self, self.toast?.id == t.id else { return }
            self.toast = nil
        }
    }

}

// MARK: Views

/// "Due → Fri  ⌘Z undo" at the bottom of the window.
struct EditToastView: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    let toast: EditToast

    var body: some View {
        HStack(spacing: 12) {
            Text(toast.text).font(.system(size: 13)).foregroundStyle(th.soft)
            if toast.undo {
                Button { Task { await store.undoLastEdit() } } label: {
                    HStack(spacing: 6) {
                        KeyCaps("⌘", "Z")
                        Text("undo").font(.system(size: 12)).foregroundStyle(th.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(th.raised, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(th.line))
        .shadow(color: .black.opacity(th.dark ? 0.4 : 0.1), radius: 10, y: 4)
    }
}

/// The one-line field for D (due) and W (waiting on). In the card, or at the bottom for a list row.
struct QuickEditField: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    @ObservedObject var edit: QuickEdit
    let task: TaskItem
    var showTitle = false
    @FocusState private var focused: Bool

    private var isDue: Bool { edit.field == .due }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showTitle {
                Text(task.title).font(.system(size: 12)).foregroundStyle(th.muted).lineLimit(1)
            }
            HStack(spacing: 10) {
                Text(isDue ? "Due" : "Waiting on").font(.system(size: 12)).foregroundStyle(th.muted)
                TextField(isDue ? "fri, tomorrow, 12 jan, +3, none" : "Who?", text: $edit.text)
                    .textFieldStyle(.plain).font(.system(size: 14)).foregroundStyle(th.text)
                    .focused($focused)
                    .onSubmit(submit)
                    .onExitCommand { edit.close() }
                if isDue, !preview.isEmpty {
                    Text(preview).font(.system(size: 13))
                        .foregroundStyle(DueParse.parse(edit.text) == .invalid ? th.faint : th.soft)
                }
                KeyCap("↩")
                Button { edit.close() } label: { KeyCap("esc") }.buttonStyle(.plain)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(th.bg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(th.line))
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private var preview: String {
        switch DueParse.parse(edit.text) {
        case .empty: ""
        case .invalid: "?"
        case .clear: "No due date"
        case .date(let d): DueParse.long(d)
        }
    }

    private func submit() {
        let t = task
        if isDue {
            switch DueParse.parse(edit.text) {
            case .date(let d): edit.close(); Task { await store.setDue(t, d) }
            case .clear: edit.close(); Task { await store.setDue(t, nil) }
            case .empty, .invalid: break
            }
        } else {
            let who = edit.text.trimmingCharacters(in: .whitespaces)
            guard !who.isEmpty else { return }
            edit.close()
            Task { await store.setWaiting(t, on: who) }
        }
    }
}
