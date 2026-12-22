import Foundation

/// Every free-text input goes to the agent, which does the thinking and writes to Notion.
/// Contract: POST JSON { type, text, request_id, task_id?, area?, part_of?, team_task?, owner?, source, sent_at }
/// `type: "handoff"` with a task_id means the task is the agent's to do; Flow files captures handed to the agent in
/// Notion first and sends them as a handoff. `owner: "agent"` on a capture is the fallback when Notion failed.
/// `type: "plan"` with `task_ids` is my plan for the day, in order.
/// `type: "reflection"` with `reflection_id`: already saved in the Reflections database; the agent writes Tidy.
/// `type: "focus"` with `action` (started/stopped), `session_id` (the Focus sessions row), `minutes`, `ended`.
/// `type: "checkout"` with `day` and `action`: `added` (`session_id`: a row I added) or `confirmed` (`task_ids`: to tomorrow).
/// with header `Authorization: Bearer <secret>`. Any 2xx counts as accepted.
/// `request_id` is the same on every retry of one message, so the agent can ignore repeats.
enum AgentClient {
    enum Kind: String, Codable { case capture, note, reflection, review, handoff, plan, focus, checkout }
    struct NotConfigured: Error {}
    /// The agent didn't answer in time. It may still have received the message, so retry with the same id
    /// instead of saving a second copy to Notion.
    struct Slow: Error {}

    struct Message: Codable, Identifiable {
        var id = UUID().uuidString          // request_id
        var kind: Kind
        var text: String
        var taskID: String?
        var area: String?
        var partOf: String?
        var teamTask = false
        var owner: String? = nil
        /// Task ids in order: today's plan.
        var items: [String]? = nil
        /// The reflection's page in the Reflections database, for the agent to tidy.
        var reflectionID: String? = nil
        /// Handoff: my comment for the agent, if I wrote one.
        var comment: String? = nil
        /// Focus: started or stopped, the session's row in Focus sessions, minutes and how it ended.
        var action: String? = nil
        var sessionID: String? = nil
        var minutes: Int? = nil
        var ended: String? = nil
        /// Check-out: the plan day (yyyy-MM-dd).
        var day: String? = nil
        var created = Date()
    }

    static func send(_ m: Message) async throws {
        guard !Config.agentURL.isEmpty, let url = URL(string: Config.agentURL) else { throw NotConfigured() }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(m.id, forHTTPHeaderField: "Idempotency-Key")
        if !Config.agentSecret.isEmpty { req.setValue("Bearer \(Config.agentSecret)", forHTTPHeaderField: "Authorization") }
        var body: [String: Any] = [
            "type": m.kind.rawValue, "text": m.text, "request_id": m.id, "source": "b-organised",
            "sent_at": ISO8601DateFormatter().string(from: m.created),
        ]
        if let t = m.taskID { body["task_id"] = t }
        if let a = m.area { body["area"] = a }
        if let p = m.partOf { body["part_of"] = p }
        if m.teamTask { body["team_task"] = true }
        if let o = m.owner { body["owner"] = o }
        if let i = m.items { body["task_ids"] = i }
        if let r = m.reflectionID { body["reflection_id"] = r }
        if let c = m.comment { body["comment"] = c }
        if let a = m.action { body["action"] = a }
        if let s = m.sessionID { body["session_id"] = s }
        if let n = m.minutes { body["minutes"] = n }
        if let e = m.ended { body["ended"] = e }
        if let d = m.day { body["day"] = d }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            guard let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else {
                throw URLError(.badServerResponse)
            }
        } catch let e as URLError where e.code == .timedOut {
            throw Slow()
        }
    }
}

/// Messages the agent didn't confirm in time, kept on disk and retried with the same request id.
/// After a day without an answer they are saved raw to Notion so nothing is lost.
@MainActor
enum Outbox {
    private static let key = "agentOutbox"

    static var items: [AgentClient.Message] {
        get { (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode([AgentClient.Message].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func add(_ m: AgentClient.Message) { items = items.filter { $0.id != m.id } + [m] }
    static func remove(_ id: String) { items = items.filter { $0.id != id } }
}
