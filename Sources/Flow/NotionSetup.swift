import Foundation

/// Setting the app up on someone's Notion: make every database it uses under one page (Create databases),
/// or match an existing tasks database's columns (detect), and list the workspace's people (for "only my
/// tasks" on shared databases).
enum NotionSetup {
    /// What Create databases made: data source ids, ready for Config.
    struct Made {
        var tasks: String
        var plans: String
        var focusSessions: String
        var reflections: String
        var reviews: String
        var areas: [String]
    }

    struct Person: Hashable { let id: String; let name: String }

    /// A page id from a Notion link or a bare id (the last 32 hex characters).
    static func pageID(_ link: String) -> String? {
        let s = link.replacingOccurrences(of: "-", with: "").lowercased()
            .components(separatedBy: CharacterSet(charactersIn: "?#")).first ?? ""
        let hex = try! NSRegularExpression(pattern: "[0-9a-f]{32,}")
        guard let m = hex.matches(in: s, range: NSRange(s.startIndex..., in: s)).last,
              let r = Range(m.range, in: s) else { return nil }
        return String(s[r].suffix(32))
    }

    // MARK: Create databases

    private static func select(_ names: [String], colors: [String] = []) -> [String: Any] {
        ["select": ["options": names.enumerated().map { i, n in
            ["name": n, "color": i < colors.count ? colors[i] : "default"] }]]
    }
    private static let text: [String: Any] = ["rich_text": [String: Any]()]
    private static let date: [String: Any] = ["date": [String: Any]()]
    private static let number: [String: Any] = ["number": ["format": "number"]]
    private static let url: [String: Any] = ["url": [String: Any]()]
    private static func title() -> [String: Any] { ["title": [String: Any]()] }

    static let starterAreas = ["Personal", "Work"]

    static var taskColumns: [String: Any] {
        [
            "Name": title(),
            "Status": select(["Not started", "In progress", "Waiting", "Done"], colors: ["gray", "blue", "yellow", "green"]),
            "Area": select(starterAreas, colors: ["green", "blue"]),
            "Due": date,
            "Waiting on": text,
            "Waiting since": date,
            "Time spent (min)": number,
            "Notes": text,
            "AI agent": select(AIState.allCases.map(\.rawValue), colors: ["gray", "blue", "red", "green"]),
            "AI agent note": text,
            "AI pick": number,
            "AI why": text,
        ]
    }
    static var planColumns: [String: Any] {
        ["Day": title(), "Date": date, "Tasks": text, "Set by": select(["Me", "Agent"]),
         "How it went": text, "Confirmed": ["checkbox": [String: Any]()]]
    }
    static var focusColumns: [String: Any] {
        ["Session": title(), "Task ID": text, "Task": url, "Start": date, "End": date,
         "Minutes": number, "Paused (min)": number, "Area": select([]),
         "Source": select(["Timer", "Check-out", "Backfill"]),
         "Ended": select([FocusEnd.done, .switched, .stopped].map(\.rawValue)),
         "Check-out": select(["Guess", "Kept", "Dropped"]),
         "From": select(["Calendar", "Mail", "Call", "Me"]), "Comment": text]
    }
    static var reflectionColumns: [String: Any] {
        ["Reflection": title(), "Raw": text, "Tidy": text, "Learnings": text, "Task": url,
         "Area": select([]), "Date": date]
    }
    static var reviewColumns: [String: Any] {
        ["Headline": title(), "Type": select(["Day", "Week"]), "Date": date, "Verdict": text, "Summary": text,
         "Thoughts": text, "Themes": text, "Rating": select(["Good", "Okay", "Weak"], colors: ["green", "yellow", "red"])]
    }

    /// Makes the five databases under `page` (which must be shared with the integration).
    static func createAll(_ client: NotionClient, page: String) async throws -> Made {
        let tasks = try await client.createDatabase(under: page, title: "Tasks", properties: taskColumns)
        // Relations to itself can only be added once the database exists.
        let one: (String) -> [String: Any] = { _ in
            ["relation": ["data_source_id": tasks, "type": "single_property", "single_property": [String: Any]()]]
        }
        _ = try await client.raw("PATCH", "data_sources/\(tasks)", ["properties": [
            "Parent task": one(""), "Blocked by": one(""), "Follow-up for": one(""),
        ]])
        let plans = try await client.createDatabase(under: page, title: "Day plans", properties: planColumns)
        let focus = try await client.createDatabase(under: page, title: "Focus sessions", properties: focusColumns)
        let reflections = try await client.createDatabase(under: page, title: "Reflections", properties: reflectionColumns)
        let reviews = try await client.createDatabase(under: page, title: "Reviews", properties: reviewColumns)
        return Made(tasks: tasks, plans: plans, focusSessions: focus, reflections: reflections, reviews: reviews,
                    areas: starterAreas)
    }

    /// Saves what createAll made as the app's settings.
    @MainActor static func use(_ made: Made) {
        Config.sources = [.standard(id: "tasks", dataSourceID: made.tasks)]
        Config.plansDataSourceID = made.plans
        Config.focusSessionsDataSourceID = made.focusSessions
        Config.reflectionsDataSourceID = made.reflections
        Config.reviewsDataSourceID = made.reviews
        Config.areas = made.areas
    }

    // MARK: Use an existing database

    /// Reads a database's columns and matches them by type and name. `id` may be a data source id, a
    /// database id or a link to the database.
    static func detect(_ client: NotionClient, _ idOrLink: String) async throws -> (SourceMapping, [String]) {
        guard let raw = pageID(idOrLink) else { throw Problem("That doesn't look like a Notion link or id.") }
        let ds = try await dataSourceID(client, raw)
        let json = try await client.raw("GET", "data_sources/\(ds)")
        let name = ((json["title"] as? [[String: Any]]) ?? []).compactMap { $0["plain_text"] as? String }.joined()
        let props = json["properties"] as? [String: [String: Any]] ?? [:]
        return try match(props, dataSourceID: ds, name: name.isEmpty ? "Tasks" : name)
    }

    /// A database id gives its first data source; a data source id is used as is.
    private static func dataSourceID(_ client: NotionClient, _ id: String) async throws -> String {
        if (try? await client.raw("GET", "data_sources/\(id)")) != nil { return id }
        let db = try await client.raw("GET", "databases/\(id)")
        guard let first = (db["data_sources"] as? [[String: Any]])?.first?["id"] as? String else {
            throw Problem("That database has no data source the integration can see.")
        }
        return first.notionID
    }

    struct Problem: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }

    /// Column matching, kept apart from the network so it can be tested.
    static func match(_ props: [String: [String: Any]], dataSourceID: String, name: String) throws -> (SourceMapping, [String]) {
        func of(_ type: String) -> [String] { props.filter { $0.value["type"] as? String == type }.map(\.key).sorted() }
        /// The first column of one of `types` whose name is one of `names` (any case), else nil.
        func named(_ names: [String], _ types: [String]) -> String? {
            let lower = names.map { $0.lowercased() }
            let cands = types.flatMap(of)
            for n in lower { if let hit = cands.first(where: { $0.lowercased() == n }) { return hit } }
            return nil
        }
        guard let title = of("title").first else { throw Problem("That database has no title column.") }
        guard let status = named(["Status", "State"], ["status", "select"]) ?? of("status").first else {
            throw Problem("No Status column found. Add a Status (status or select) column first.")
        }
        let statusKind = props[status]?["type"] as? String ?? "status"
        let options = ((props[status]?[statusKind] as? [String: Any])?["options"] as? [[String: Any]] ?? [])
        let groups = (props[status]?[statusKind] as? [String: Any])?["groups"] as? [[String: Any]] ?? []
        var values: [String: TaskStatus] = [:], write: [TaskStatus: String] = [:]
        var archived: [String] = []
        for o in options {
            guard let n = o["name"] as? String else { continue }
            let id = o["id"] as? String
            let group = (groups.first { ($0["option_ids"] as? [String] ?? []).contains(id ?? "-") }?["name"] as? String)?.lowercased()
            let low = n.lowercased()
            let s: TaskStatus
            if low.contains("wait") || low.contains("blocked") { s = .waiting }
            else if group == "complete" || ["done", "complete", "completed", "finished", "archived", "cancelled", "canceled"].contains(low) { s = .done }
            else if group == "in progress" || low.contains("progress") || low == "doing" || low == "started" { s = .inProgress }
            else { s = .notStarted }
            values[n] = s
            if write[s] == nil { write[s] = n }
            if s == .done && write[.done] != n { archived.append(n) }
        }
        if write[.done] == nil { throw Problem("The Status column needs a Done option.") }
        let area = named(["Area", "Category", "Areas", "Project area"], ["select"])
        let areas = area.flatMap { ((props[$0]?["select"] as? [String: Any])?["options"] as? [[String: Any]])?
            .compactMap { $0["name"] as? String } } ?? []
        let rel = of("relation")
        var m = SourceMapping(
            id: UUID().uuidString, name: name, dataSourceID: dataSourceID,
            title: title, status: status, statusValues: values, statusWrite: write,
            area: area, fixedArea: area == nil ? name : nil,
            due: named(["Due", "Due date", "Date", "Deadline"], ["date"]) ?? "Due",
            waitingOn: named(["Waiting on", "Waiting for"], ["rich_text"]) ?? "Waiting on",
            parent: named(["Parent task", "Parent", "Parent item", "Project"], ["relation"]) ?? rel.first { $0.lowercased().contains("parent") } ?? "Parent task",
            blockedBy: named(["Blocked by", "Depends on"], ["relation"]) ?? "Blocked by",
            minutes: named(["Time spent (min)", "Time spent", "Minutes"], ["number"]) ?? "Time spent (min)",
            notes: named(["Notes", "Description", "Note"], ["rich_text"]) ?? "Notes",
            assignee: nil, archivedValues: archived, statusKind: statusKind)
        m.agent = named(["AI agent", "Agent", "AI"], ["select"]) ?? "AI agent"
        m.agentNote = named(["AI agent note", "Agent note", "AI note"], ["rich_text"]) ?? "AI agent note"
        m.agentPick = named(["AI pick", "Agent pick"], ["number"]) ?? "AI pick"
        m.agentWhy = named(["AI why", "Agent why"], ["rich_text"]) ?? "AI why"
        return (m, areas)
    }

    // MARK: People

    /// The people in the workspace (needs the integration's "Read user information" capability).
    static func people(_ client: NotionClient) async throws -> [Person] {
        var out: [Person] = []
        var cursor: String?
        repeat {
            let json = try await client.raw("GET", "users?page_size=100" + (cursor.map { "&start_cursor=\($0)" } ?? ""))
            out += (json["results"] as? [[String: Any]] ?? []).compactMap { u in
                guard u["type"] as? String == "person", let id = u["id"] as? String else { return nil }
                return Person(id: id, name: u["name"] as? String ?? "Unnamed")
            }
            cursor = json["has_more"] as? Bool == true ? json["next_cursor"] as? String : nil
        } while cursor != nil
        return out.sorted { $0.name < $1.name }
    }

    /// The options of every area column, in Notion's order, then fixed areas. Used to keep Config.areas current.
    static func areas(_ client: NotionClient, sources: [SourceMapping]) async -> [String]? {
        var out: [String] = []
        var anyRead = false
        for s in sources {
            if let f = s.fixedArea, s.area == nil { out.append(f); continue }
            guard let col = s.area, let json = try? await client.raw("GET", "data_sources/\(s.dataSourceID)") else { continue }
            anyRead = true
            let props = json["properties"] as? [String: [String: Any]] ?? [:]
            out += ((props[col]?["select"] as? [String: Any])?["options"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        }
        return anyRead || !out.isEmpty ? out.uniqued() : nil
    }
}

extension NotionClient {
    /// Makes a database under a page and returns its (first) data source id.
    func createDatabase(under page: String, title: String, properties: [String: Any]) async throws -> String {
        let json = try await raw("POST", "databases", [
            "parent": ["type": "page_id", "page_id": page],
            "title": [["type": "text", "text": ["content": title]]],
            "initial_data_source": ["properties": properties],
        ])
        guard let ds = (json["data_sources"] as? [[String: Any]])?.first?["id"] as? String else {
            throw NotionSetup.Problem("Notion made the \(title) database but didn't say its id.")
        }
        return ds.notionID
    }
}
