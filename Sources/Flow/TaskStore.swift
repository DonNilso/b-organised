import Foundation
import SwiftUI

/// The running focus session. Persisted so a restart does not lose it.
struct FocusSession: Codable, Equatable {
    var taskID: String
    var title: String
    var startedAt: Date
    var pausedSeconds: Double = 0     // time banked before the last resume
    var paused: Bool = false
    var awaySince: Date? = nil        // set when sleep or lock paused it
    var awayGap: Double? = nil        // time away, offered to add back on return
    var rowID: String? = nil          // its row in the private Focus sessions database
    var began: Date? = nil            // when it started (startedAt moves on every resume)
    var area: String? = nil

    func elapsed(_ now: Date = Date()) -> Double {
        paused ? pausedSeconds : pausedSeconds + now.timeIntervalSince(startedAt)
    }
}

@MainActor
final class TaskStore: ObservableObject {
    static let shared = TaskStore()

    @Published private(set) var tasks: [TaskItem] = []
    @Published private(set) var graph = TaskGraph([])
    @Published var error: String?
    @Published var loading = false
    @Published var lastRefresh: Date?
    @Published var focus: FocusSession? {
        didSet {
            saveFocus()
            // Websites are blocked while a session runs (Settings → Blocked websites).
            if (oldValue == nil) != (focus == nil) { SiteBlock.apply() }
        }
    }
    @Published var dark: Bool = Config.darkMode { didSet { Config.darkMode = dark } }
    /// Area colours picked in the app; views redraw when one changes.
    @Published var areaColors: [String: AreaColor] = AreaColor.picked { didSet { AreaColor.save(areaColors) } }

    func setColor(_ c: AreaColor, for area: String) { areaColors[area] = c }
    /// The agent wrote a review that hasn't been opened yet (dot on Review in the sidebar).
    @Published var newReview = false
    /// The day's plan from the morning check-in (or an older one, until the next check-in).
    @Published var plan: DayPlan? = DayPlan.saved { didSet { DayPlan.saved = plan } }

    private var sources: [SourceMapping] { Config.sources }
    var client: NotionClient { NotionClient(token: Config.notionToken) }
    /// The line at the bottom after a quick edit ("Due → Fri"), with ⌘Z undo while it shows.
    @Published var toast: EditToast?
    /// Open-too-long tasks hidden until a date (Snooze, a week).
    @Published var snoozed: [String: Date] = TaskStore.loadSnoozed() { didSet { TaskStore.saveSnoozed(snoozed) } }
    /// Changes made in Flow, newest last, so ⌘Z can put them back (and ⌘⇧Z redo them).
    var undoStack: [QuickEdit.Undo] = []
    var redoStack: [QuickEdit.Undo] = []

    init() {
        if let d = UserDefaults.standard.data(forKey: "focus") {
            focus = try? JSONDecoder().decode(FocusSession.self, from: d)
        }
        // The last copy from Notion, with changes not yet written on top: tasks show at once, also offline.
        if let c = TaskCache.load() {
            bySource = c.bySource
            related = c.related
            let mine = c.bySource.values.flatMap { $0 }
            let ids = Set(mine.map(\.id))
            var all = mine + c.related.values.filter { !ids.contains($0.id) }
            remote = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            EditQueue.overlay(&all)
            tasks = all
            graph = TaskGraph(all)
            lastRefresh = c.saved
        }
    }

    private func saveFocus() {
        UserDefaults.standard.set(focus.flatMap { try? JSONEncoder().encode($0) }, forKey: "focus")
    }

    func mapping(_ t: TaskItem) -> SourceMapping? { sources.first { $0.id == t.source } }
    func task(_ id: String?) -> TaskItem? { id.flatMap { graph.all[$0] } }

    var areas: [String] {
        let present = Set(tasks.filter { !$0.isDone }.map(\.area))
        return Config.areas.filter(present.contains) + present.subtracting(Config.areas).sorted()
    }

    func lane(_ l: Lane, area: String? = nil) -> [TaskItem] {
        graph.items(in: l).filter { area == nil || $0.area == area }
    }

    var nowCount: Int { graph.items(in: .now).count }

    // MARK: Refresh

    /// Last good copy of each database, so one failing keeps the other's tasks and the old copy of its own.
    private var bySource: [String: [TaskItem]] = [:]
    /// Pages outside my filters that my tasks point at (blockers, projects), and ids found to be gone.
    private var related: [String: TaskItem] = [:]
    private var gone: Set<String> = []
    private var unresolved: Set<String> = []
    private var relatedChecked = Date.distantPast
    /// The backend's own copy of each task, before my queued changes: what conflicts are checked against.
    private var remote: [String: TaskItem] = [:]
    private var pushing = false
    private var refreshing = false
    private var again = false

    /// One refresh at a time; a request during one runs once more right after, so the newest data wins.
    func refresh() async {
        if refreshing { again = true; return }
        refreshing = true; loading = true
        defer { refreshing = false; loading = false }
        await flushOutbox()
        Task { await FocusSync.flush(client: client) }
        repeat {
            again = false
            await load()
        } while again
        await pushEdits()
        await checkReviews()
        await syncPlan()
        await refreshAreas()
    }

    /// Areas come from Notion (the area column's options); read again at most every few hours.
    private var areasChecked = Date.distantPast
    private func refreshAreas() async {
        guard !sources.isEmpty, Config.areas.isEmpty || Date().timeIntervalSince(areasChecked) > 4 * 3600 else { return }
        areasChecked = Date()
        if let a = await NotionSetup.areas(client, sources: sources), a != Config.areas { Config.areas = a }
    }

    /// Today's plan lives in the private Day plans database too, so the agent can set it when I ask it to.
    /// A change there that this Mac hasn't seen wins; a change made here is written there.
    private func syncPlan() async {
        let ds = Config.plansDataSourceID
        guard !ds.isEmpty else { return }
        let day = DayPlan.key()
        let local = plan?.day == day ? plan : nil
        let remote: DayPlans.Row?
        do { remote = try await client.dayPlan(ds, day: day) } catch { return }
        if let remote, remote.ids != local?.synced {
            plan = DayPlan(day: day, ids: remote.ids, synced: remote.ids)
        } else if let local, local.ids != local.synced {
            do {
                try await client.saveDayPlan(ds, day: day, ids: local.ids, page: remote?.page)
                if plan?.day == day { plan?.synced = local.ids }
            } catch {}
        }
    }

    /// Only the newest review's id is needed for the dot; the page loads the rest itself.
    private func checkReviews() async {
        let ds = Config.reviewsDataSourceID
        guard !ds.isEmpty, let latest = try? await client.reviews(ds, limit: 1).first else { return }
        newReview = latest.id != Config.lastSeenReview
    }

    private func load() async {
        var problems: [String] = []
        let sources = sources
        for (m, result) in zip(sources, await client.tasks(sources, me: Config.myUserID)) {
            switch result {
            case .success(let tasks): bySource[m.id] = tasks
            case .failure(let error):
                problems.append("\(m.name): \(error.localizedDescription)" + (bySource[m.id] == nil ? "" : " (showing the last copy)"))
            }
        }
        bySource = bySource.filter { k, _ in sources.contains { $0.id == k } }
        let mine = bySource.values.flatMap { $0 }
        let mineIDs = Set(mine.map(\.id))

        // Blockers and projects assigned to someone else are filtered out above. Look them up,
        // so they keep blocking (and group my steps) instead of silently counting as done.
        let wanted = Set(mine.flatMap { $0.blockedBy + [$0.parentID].compactMap { $0 } }).subtracting(mineIDs)
        let missing = wanted.subtracting(related.keys).subtracting(gone)
        var failed = Set<String>()
        // Re-check the known ones every few minutes too: a teammate may have finished theirs.
        let recheck = Date().timeIntervalSince(relatedChecked) > 300 ? Set(related.keys.filter(wanted.contains)) : []
        if !missing.isEmpty || !recheck.isEmpty {
            if !recheck.isEmpty { relatedChecked = Date() }
            let r = await client.related(missing.union(recheck), sources: sources)
            for t in r.found { related[t.id] = t }
            gone.formUnion(r.gone)
            for id in r.gone { related[id] = nil }
            failed = r.failed
        }
        related = related.filter { wanted.contains($0.key) }
        var all = mine + related.values.filter { !mineIDs.contains($0.id) }
        remote = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        TaskCache.save(.init(bySource: bySource, related: related, saved: Date()))
        // Changes made here that Notion doesn't have yet (offline) stay on top until they're written.
        EditQueue.overlay(&all)
        // Notion's lists can lag a few seconds behind a write. Changes made here win for a short while,
        // so a refresh right after Done or ⌘Z doesn't flash the old state back.
        let now = Date()
        localChanges.removeAll { $0.until < now }
        for c in localChanges {
            if let i = all.firstIndex(where: { $0.id == c.id }) { c.change(&all[i]) }
        }
        tasks = all
        unresolved = failed.subtracting(related.keys)
        graph = TaskGraph(all, unresolved: unresolved)
        error = problems.isEmpty ? nil : problems.joined(separator: "\n")
        lastRefresh = Date()
    }

    /// A change made here, kept on top of what Notion returns for 30 seconds.
    private struct LocalChange { let id: String; let until: Date; let change: (inout TaskItem) -> Void }
    private var localChanges: [LocalChange] = []

    func apply(_ id: String, _ change: @escaping (inout TaskItem) -> Void) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        localChanges.append(LocalChange(id: id, until: Date().addingTimeInterval(30), change: change))
        withAnimation(.easeOut(duration: 0.2)) {
            change(&tasks[i])
            graph = TaskGraph(tasks, unresolved: unresolved)
        }
    }

    // MARK: Changes (shown at once, queued, written to Notion when it can be reached)

    /// Shows the changes right away, queues them on disk and writes them now if Notion can be reached.
    func change(_ t: TaskItem, _ changes: [FieldChange]) async {
        guard !changes.isEmpty else { return }
        for c in changes { EditQueue.add(c, task: t, remote: remote[t.id]) }
        if let i = tasks.firstIndex(where: { $0.id == t.id }) {
            withAnimation(.easeOut(duration: 0.2)) {
                for c in changes { c.apply(to: &tasks[i]) }
                graph = TaskGraph(tasks, unresolved: unresolved)
            }
        }
        await pushEdits()
    }

    /// Writes queued changes in order. Already in Notion: dropped. Changed in Notion after my edit: theirs
    /// wins. Can't reach Notion: stop and try again on the next refresh. Refused for good: dropped and said.
    func pushEdits() async {
        guard !pushing else { return }
        pushing = true
        defer { pushing = false }
        var lostToNewer: [String] = []
        for e in EditQueue.items {
            guard let m = sources.first(where: { $0.id == e.source }),
                  let t = task(e.taskID) ?? remote[e.taskID] else { EditQueue.remove(e.id); continue }
            switch e.check(against: remote[e.taskID]) {
            case .alreadyThere:
                EditQueue.remove(e.id)
            case .theirsIsNewer:
                EditQueue.remove(e.id)
                lostToNewer.append(t.title)
                if let r = remote[e.taskID], let i = tasks.firstIndex(where: { $0.id == e.taskID }), let cur = e.change.current(in: r) {
                    cur.apply(to: &tasks[i])
                }
            case .write:
                do {
                    try await client.write(e.change, to: t, m: m)
                    EditQueue.remove(e.id)
                    // Notion's lists can lag behind a write: keep showing it for a moment.
                    let c = e.change
                    localChanges.append(LocalChange(id: e.taskID, until: Date().addingTimeInterval(30)) { c.apply(to: &$0) })
                } catch let e2 where NotionClient.isPermanent(e2) {
                    EditQueue.remove(e.id)
                    self.error = "Couldn't save a change to \(t.title): \(e2.localizedDescription)"
                } catch {
                    if !EditQueue.items.isEmpty { say("Saved here. It syncs with Notion when you're back online.", undo: false) }
                    graph = TaskGraph(tasks, unresolved: unresolved)
                    return
                }
            }
        }
        if !lostToNewer.isEmpty {
            say("Kept the newer change from Notion: " + lostToNewer.joined(separator: ", "), undo: false)
        }
        graph = TaskGraph(tasks, unresolved: unresolved)
    }

    // MARK: Status

    func setStatus(_ t: TaskItem, _ s: TaskStatus, waitingOn: String? = nil) async {
        guard let m = mapping(t) else { return }
        // Waiting since: set when a wait starts (kept if it was already waiting), cleared when it ends.
        let wasWaiting = t.status == .waiting
        let since: Date? = s == .waiting ? ((wasWaiting ? t.waitingSince : nil) ?? Date()) : nil
        let sinceChanged = s == .waiting ? (!wasWaiting || t.waitingSince == nil) : (wasWaiting || t.waitingSince != nil)
        Aging.touch(t.id)
        _ = m
        var changes: [FieldChange] = [.status(s)]
        if let waitingOn { changes.append(.waitingOn(waitingOn)) }
        if sinceChanged { changes.append(.waitingSince(since)) }
        await change(t, changes)
        await refresh()
    }

    // MARK: Focus

    func start(_ t: TaskItem) async {
        if let f = focus, f.taskID != t.id { await stop(.switched) }
        if focus == nil {
            let now = Date()
            focus = FocusSession(taskID: t.id, title: t.title, startedAt: now, began: now, area: t.area)
            Task { await openRow(t, began: now) }
        }
        if t.status == .notStarted { await setStatus(t, .inProgress) }
    }

    /// The "focusing now" row (End empty) in the private Focus sessions database, then the agent is told.
    /// If the session already ended before Notion answered, its row is made at the end instead: drop this one.
    private func openRow(_ t: TaskItem, began: Date) async {
        var rowID: String?
        let ds = Config.focusSessionsDataSourceID
        if !ds.isEmpty {
            let r = FocusRow(rowID: nil, taskID: t.id, title: t.title, area: t.area,
                             url: t.url?.absoluteString ?? FocusSync.pageURL(t.id), start: began)
            rowID = try? await client.createFocusRow(ds, r)
        }
        guard focus?.began == began else {
            if let rowID { try? await client.trashPage(rowID) }
            return
        }
        focus?.rowID = rowID
        if let f = focus { tellAgent("started", f) }
    }

    /// Webhook `type: "focus"`, `action: started|stopped`. Fire and forget: the database is the record.
    private func tellAgent(_ action: String, _ f: FocusSession, minutes: Double? = nil, ended: FocusEnd? = nil) {
        let mins = minutes.map { Int($0.rounded()) }
        let text = action == "started" ? "Started focusing on \(f.title)"
            : "Stopped focusing on \(f.title)" + (mins.map { " after \($0) min" } ?? "")
        var m = AgentClient.Message(kind: .focus, text: text, taskID: f.taskID, area: f.area,
                                      teamTask: task(f.taskID).map { isTeam($0) } ?? false)
        m.action = action; m.sessionID = f.rowID; m.minutes = mins; m.ended = ended?.rawValue
        Task { try? await AgentClient.send(m) }
    }

    func togglePause() {
        guard var f = focus else { return }
        if f.paused { f.startedAt = Date(); f.paused = false; f.awaySince = nil }
        else { f.pausedSeconds = f.elapsed(); f.paused = true }
        focus = f
    }

    /// Ends the session and books the minutes on the task, even if it left the list meanwhile.
    /// `how`: Done (task finished), Switched (another task started) or Stopped, for the Focus sessions row.
    func stop(_ how: FocusEnd = .stopped) async {
        guard let f = focus else { return }
        focus = nil
        let now = Date()
        let mins = f.elapsed(now) / 60
        guard mins >= 1 else {
            // Under a minute: no booking, and no row left saying I'm still on it.
            if let id = f.rowID { try? await client.trashPage(id); tellAgent("stopped", f, minutes: 0, ended: how) }
            return
        }
        var t = task(f.taskID)
        if t == nil { t = try? await client.task(f.taskID, sources: sources) }
        Aging.touch(f.taskID)
        let area = t?.area ?? f.area ?? "Other"
        FocusLog.add(FocusEntry(end: now, minutes: mins, area: area, taskID: f.taskID, title: f.title))
        let paused = f.began.map { max(0, now.timeIntervalSince($0) / 60 - mins) }
        let start = f.began ?? now.addingTimeInterval(-mins * 60)
        let row = FocusRow(rowID: f.rowID, taskID: f.taskID, title: f.title, area: area,
                           url: t?.url?.absoluteString ?? FocusSync.pageURL(f.taskID), start: start, end: now,
                           minutes: mins, pausedMinutes: paused, ended: how)
        Task { await FocusSync.write(row, client: client) }
        tellAgent("stopped", f, minutes: mins, ended: how)
        guard let t, let m = mapping(t) else { self.error = "Couldn't book \(Int(mins.rounded())) min on \(f.title)"; return }
        _ = m
        let total = t.minutes + mins
        let line = "Focus \(DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .short)): \(Int(mins.rounded())) min"
        // Team pages (shared databases) get only the minutes; the log stays private on this Mac.
        if isTeam(t) { Journal.add(kind: "focus", task: t, text: line) }
        await change(t, isTeam(t) ? [.minutes(total)] : [.minutes(total), .line(line)])
    }

    /// Tasks in a shared database (the one filtered by assignee) are visible to the team.
    func isTeam(_ t: TaskItem) -> Bool { mapping(t)?.assignee != nil }

    // MARK: Away (sleep, lock)

    /// Called when the Mac sleeps or the screen locks: the timer stops counting.
    func away() {
        guard var f = focus, !f.paused else { return }
        f.pausedSeconds = f.elapsed(); f.paused = true
        f.awaySince = Date()
        focus = f
    }

    /// Back at the Mac: resume, and offer to add the time away (for a call away from the desk).
    func back() {
        guard var f = focus, let since = f.awaySince else { return }
        f.awaySince = nil
        let gap = Date().timeIntervalSince(since)
        f.awayGap = gap >= 120 ? gap : nil
        f.paused = false; f.startedAt = Date()
        focus = f
    }

    func countAway() {
        guard var f = focus, let gap = f.awayGap else { return }
        f.pausedSeconds += gap; f.awayGap = nil
        focus = f
    }

    func dropAway() { focus?.awayGap = nil }

    func done(_ t: TaskItem) async {
        record(t, .status, "Marked done")
        say("Done: \(t.title)")
        if focus?.taskID == t.id { await stop(.done) }
        await setStatus(t, .done)
    }

    // MARK: AI input (the agent; raw fallback to Notion)

    enum SendResult { case agent, queued, savedRaw, savedNotion, failed(String) }

    /// `ai`: the agent does the task itself instead of filing it for me. Flow files it in Notion first
    /// (the agent = Queued) and hands the agent that page, so the work is on record and its progress shows here.
    func capture(_ text: String, area: String?, partOf: TaskItem?, ai: Bool = false) async -> SendResult {
        if ai, let filed = await fileForAgent(text, area: area, partOf: partOf) {
            await refresh()
            return await deliver(AgentClient.Message(kind: .handoff, text: text, taskID: filed.id, area: area,
                                                       partOf: partOf?.id, teamTask: filed.team, owner: "agent"))
        }
        // No agent set up: file it in Notion as a normal task.
        if !Config.hasAgent {
            guard let s = partOf.flatMap({ mapping($0) }) ?? Config.source(forArea: area) else {
                return .failed("Set up Notion in Settings first")
            }
            let a = s.area != nil && Config.areas.contains(area ?? "") ? area : nil
            do {
                try await client.createInbox(text, area: a, m: s, me: Config.myUserID, parent: partOf?.id, triage: false)
                await refresh()
                return .savedNotion
            } catch { return .failed(error.localizedDescription) }
        }
        // Notion unreachable: the agent creates the task itself (its instructions say so).
        return await deliver(AgentClient.Message(kind: .capture, text: text, area: area, partOf: partOf?.id,
                                                   owner: ai ? "agent" : nil))
    }

    /// The Notion page for a task handed to the agent on capture: under its project if it has one,
    /// else the database for its area (Config.source).
    private func fileForAgent(_ text: String, area: String?, partOf: TaskItem?) async -> (id: String, team: Bool)? {
        guard let s = partOf.flatMap({ mapping($0) }) ?? Config.source(forArea: area) else { return nil }
        let a = s.area != nil && Config.areas.contains(area ?? "") ? area : nil
        do {
            guard let id = try await client.createInbox(text, area: a, m: s, me: Config.myUserID, ai: true,
                                                        parent: partOf?.id) else { return nil }
            return (id: id, team: s.assignee != nil)
        } catch { return nil }
    }

    /// A task added on Today: filed in Notion here (Todos, marked for sorting like a capture the agent
    /// couldn't take) so it has an id to go into today's plan; then the plan is saved and the agent gets it
    /// as usual. Without Notion it goes to the agent as a plain capture (not in the plan).
    func addForToday(_ text: String) async -> SendResult {
        guard let s = Config.source(forArea: nil),
              let id = try? await client.createInbox(text, area: nil, m: s, me: Config.myUserID, triage: Config.hasAgent)
        else { return await capture(text, area: nil, partOf: nil) }
        await refresh()
        startDay((todayPlan ?? []) + [id])
        return .savedNotion
    }

    // MARK: Day plan

    /// Today's plan, or nil before the check-in.
    var todayPlan: [String]? { plan?.day == DayPlan.key() ? plan?.ids : nil }

    /// Tasks and projects in today's plan that are still open.
    var planLeft: Int { (todayPlan ?? []).compactMap { task($0) }.filter { !$0.isDone }.count }

    /// The agent's picks count only if it wrote them since this morning's cut-off.
    func freshPick(_ t: TaskItem) -> Bool { t.aiPick != nil && (t.edited ?? .distantPast) >= DayPlan.dayStart() }

    /// The first plan the check-in shows: the agent's picks in its order. Without them, what's left from
    /// the last plan, what the agent needs me for, and what's due by tomorrow.
    /// What I sent on to today at last night's check-out comes first either way.
    func firstPicks() -> [String] {
        let open = tasks.filter { !$0.isDone && !$0.external }
        let carried = CarryOver.forToday.filter { id in task(id).map { !$0.isDone } ?? false }
        let picked = open.filter(freshPick).sorted { ($0.aiPick ?? 0) < ($1.aiPick ?? 0) }.map(\.id)
        var seen = Set<String>()
        if !picked.isEmpty { return (carried + picked).filter { seen.insert($0).inserted } }
        let left = (plan?.ids ?? []).filter { id in task(id).map { !$0.isDone } ?? false }
        let tomorrow = Calendar.current.startOfDay(for: Date()).addingTimeInterval(2 * 86_400)
        let urgent = graph.items(in: .now).filter { $0.ai == .needsYou || ($0.due.map { $0 < tomorrow } ?? false) }.map(\.id)
        return Array((carried + left + urgent).filter { seen.insert($0).inserted }.prefix(max(5, carried.count)))
    }

    /// Save the plan (here and in the Day plans database) and tell the agent what I'm on today.
    func startDay(_ ids: [String]) {
        let day = DayPlan.key()
        plan = DayPlan(day: day, ids: ids, synced: plan?.day == day ? plan?.synced : nil)
        Task { await syncPlan() }
        guard !ids.isEmpty else { return }
        let titles = ids.compactMap { task($0)?.title }.enumerated().map { "\($0.offset + 1). \($0.element)" }
        let m = AgentClient.Message(kind: .plan, text: titles.joined(separator: "\n"), items: ids)
        Task { _ = await deliver(m) }
    }

    // MARK: the agent as a teammate

    /// Hand an existing task to the agent: marked Queued in Notion right away (so it shows even if
    /// The agent is down and picks it up later), then the agent is told.
    /// `comment`: what I want the agent to know. It goes in the message (text and `comment`) and, on my
    /// own tasks, on the page as "Comment for the agent: …" so it's there if the agent is down. Team pages
    /// (shared databases) are left alone: the comment stays in the private journal on this Mac instead.
    func handOff(_ t: TaskItem, comment: String? = nil) async -> SendResult {
        guard let m = mapping(t) else { return .failed("Unknown database") }
        record(t, .ai, "Handed to the AI agent")
        if focus?.taskID == t.id { await stop() }
        _ = m
        var changes: [FieldChange] = [.ai(AIState.queued.rawValue)]
        if let comment {
            if isTeam(t) { Journal.add(kind: "comment for agent", task: t, text: comment) }
            else { changes.append(.line("Comment for the AI agent: \(comment)")) }
        }
        await change(t, changes)
        return await deliver(AgentClient.Message(kind: .handoff,
                                                   text: t.title + (comment.map { "\n\nComment: " + $0 } ?? ""),
                                                   taskID: t.id, area: t.area, teamTask: isTeam(t), owner: "agent",
                                                   comment: comment))
    }

    /// Take a task back from the agent.
    func takeBack(_ t: TaskItem) async {
        guard let m = mapping(t) else { return }
        record(t, .ai, "Taken back from the AI agent")
        _ = m
        await change(t, [.ai(nil)])
        await refresh()
    }

    var aiNeedsYou: [TaskItem] { tasks.filter { $0.ai == .needsYou && !$0.isDone && !$0.external }.sorted(by: TaskGraph.order) }
    var aiOnIt: [TaskItem] { tasks.filter { $0.aiBusy && !$0.external }.sorted(by: TaskGraph.order) }
    func aiDone(in r: Range<Date>) -> [TaskItem] {
        tasks.filter { $0.ai == .done && $0.isDone && ($0.edited.map(r.contains) ?? false) }
            .sorted { ($0.edited ?? .distantPast) > ($1.edited ?? .distantPast) }
    }

    /// Reflection when a task is done: saved to the private Reflections database first, then the agent is
    /// told so it can tidy it on that page. Without the database (or if Notion fails) it goes to the agent
    /// as before, with the task page or the journal on this Mac as the fallback.
    func reflect(_ t: TaskItem, _ text: String) async -> SendResult {
        let ds = Config.reflectionsDataSourceID
        guard !ds.isEmpty, let id = try? await client.createReflection(ds, text: text, task: t) else {
            return await note(t, text, kind: .reflection)
        }
        let m = AgentClient.Message(kind: .reflection, text: text, taskID: t.id, area: t.area,
                                      teamTask: isTeam(t), reflectionID: id)
        switch await deliver(m) {
        case .agent: return .agent
        default: return .savedNotion
        }
    }

    /// Progress note or reflection on a task.
    func note(_ t: TaskItem, _ text: String, kind: AgentClient.Kind) async -> SendResult {
        Aging.touch(t.id)
        return await deliver(AgentClient.Message(kind: kind, text: text, taskID: t.id, area: t.area, teamTask: isTeam(t)))
    }

    /// Send to the agent. Slow: keep it and retry with the same id (no duplicate in Notion).
    /// Unreachable: save it raw to Notion straight away.
    private func deliver(_ m: AgentClient.Message) async -> SendResult {
        do {
            try await AgentClient.send(m)
            scheduleRefresh()
            return .agent
        } catch is AgentClient.Slow {
            Outbox.add(m)
            return .queued
        } catch {
            if await saveRaw(m) { return .savedRaw }
            Outbox.add(m)
            return .queued
        }
    }

    /// Writes a message to Notion without the agent. Captures become an Inbox task; notes go on the task,
    /// or for team tasks into the private journal on this Mac.
    private func saveRaw(_ m: AgentClient.Message) async -> Bool {
        if m.kind == .capture {
            guard let s = Config.source(forArea: m.area) else { return false }
            let area = s.area != nil && Config.areas.contains(m.area ?? "") ? m.area : nil
            do {
                try await client.createInbox(m.text, area: area, m: s, me: Config.myUserID, ai: m.owner == "agent")
                await refresh(); return true
            } catch { return false }
        }
        // Already marked Queued in Notion; the agent picks queued tasks up when it's back.
        if m.kind == .handoff { return true }
        // The plan is saved in the Day plans database separately; nothing else to save.
        if m.kind == .plan { return true }
        // Already in the Reflections database; the agent can tidy it later.
        if m.reflectionID != nil { return true }
        guard let id = m.taskID, let t = task(id) else { return false }
        let label = m.kind == .reflection ? "Reflection" : "Note"
        if isTeam(t) { Journal.add(kind: label.lowercased(), task: t, text: m.text); return true }
        do { try await client.appendLine(t, "\(label): \(m.text)"); return true } catch { return false }
    }

    /// Retry what the agent didn't confirm. After a day, save it raw so it isn't lost.
    private func flushOutbox() async {
        for m in Outbox.items {
            do {
                try await AgentClient.send(m)
                Outbox.remove(m.id)
            } catch {
                if Date().timeIntervalSince(m.created) > 86_400, await saveRaw(m) { Outbox.remove(m.id) }
            }
        }
    }

    /// The agent writes asynchronously; look again shortly after.
    private func scheduleRefresh() {
        Task { try? await Task.sleep(for: .seconds(8)); await refresh() }
    }
}

/// Private log on this Mac for things that must not land on team pages (focus logs, reflections on team tasks).
/// One JSON object per line in ~/Library/Application Support/b-organised/journal.jsonl.
enum Journal {
    static var file: URL {
        AppFolder.url.appendingPathComponent("journal.jsonl")
    }

    static func add(kind: String, task: TaskItem, text: String) {
        let entry: [String: Any] = ["at": ISO8601DateFormatter().string(from: Date()), "kind": kind,
                                    "task_id": task.id, "task": task.title, "area": task.area, "text": text]
        guard var data = try? JSONSerialization.data(withJSONObject: entry) else { return }
        data.append(0x0A)
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: file)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
}

/// The day's plan from the morning check-in: task and project ids, most important first.
/// A new day starts at 5:00, so a late night still counts as the day before.
struct DayPlan: Codable, Equatable {
    var day: String
    var ids: [String]
    /// What the Day plans database last held for this day, as far as this Mac knows. Differs from
    /// `ids` after a change here not yet written; Notion differing from it means the agent changed the plan.
    var synced: [String]? = nil

    static let cutoffHours = 5.0

    static func key(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d.addingTimeInterval(-cutoffHours * 3600))
    }

    /// When the current plan day began (today 5:00, or yesterday 5:00 before then).
    static func dayStart(_ d: Date = Date()) -> Date {
        Calendar.current.startOfDay(for: d.addingTimeInterval(-cutoffHours * 3600)).addingTimeInterval(cutoffHours * 3600)
    }

    static var saved: DayPlan? {
        get { UserDefaults.standard.data(forKey: "dayPlan").flatMap { try? JSONDecoder().decode(DayPlan.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "dayPlan") }
    }
}
