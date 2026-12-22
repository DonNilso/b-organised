import Foundation

/// A local copy that syncs with Notion. Notion stays the source of truth:
/// - The task list is saved on this Mac after every refresh and shown at launch, so the app works offline.
/// - Every change made here is one `FieldChange`, kept in `EditQueue` (on disk) and shown on top of the copy
///   until the backend has it. It's written right away when online, and on each refresh otherwise.
/// - Conflicts: if the field changed in Notion after my edit (someone else, or the agent), the newer one wins.
/// The backend is a protocol, so something other than Notion can sit behind the same queue later.

/// One field of a task set to a value. The unit of the offline queue.
enum FieldChange: Codable, Equatable {
    case status(TaskStatus)
    case waitingOn(String?)
    case waitingSince(Date?)
    case due(Date?)
    case text(title: String, notes: String)
    case minutes(Double)
    case ai(String?)            // AIState raw value; nil = mine again
    case line(String)           // a line added to the page body (never merged, never in conflict)

    /// Changes with the same key replace each other in the queue.
    var key: String? {
        switch self {
        case .status: "status"
        case .waitingOn: "waitingOn"
        case .waitingSince: "waitingSince"
        case .due: "due"
        case .text: "text"
        case .minutes: "minutes"
        case .ai: "ai"
        case .line: nil
        }
    }

    func apply(to t: inout TaskItem) {
        switch self {
        case .status(let s): t.status = s
        case .waitingOn(let w): t.waitingOn = w
        case .waitingSince(let d): t.waitingSince = d
        case .due(let d): t.due = d
        case .text(let title, let notes): t.title = title; t.notes = notes.isEmpty ? nil : notes
        case .minutes(let m): t.minutes = m
        case .ai(let a): t.ai = a.flatMap(AIState.init(rawValue:))
        case .line: break
        }
    }

    /// The task already has this value (dates by day, minutes rounded, as Notion stores them).
    func holds(in t: TaskItem) -> Bool {
        func sameDay(_ a: Date?, _ b: Date?) -> Bool {
            switch (a, b) {
            case (nil, nil): true
            case let (x?, y?): Calendar.current.isDate(x, inSameDayAs: y)
            default: false
            }
        }
        switch self {
        case .status(let s): return t.status == s
        case .waitingOn(let w): return (t.waitingOn ?? "") == (w ?? "")
        case .waitingSince(let d): return sameDay(t.waitingSince, d)
        case .due(let d): return sameDay(t.due, d)
        case .text(let title, let notes): return t.title == title && (t.notes ?? "") == notes
        case .minutes(let m): return t.minutes.rounded() == m.rounded()
        case .ai(let a): return t.ai?.rawValue == a
        case .line: return false
        }
    }

    /// What the task has now for the same field: the base an edit is made on.
    func current(in t: TaskItem) -> FieldChange? {
        switch self {
        case .status: .status(t.status)
        case .waitingOn: .waitingOn(t.waitingOn)
        case .waitingSince: .waitingSince(t.waitingSince)
        case .due: .due(t.due)
        case .text: .text(title: t.title, notes: t.notes ?? "")
        case .minutes: .minutes(t.minutes)
        case .ai: .ai(t.ai?.rawValue)
        case .line: nil
        }
    }
}

/// A change waiting for the backend.
struct PendingEdit: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    let taskID: String
    let source: String
    var change: FieldChange
    /// The field's value in the last copy from the backend, before my first change to it.
    let base: FieldChange?
    /// When I last changed it (the newer change wins).
    var at: Date

    enum Outcome: Equatable { case write, alreadyThere, theirsIsNewer }

    /// What to do with this edit given the backend's current copy of the task.
    func check(against remote: TaskItem?) -> Outcome {
        guard let remote else { return .write }
        if change.holds(in: remote) { return .alreadyThere }
        if let base, !base.holds(in: remote), let edited = remote.edited, edited > at { return .theirsIsNewer }
        return .write
    }
}

/// Where tasks are written. Notion today.
protocol TaskBackend {
    func write(_ c: FieldChange, to t: TaskItem, m: SourceMapping) async throws
}

extension NotionClient: TaskBackend {
    func write(_ c: FieldChange, to t: TaskItem, m: SourceMapping) async throws {
        switch c {
        case .status(let s): try await setStatus(t, s, m: m)
        case .waitingOn(let w): try await setWaitingOn(t, w, m: m)
        case .waitingSince(let d): try await setWaitingSince(t, d, m: m)
        case .due(let d): try await setDue(t, d, m: m)
        case .text(let title, let notes): try await setText(t, title: title, notes: notes, m: m)
        case .minutes(let v): try await setMinutes(t, v, m: m)
        case .ai(let a): try await setAI(t, a.flatMap(AIState.init(rawValue:)), m: m)
        case .line(let l): try await appendLine(t, l)
        }
    }

    /// A refusal that a retry won't fix (the page is gone, or the change is invalid): drop the edit.
    static func isPermanent(_ e: Error) -> Bool {
        if case Failure.http(let code, _) = e { return (400..<500).contains(code) && code != 409 && code != 429 }
        return false
    }
}

/// Changes not yet written, oldest first. Kept in UserDefaults so a restart doesn't lose them.
@MainActor
enum EditQueue {
    private static let key = "pendingEdits"

    static var items: [PendingEdit] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder.iso.decode([PendingEdit].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder.iso.encode(newValue), forKey: key) }
    }

    /// Adds a change. One for the same field of the same task replaces it, keeping the first base.
    static func add(_ c: FieldChange, task t: TaskItem, remote: TaskItem?) {
        var all = items
        if let k = c.key, let i = all.firstIndex(where: { $0.taskID == t.id && $0.change.key == k }) {
            all[i].change = c
            all[i].at = Date()
        } else {
            all.append(PendingEdit(taskID: t.id, source: t.source, change: c, base: c.current(in: remote ?? t), at: Date()))
        }
        items = all
    }

    static func remove(_ id: String) { items = items.filter { $0.id != id } }

    /// Puts the queued changes on top of tasks from the backend.
    static func overlay(_ tasks: inout [TaskItem]) {
        for e in items {
            if let i = tasks.firstIndex(where: { $0.id == e.taskID }) { e.change.apply(to: &tasks[i]) }
        }
    }
}

/// The last task list from the backend, on disk next to the journal, so the app opens with tasks offline.
enum TaskCache {
    struct Snapshot: Codable {
        var bySource: [String: [TaskItem]]
        var related: [String: TaskItem]
        var saved: Date
    }

    private static var file: URL { Journal.file.deletingLastPathComponent().appendingPathComponent("tasks-cache.json") }

    static func save(_ s: Snapshot) {
        guard let data = try? JSONEncoder.iso.encode(s) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func load() -> Snapshot? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.iso.decode(Snapshot.self, from: $0) }
    }
}
