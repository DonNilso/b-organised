import Foundation

/// How one Notion database maps onto TaskItem: which column means what. Set up in Settings → Notion
/// (made by Create databases, or matched to an existing database by NotionSetup.detect).
struct SourceMapping: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var dataSourceID: String
    var title: String
    var status: String
    var statusValues: [String: TaskStatus]      // Notion value -> status
    var statusWrite: [TaskStatus: String]       // status -> Notion value
    var area: String?                           // select property; nil = fixed area
    var fixedArea: String?
    var due: String
    var waitingOn: String
    var parent: String
    var blockedBy: String
    var minutes: String
    var notes: String
    var assignee: String?                       // people property used to filter to me
    var archivedValues: [String]
    /// The AI agent's select and note, and its pick for today's plan. Optional so older saved settings load.
    var agent: String? = "AI agent"
    var agentNote: String? = "AI agent note"
    var aiField: String { agent ?? "AI agent" }
    var aiNoteField: String { agentNote ?? "AI agent note" }
    var agentPick: String? = "AI pick"
    var agentWhy: String? = "AI why"
    var aiPickField: String { agentPick ?? "AI pick" }
    var aiWhyField: String { agentWhy ?? "AI why" }
    /// Set by the app on Waiting, cleared on Ready again; and the wait a follow-up task chases.
    var waitingSince: String? = "Waiting since"
    var followUpFor: String? = "Follow-up for"
    var waitingSinceField: String { waitingSince ?? "Waiting since" }
    var followUpField: String { followUpFor ?? "Follow-up for" }
    /// The Status column's Notion type: "status" (default) or "select".
    var statusKind: String? = nil
    var statusType: String { statusKind ?? "status" }

    /// The columns of a database made by Settings → Notion → Create databases (see NotionSetup).
    static func standard(id: String = UUID().uuidString, name: String = "Tasks", dataSourceID: String) -> SourceMapping {
        SourceMapping(
            id: id, name: name, dataSourceID: dataSourceID,
            title: "Name", status: "Status",
            statusValues: ["Not started": .notStarted, "In progress": .inProgress, "Waiting": .waiting, "Done": .done],
            statusWrite: [.notStarted: "Not started", .inProgress: "In progress", .waiting: "Waiting", .done: "Done"],
            area: "Area", fixedArea: nil,
            due: "Due", waitingOn: "Waiting on", parent: "Parent task", blockedBy: "Blocked by",
            minutes: "Time spent (min)", notes: "Notes", assignee: nil, archivedValues: [],
            statusKind: "select")
    }
}

/// Settings. Secrets live in a private file (see Keychain.swift), the rest in UserDefaults.
enum Config {
    static let defaults = UserDefaults.standard

    /// The task databases. Empty until set up in Settings → Notion.
    static var sources: [SourceMapping] {
        get {
            if let d = defaults.data(forKey: "sources"),
               let s = try? JSONDecoder().decode([SourceMapping].self, from: d) { return s }
            return []
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "sources") }
    }
    /// Notion user id used to filter shared (team) databases to my tasks.
    static var myUserID: String {
        get { defaults.string(forKey: "myUserID") ?? "" }
        set { defaults.set(newValue, forKey: "myUserID") }
    }
    static var agentURL: String {
        get { defaults.string(forKey: "agentURL") ?? "" }
        set { defaults.set(newValue, forKey: "agentURL") }
    }
    /// An AI agent is set up (a webhook URL). Without one, the agent's parts of the app stay hidden
    /// and captures go straight into Notion.
    static var hasAgent: Bool { !agentURL.isEmpty }
    static var agentSecret: String {
        get { Keychain.get("agentSecret") ?? "" }
        set { Keychain.set(newValue, for: "agentSecret") }
    }
    static var notionToken: String {
        get { Keychain.get("notionToken") ?? "" }
        set { Keychain.set(newValue, for: "notionToken") }
    }
    static var darkMode: Bool {
        get { defaults.object(forKey: "darkMode") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "darkMode") }
    }
    /// Areas in order: the options of each database's area column, then fixed areas. Read from Notion
    /// when a database is added and on refresh (TaskStore.refreshAreas).
    static var areas: [String] {
        get { defaults.stringArray(forKey: "areas") ?? [] }
        set { defaults.set(newValue, forKey: "areas") }
    }

    /// The database new tasks go to: the one whose fixed area this is, else the first with an area column.
    static func source(forArea area: String?) -> SourceMapping? {
        if let area, let s = sources.first(where: { $0.fixedArea == area }) { return s }
        return sources.first { $0.area != nil && $0.assignee == nil } ?? sources.first { $0.area != nil } ?? sources.first
    }
}
