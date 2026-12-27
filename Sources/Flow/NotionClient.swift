import Foundation
import os

/// Minimal Notion REST client.
struct NotionClient {
    static let version = "2025-09-03"
    let token: String

    enum Failure: LocalizedError {
        case missingToken, http(Int, String)
        var errorDescription: String? {
            switch self {
            case .missingToken: return "Add your Notion token in Settings."
            case .http(let c, let m): return "Notion \(c): \(m)"
            }
        }
    }

    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        guard !token.isEmpty else { throw Failure.missingToken }
        var req = URLRequest(url: URL(string: "https://api.notion.com/v1/\(path)")!, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(Self.version, forHTTPHeaderField: "Notion-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw Failure.http(code, json["message"] as? String ?? "request failed")
        }
        return json
    }

    /// Plain request for callers outside this file (the Reviews database).
    func raw(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        try await call(method, path, body)
    }

    // MARK: Read

    /// Open tasks of one source, plus tasks finished in the last month (for project progress).
    func tasks(_ m: SourceMapping, me: String) async throws -> [TaskItem] {
        var mine: [[String: Any]] = []
        if let a = m.assignee { mine.append(["property": a, "people": ["contains": me]]) }
        let notDone = ([m.statusWrite[.done]].compactMap { $0 } + m.archivedValues).uniqued()
            .map { ["property": m.status, m.statusType: ["does_not_equal": $0]] as [String: Any] }
        let recent: [String: Any] = ["timestamp": "last_edited_time", "last_edited_time": ["past_month": [String: Any]()]]
        let open = try await query(m, filters: mine + notDone)
        let openIDs = Set(open.map(\.id))
        let lately = try await query(m, filters: mine + [recent]).filter { $0.isDone && !openIDs.contains($0.id) }
        return open + lately
    }

    private func query(_ m: SourceMapping, filters: [[String: Any]]) async throws -> [TaskItem] {
        var items: [TaskItem] = []
        var cursor: String? = nil
        repeat {
            var body: [String: Any] = ["page_size": 100]
            if !filters.isEmpty { body["filter"] = ["and": filters] }
            if let cursor { body["start_cursor"] = cursor }
            let json = try await call("POST", "data_sources/\(m.dataSourceID)/query", body)
            items += (json["results"] as? [[String: Any]] ?? []).compactMap { Self.parse($0, m) }
            cursor = (json["has_more"] as? Bool == true) ? json["next_cursor"] as? String : nil
        } while cursor != nil
        return items
    }

    /// Pages my tasks point at but my filters left out (someone else's blocker or project).
    /// Returns what loaded, ids that are gone or not shared (count as done), and ids that failed this time.
    func related(_ ids: Set<String>, sources: [SourceMapping]) async -> (found: [TaskItem], gone: Set<String>, failed: Set<String>) {
        var found: [TaskItem] = [], gone = Set<String>(), failed = Set<String>()
        for id in ids.prefix(60) {
            do {
                let page = try await call("GET", "pages/\(id)")
                let parent = page["parent"] as? [String: Any]
                let ds = ((parent?["data_source_id"] ?? parent?["database_id"]) as? String)?.notionID
                if page["in_trash"] as? Bool == true || page["archived"] as? Bool == true { gone.insert(id); continue }
                guard let m = sources.first(where: { $0.dataSourceID.notionID == ds }), var t = Self.parse(page, m) else {
                    gone.insert(id); continue
                }
                t.external = true
                found.append(t)
            } catch Failure.http(let code, _) where code == 404 || code == 403 {
                gone.insert(id)
            } catch {
                failed.insert(id)
            }
        }
        failed.formUnion(ids.dropFirst(60))
        return (found, gone, failed)
    }

    static func parse(_ page: [String: Any], _ m: SourceMapping) -> TaskItem? {
        guard let id = page["id"] as? String, let props = page["properties"] as? [String: Any] else { return nil }
        func prop(_ k: String) -> [String: Any]? { props[k] as? [String: Any] }
        func text(_ k: String, _ kind: String) -> String? {
            let s = (prop(k)?[kind] as? [[String: Any]] ?? []).compactMap { $0["plain_text"] as? String }.joined()
            return s.isEmpty ? nil : s
        }
        func name(_ k: String, _ kind: String) -> String? { (prop(k)?[kind] as? [String: Any])?["name"] as? String }
        func relation(_ k: String) -> [String] {
            (prop(k)?["relation"] as? [[String: Any]] ?? []).compactMap { ($0["id"] as? String)?.notionID }
        }
        let due = ((prop(m.due)?["date"] as? [String: Any])?["start"] as? String).flatMap(DateParse.notion)
        let notes = text(m.notes, "rich_text")
        let triage = notes.map { $0.hasPrefix(TaskItem.triageMarker) || $0.hasPrefix(TaskItem.oldTriageMarker) } ?? false
        return TaskItem(
            id: id.notionID, source: m.id,
            title: text(m.title, "title") ?? "Untitled",
            status: name(m.status, m.statusType).flatMap { m.statusValues[$0] } ?? .notStarted,
            area: triage ? "Inbox" : (m.fixedArea ?? m.area.flatMap { name($0, "select") } ?? "Inbox"),
            due: due,
            waitingOn: text(m.waitingOn, "rich_text"),
            parentID: relation(m.parent).first,
            blockedBy: relation(m.blockedBy),
            minutes: prop(m.minutes)?["number"] as? Double ?? 0,
            notes: notes,
            url: (page["url"] as? String).flatMap(URL.init(string:)),
            edited: (page["last_edited_time"] as? String).flatMap(DateParse.notion),
            ai: name(m.aiField, "select").flatMap(AIState.init(rawValue:)),
            aiNote: text(m.aiNoteField, "rich_text"),
            aiPick: (prop(m.aiPickField)?["number"] as? Double).map { Int($0) },
            aiWhy: text(m.aiWhyField, "rich_text"),
            waitingSince: ((prop(m.waitingSinceField)?["date"] as? [String: Any])?["start"] as? String).flatMap(DateParse.notion),
            followUpFor: relation(m.followUpField).first,
            created: (page["created_time"] as? String).flatMap(DateParse.notion))
    }

    // MARK: Write (direct, no AI)

    func setStatus(_ t: TaskItem, _ s: TaskStatus, waitingOn: String? = nil, m: SourceMapping) async throws {
        var props: [String: Any] = [m.status: [m.statusType: ["name": m.statusWrite[s] ?? ""]]]
        if let waitingOn { props[m.waitingOn] = ["rich_text": [["text": ["content": waitingOn]]]] }
        _ = try await call("PATCH", "pages/\(t.id)", ["properties": props])
    }

    /// Hand a task to the agent (Queued) or take it back (nil).
    func setAI(_ t: TaskItem, _ s: AIState?, m: SourceMapping) async throws {
        let value: Any
        if let s { value = ["name": s.rawValue] } else { value = NSNull() }
        _ = try await call("PATCH", "pages/\(t.id)", ["properties": [m.aiField: ["select": value]]])
    }

    func setMinutes(_ t: TaskItem, _ minutes: Double, m: SourceMapping) async throws {
        _ = try await call("PATCH", "pages/\(t.id)", ["properties": [m.minutes: ["number": minutes.rounded()]]])
    }

    /// Append a line to the task page body (focus log, raw notes when the agent is down).
    func appendLine(_ t: TaskItem, _ line: String) async throws {
        _ = try await call("PATCH", "blocks/\(t.id)/children", ["children": [[
            "object": "block", "type": "paragraph",
            "paragraph": ["rich_text": [["type": "text", "text": ["content": line]]]],
        ]]])
    }

    /// Creates a task page and returns its id. Assigned to me and Not started, so my own filters show it.
    /// `ai`: handed to the agent, filed as Queued so the work is on record before the agent starts.
    /// Otherwise it's the fallback capture: the notes marker puts it under Inbox until the agent or I sort it.
    @discardableResult
    func createInbox(_ text: String, area: String?, m: SourceMapping, me: String, ai: Bool = false,
                     parent: String? = nil, triage: Bool = true) async throws -> String? {
        var props: [String: Any] = [m.title: ["title": [["text": ["content": text]]]]]
        if !ai && triage { props[m.notes] = ["rich_text": [["text": ["content": TaskItem.triageMarker + ". Needs sorting."]]]] }
        if let s = m.statusWrite[.notStarted] { props[m.status] = [m.statusType: ["name": s]] }
        if let a = m.assignee, !me.isEmpty { props[a] = ["people": [["object": "user", "id": me]]] }
        if let field = m.area, let area, !area.isEmpty { props[field] = ["select": ["name": area]] }
        if ai { props[m.aiField] = ["select": ["name": AIState.queued.rawValue]] }
        if let parent { props[m.parent] = ["relation": [["id": parent]]] }
        let page = try await call("POST", "pages", [
            "parent": ["type": "data_source_id", "data_source_id": m.dataSourceID],
            "properties": props,
        ])
        return (page["id"] as? String)?.notionID
    }

    /// One page as a task, for booking focus time on a task that left the list.
    func task(_ id: String, sources: [SourceMapping]) async throws -> TaskItem? {
        let page = try await call("GET", "pages/\(id)")
        let parent = page["parent"] as? [String: Any]
        let ds = ((parent?["data_source_id"] ?? parent?["database_id"]) as? String)?.notionID
        guard let m = sources.first(where: { $0.dataSourceID.notionID == ds }) else { return nil }
        return Self.parse(page, m)
    }
}

enum DateParse {
    /// Behind a lock: unlike `DateFormatter`, `ISO8601DateFormatter` isn't documented as safe to
    /// share between threads, and pages are parsed off the main thread.
    private static let iso: OSAllocatedUnfairLock<(withFraction: ISO8601DateFormatter, withoutFraction: ISO8601DateFormatter)> = {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return OSAllocatedUnfairLock(uncheckedState: (withFraction, ISO8601DateFormatter()))
    }()

    static func notion(_ s: String) -> Date? {
        // A date without a time is ten characters, which neither date-time format can match.
        if s.utf8.count != 10,
           let d = iso.withLockUnchecked({ $0.withFraction.date(from: s) ?? $0.withoutFraction.date(from: s) }) { return d }
        return LocalFormat.formatter("yyyy-MM-dd", timeZone: .current).date(from: s)
    }
}

/// Formatters in the user's locale, built once per format and time zone: building one costs more
/// than using it, and dates are parsed per Notion page and formatted per task row.
enum LocalFormat {
    private struct Key: Hashable {
        var format: String
        var timeZone: TimeZone
    }
    private struct Cache {
        var locale: Locale
        var formatters: [Key: DateFormatter] = [:]
    }
    private static let cache = OSAllocatedUnfairLock(initialState: Cache(locale: .current))
    private static let localeChange: Void = {
        _ = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil) { _ in
            cache.withLock { $0.formatters = [:] }
        }
    }()

    /// The formatter a fresh `DateFormatter` with this `dateFormat` would be right now; a change of
    /// locale or time zone gives a new one. Shared, so never change what it returns.
    static func formatter(_ format: String, locale: Locale = .current, timeZone: TimeZone = NSTimeZone.default) -> DateFormatter {
        _ = localeChange
        return cache.withLock { c in
            if c.locale != locale { c = Cache(locale: locale) }
            let key = Key(format: format, timeZone: timeZone)
            if let f = c.formatters[key] { return f }
            let f = DateFormatter()
            f.locale = locale
            f.timeZone = timeZone
            f.dateFormat = format
            c.formatters[key] = f
            return f
        }
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] { var seen = Set<Element>(); return filter { seen.insert($0).inserted } }
}
