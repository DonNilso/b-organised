import Foundation

/// Focus sessions in a private Notion database (under Personal), so the agent can see what I'm on right now
/// and where my time goes. One row per session: created when the timer starts with End empty (that row is
/// "focusing now"), filled in when it stops. Team pages (shared databases) never get any of this.
/// focus.jsonl on this Mac stays the local cache and the Review page's source; what couldn't reach Notion
/// waits in `FocusSync.pending` and is written on the next refresh.
extension Config {
    static let defaultFocusSessionsID = ""
    /// Private Notion data source for focus sessions. Empty: sessions stay on this Mac only.
    static var focusSessionsDataSourceID: String {
        get { defaults.string(forKey: "focusSessionsDataSourceID") ?? defaultFocusSessionsID }
        set { defaults.set(newValue, forKey: "focusSessionsDataSourceID") }
    }
}

/// How a session ended: the task was done, I started another one, or I stopped the timer.
enum FocusEnd: String, Codable { case done = "Done", switched = "Switched", stopped = "Stopped" }

/// One session as written to Notion.
struct FocusRow: Codable, Equatable {
    var rowID: String?          // the Notion page, once it exists
    var taskID: String
    var title: String
    var area: String
    var url: String?
    var start: Date
    var end: Date?
    var minutes: Double?
    var pausedMinutes: Double?
    var ended: FocusEnd?
    var source = "Timer"        // Timer, Check-out or Backfill
}

extension NotionClient {
    /// Creates the row and returns its page id.
    func createFocusRow(_ ds: String, _ r: FocusRow) async throws -> String? {
        let page = try await raw("POST", "pages", [
            "parent": ["type": "data_source_id", "data_source_id": ds.trimmingCharacters(in: .whitespaces)],
            "properties": Self.focusProps(r, creating: true),
        ])
        return (page["id"] as? String)?.notionID
    }

    /// Fills in End, Minutes, Paused and Ended on a row made at the start.
    func finishFocusRow(_ r: FocusRow) async throws {
        guard let id = r.rowID else { return }
        _ = try await raw("PATCH", "pages/\(id)", ["properties": Self.focusProps(r, creating: false)])
    }

    /// A start that turned out shorter than a minute leaves no row behind.
    func trashPage(_ id: String) async throws {
        _ = try await raw("PATCH", "pages/\(id)", ["in_trash": true])
    }

    static func focusProps(_ r: FocusRow, creating: Bool) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        var p: [String: Any] = [:]
        if creating {
            p["Session"] = ["title": [["text": ["content": String(r.title.prefix(200))]]]]
            p["Task ID"] = ["rich_text": [["text": ["content": r.taskID]]]]
            p["Start"] = ["date": ["start": iso.string(from: r.start)]]
            p["Source"] = ["select": ["name": r.source]]
            p["Area"] = ["select": ["name": Config.areas.contains(r.area) ? r.area : "Other"]]
            if let u = r.url { p["Task"] = ["url": u] }
        }
        if let e = r.end { p["End"] = ["date": ["start": iso.string(from: e)]] }
        if let m = r.minutes { p["Minutes"] = ["number": Int(m.rounded())] }
        if let m = r.pausedMinutes { p["Paused (min)"] = ["number": Int(m.rounded())] }
        if let e = r.ended { p["Ended"] = ["select": ["name": e.rawValue]] }
        return p
    }
}

/// Rows that didn't reach Notion yet (offline, Notion down), and the one-time copy of the old log.
@MainActor
enum FocusSync {
    private static let key = "focusPending"
    private static var flushing = false

    static var pending: [FocusRow] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder.iso.decode([FocusRow].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder.iso.encode(newValue), forKey: key) }
    }

    /// Writes a finished session: fills in its row, or makes a whole one if the start never got one.
    /// Kept for later if Notion can't be reached.
    static func write(_ r: FocusRow, client: NotionClient) async {
        let ds = Config.focusSessionsDataSourceID
        guard !ds.isEmpty else { return }
        do {
            if r.rowID != nil { try await client.finishFocusRow(r) }
            else { _ = try await client.createFocusRow(ds, r) }
        } catch {
            pending = pending + [r]
        }
    }

    /// Called on every refresh: retry what's pending, then copy the old focus log once.
    static func flush(client: NotionClient) async {
        let ds = Config.focusSessionsDataSourceID
        guard !ds.isEmpty, !flushing else { return }
        flushing = true
        defer { flushing = false }
        for r in pending {
            do {
                if r.rowID != nil { try await client.finishFocusRow(r) }
                else { _ = try await client.createFocusRow(ds, r) }
                pending = pending.filter { $0 != r }
            } catch { return }
        }
        await backfill(ds, client: client)
    }

    /// The task's Notion link: the one loaded with the task, or built from its id.
    static func pageURL(_ id: String) -> String? {
        TaskStore.shared.task(id)?.url?.absoluteString ?? (id.isEmpty ? nil : "https://www.notion.so/\(id.notionID)")
    }

    /// Copies focus.jsonl entries from before this version into Notion, once. Start = end minus minutes.
    /// The cutoff is fixed on first run, so sessions logged since (which got their own row) aren't copied.
    private static func backfill(_ ds: String, client: NotionClient) async {
        let d = UserDefaults.standard
        if d.object(forKey: "focusBackfillCutoff") == nil { d.set(Date(), forKey: "focusBackfillCutoff") }
        guard let cutoff = d.object(forKey: "focusBackfillCutoff") as? Date else { return }
        let old = FocusLog.all.filter { $0.end <= cutoff }
        var done = d.integer(forKey: "focusBackfillDone")
        while done < old.count {
            let e = old[done]
            let r = FocusRow(rowID: nil, taskID: e.taskID, title: e.title, area: e.area,
                             url: pageURL(e.taskID), start: e.end.addingTimeInterval(-e.minutes * 60), end: e.end,
                             minutes: e.minutes, pausedMinutes: nil, ended: nil, source: "Backfill")
            do { _ = try await client.createFocusRow(ds, r) } catch { return }
            done += 1
            d.set(done, forKey: "focusBackfillDone")
            try? await Task.sleep(for: .milliseconds(350))   // Notion allows about 3 requests a second
        }
    }
}
