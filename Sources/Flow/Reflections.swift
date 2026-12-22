import Foundation

/// Reflections written when a task is done. Flow saves them to a private Notion "Reflections" database
/// first (Raw = what I typed, never overwritten), then tells the agent, which writes a tidier version into
/// Tidy on the same page. Nothing depends on the agent being up, and nothing lands on team pages.
extension Config {
    static let defaultReflectionsID = ""
    /// Private Notion data source for reflections. Empty: reflections go to the agent directly (old way).
    static var reflectionsDataSourceID: String {
        get { defaults.string(forKey: "reflectionsDataSourceID") ?? defaultReflectionsID }
        set { defaults.set(newValue, forKey: "reflectionsDataSourceID") }
    }
}

extension NotionClient {
    /// One reflection page: title = the task, Raw, Task (page link), Area, Date. Returns the page id.
    func createReflection(_ dataSourceID: String, text: String, task: TaskItem) async throws -> String? {
        var props: [String: Any] = [
            "Reflection": ["title": [["text": ["content": String(task.title.prefix(200))]]]],
            "Raw": ["rich_text": Self.chunks(text)],
            "Date": ["date": ["start": ISO8601DateFormatter().string(from: Date())]],
        ]
        if let url = task.url { props["Task"] = ["url": url.absoluteString] }
        if Config.areas.contains(task.area) { props["Area"] = ["select": ["name": task.area]] }
        let page = try await raw("POST", "pages", [
            "parent": ["type": "data_source_id", "data_source_id": dataSourceID.trimmingCharacters(in: .whitespaces)],
            "properties": props,
        ])
        return (page["id"] as? String)?.notionID
    }

    /// Notion caps one text run at 2000 characters.
    static func chunks(_ s: String) -> [[String: Any]] {
        var out: [[String: Any]] = []
        var rest = Substring(s)
        while !rest.isEmpty {
            out.append(["type": "text", "text": ["content": String(rest.prefix(1900))]])
            rest = rest.dropFirst(1900)
        }
        return out
    }
}
