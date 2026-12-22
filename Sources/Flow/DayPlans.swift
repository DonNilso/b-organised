import Foundation

/// The private Notion "Day plans" database: one row per day (title yyyy-MM-dd, Date, Tasks = one page id or
/// link per line in order, Set by Me/Agent). Flow writes it on "Start the day"; the agent writes it when
/// I ask it to set the plan. See TaskStore.syncPlan.
enum DayPlans {
    struct Row {
        var page: String
        var ids: [String]
        /// The agent's evening words on the day (I may edit them in Notion), and whether I confirmed it.
        var howItWent: String? = nil
        var confirmed = false
    }

    /// Page ids from text: one per line, as a bare id (with or without dashes) or a Notion link.
    static func ids(_ text: String) -> [String] {
        // A link's slug can end in hex letters ("Cafe-<id>"), so take the last 32 of the last long hex run.
        let hex = try! NSRegularExpression(pattern: "[0-9a-f]{32,}")
        var seen = Set<String>()
        return text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let s = line.replacingOccurrences(of: "-", with: "").lowercased()
            let ms = hex.matches(in: s, range: NSRange(s.startIndex..., in: s))
            guard let m = ms.last, let r = Range(m.range, in: s) else { return nil }
            return String(s[r].suffix(32))
        }
        .filter { seen.insert($0).inserted }
    }
}

extension Config {
    static let defaultPlansID = ""
    /// Private Notion data source for day plans. Empty: the plan stays on this Mac only.
    static var plansDataSourceID: String {
        get { defaults.string(forKey: "plansDataSourceID") ?? defaultPlansID }
        set { defaults.set(newValue, forKey: "plansDataSourceID") }
    }
}

extension NotionClient {
    /// The newest row for a day, if there is one.
    func dayPlan(_ dataSourceID: String, day: String) async throws -> DayPlans.Row? {
        let json = try await raw("POST", "data_sources/\(dataSourceID.trimmingCharacters(in: .whitespaces))/query", [
            "page_size": 1,
            "filter": ["property": "Day", "title": ["equals": day]],
            "sorts": [["timestamp": "last_edited_time", "direction": "descending"]],
        ])
        guard let page = (json["results"] as? [[String: Any]])?.first, let id = page["id"] as? String else { return nil }
        let props = page["properties"] as? [String: Any]
        let parts = (props?["Tasks"] as? [String: Any])?["rich_text"] as? [[String: Any]] ?? []
        let text = parts.compactMap { $0["plain_text"] as? String }.joined()
        let how = ((props?["How it went"] as? [String: Any])?["rich_text"] as? [[String: Any]] ?? [])
            .compactMap { $0["plain_text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let confirmed = (props?["Confirmed"] as? [String: Any])?["checkbox"] as? Bool ?? false
        return DayPlans.Row(page: id.notionID, ids: DayPlans.ids(text), howItWent: how.isEmpty ? nil : how,
                            confirmed: confirmed)
    }

    /// Write my plan for a day: updates the row if there is one, else adds it.
    func saveDayPlan(_ dataSourceID: String, day: String, ids: [String], page: String?) async throws {
        var props: [String: Any] = [
            "Tasks": ["rich_text": Self.chunks(ids.joined(separator: "\n"))],
            "Set by": ["select": ["name": "Me"]],
        ]
        if let page {
            _ = try await raw("PATCH", "pages/\(page)", ["properties": props])
        } else {
            props["Day"] = ["title": [["text": ["content": day]]]]
            props["Date"] = ["date": ["start": day]]
            _ = try await raw("POST", "pages", [
                "parent": ["type": "data_source_id", "data_source_id": dataSourceID.trimmingCharacters(in: .whitespaces)],
                "properties": props,
            ])
        }
    }
}
