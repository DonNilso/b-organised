import Foundation

enum TaskStatus: String, Codable, CaseIterable {
    case notStarted, inProgress, waiting, done
}

/// One of the three non-overlapping views.
enum Lane: String, CaseIterable, Identifiable {
    case now = "Now", next = "Next", waiting = "Waiting"
    var id: String { rawValue }
}

/// The agent's state on a task handed to it (the "the agent" select in Notion). nil: the task is yours.
enum AIState: String, Codable, CaseIterable {
    case queued = "Queued", onIt = "On it", needsYou = "Needs you", done = "Done"
}

/// A task from either database, normalised through its `SourceMapping`.
struct TaskItem: Identifiable, Hashable, Codable {
    let id: String              // Notion page id (dashed or not, normalised to no dashes)
    let source: String          // SourceMapping.id
    var title: String
    var status: TaskStatus
    var area: String            // the area select, or the source's fixed area
    var due: Date?
    var waitingOn: String?
    var parentID: String?
    var blockedBy: [String]
    var minutes: Double
    var notes: String?
    var url: URL?
    var edited: Date?
    /// Loaded only because one of my tasks points at it (someone else's blocker or project).
    /// It counts for blocking and grouping but never shows in my lists.
    var external = false
    /// Set when the task is the agent's.
    var ai: AIState? = nil
    /// One line from the agent: what it needs, or what it prepped. Shown as a chat bubble.
    var aiNote: String? = nil
    /// The agent's suggested place in today's plan (1 = first), and one line on why.
    var aiPick: Int? = nil
    var aiWhy: String? = nil
    /// When it went to Waiting (Flow sets it), the wait a follow-up task chases, and when the page was made.
    var waitingSince: Date? = nil
    var followUpFor: String? = nil
    var created: Date? = nil

    var isDone: Bool { status == .done }
    /// Due within two days: the date shows in coral.
    var dueSoon: Bool { due.map { $0 < Date().addingTimeInterval(2 * 86_400) } ?? false }
    /// The agent is working on it, so it stays out of my lists until it needs me.
    var aiBusy: Bool { !isDone && (ai == .queued || ai == .onIt) }
    /// Saved raw to Notion while the agent was unreachable; shows under Inbox until sorted.
    var needsTriage: Bool {
        guard let n = notes else { return false }
        return n.hasPrefix(Self.triageMarker) || n.hasPrefix(Self.oldTriageMarker)
    }
    static let triageMarker = "Captured while the AI agent was unreachable"
    /// What older versions wrote, still recognised.
    static let oldTriageMarker = "Captured in Flow while"
}

extension String {
    /// Notion ids come with and without dashes; compare without.
    var notionID: String { replacingOccurrences(of: "-", with: "").lowercased() }
}

/// Derived facts about the whole task set: lanes, projects, steps.
struct TaskGraph {
    let all: [String: TaskItem]
    let children: [String: [TaskItem]]
    /// Ids my tasks point at that could not be loaded this time. Treated as still open,
    /// so a task never looks ready just because its blocker is someone else's.
    let unresolved: Set<String>

    init(_ items: [TaskItem], unresolved: Set<String> = []) {
        self.unresolved = unresolved
        var map: [String: TaskItem] = [:]
        for t in items { map[t.id] = t }
        all = map
        var kids: [String: [TaskItem]] = [:]
        for t in items { if let p = t.parentID, map[p] != nil { kids[p, default: []].append(t) } }
        children = kids
    }

    func isProject(_ t: TaskItem) -> Bool { !(children[t.id] ?? []).isEmpty }

    /// Blockers that are still open, including ones that could not be loaded yet.
    /// Ids that were looked up and are gone or not shared count as done.
    func openBlockers(_ t: TaskItem) -> [TaskItem] {
        t.blockedBy.compactMap { id in
            if let b = all[id] { return b.isDone ? nil : b }
            return unresolved.contains(id) ? Self.placeholder(id) : nil
        }
    }

    private static func placeholder(_ id: String) -> TaskItem {
        TaskItem(id: id, source: "", title: "a task not loaded yet", status: .notStarted, area: "",
                 due: nil, waitingOn: nil, parentID: nil, blockedBy: [], minutes: 0,
                 notes: nil, url: nil, edited: nil, external: true)
    }

    func lane(_ t: TaskItem) -> Lane? {
        if t.isDone || t.external { return nil }
        if t.ai == .needsYou { return .now }
        if t.aiBusy { return nil }
        if t.status == .waiting { return .waiting }
        if !openBlockers(t).isEmpty { return .next }
        if isProject(t) { return nil }  // a project shows through its ready steps
        return .now
    }

    func items(in lane: Lane) -> [TaskItem] {
        all.values.filter { self.lane($0) == lane }.sorted(by: Self.order)
    }

    /// What finishing `t` would unlock.
    func unlocks(_ t: TaskItem) -> [TaskItem] {
        all.values.filter { $0.blockedBy.contains(t.id) && !$0.isDone && !$0.external }.sorted(by: Self.order)
    }

    func parent(_ t: TaskItem) -> TaskItem? { t.parentID.flatMap { all[$0] } }

    func steps(of project: TaskItem) -> [TaskItem] { (children[project.id] ?? []).sorted(by: Self.order) }

    func progress(_ project: TaskItem) -> (done: Int, total: Int) {
        let s = children[project.id] ?? []
        return (s.filter(\.isDone).count, s.count)
    }

    /// Steps placed into stages: a step's stage is one more than its deepest blocker inside the project.
    func stages(of project: TaskItem) -> [[TaskItem]] {
        let steps = children[project.id] ?? []
        let ids = Set(steps.map(\.id))
        var memo: [String: Int] = [:]
        func depth(_ t: TaskItem, _ seen: Set<String>) -> Int {
            if let d = memo[t.id] { return d }
            let inner = t.blockedBy.filter { ids.contains($0) && !seen.contains($0) }.compactMap { all[$0] }
            let d = inner.map { depth($0, seen.union([t.id])) + 1 }.max() ?? 0
            memo[t.id] = d
            return d
        }
        var out: [[TaskItem]] = []
        for s in steps {
            let d = depth(s, [])
            while out.count <= d { out.append([]) }
            out[d].append(s)
        }
        return out.map { $0.sorted(by: Self.order) }
    }

    var projects: [TaskItem] {
        all.values.filter { isProject($0) && !$0.isDone }.sorted(by: Self.order)
    }

    /// Standalone tasks: no children and no parent.
    var looseTasks: [TaskItem] {
        all.values.filter { !$0.isDone && !$0.external && !$0.aiBusy && !isProject($0) && ($0.parentID.flatMap { all[$0] } == nil) }
            .sorted(by: Self.order)
    }

    static func order(_ a: TaskItem, _ b: TaskItem) -> Bool {
        switch (a.due, b.due) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }
}
