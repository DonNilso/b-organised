import SwiftUI

// MARK: Focus log

/// Every finished focus session, kept on this Mac (~/Library/Application Support/b-organised/focus.jsonl).
/// The review page works out time per day and per area from it.
struct FocusEntry: Codable {
    var end: Date
    var minutes: Double
    var area: String
    var taskID: String
    var title: String
}

enum FocusLog {
    private static var file: URL { Journal.file.deletingLastPathComponent().appendingPathComponent("focus.jsonl") }
    private static var cache: [FocusEntry]?

    static func add(_ e: FocusEntry) {
        guard var data = try? JSONEncoder.iso.encode(e) else { return }
        data.append(0x0A)
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: file); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        cache = nil
    }

    static var all: [FocusEntry] {
        if let cache { return cache }
        let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n")
        let out = lines.compactMap { try? JSONDecoder.iso.decode(FocusEntry.self, from: Data($0.utf8)) }
        cache = out
        return out
    }
}

extension JSONEncoder { static var iso: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e } }
extension JSONDecoder { static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d } }

// MARK: the agent's written review (optional)

/// What the agent writes to the private Reviews database: the words only. Flow computes every number itself.
struct WrittenReview: Identifiable, Equatable {
    var id: String
    var week: Bool
    var date: Date
    var headline: String?
    var verdict: String?
    var summary: String?
    var thoughts: [String]
    var themes: [(String, String?)]
    var created: Date?
    /// The agent's own rating of the day (Good / Okay / Weak), which wins over Flow's.
    var rating: DayGrade?

    static func == (a: WrittenReview, b: WrittenReview) -> Bool { a.id == b.id }
}

extension NotionClient {
    /// Latest reviews from the Reviews database. Properties: a title (headline), Type (select Day/Week),
    /// Date (date), Verdict, Summary, Thoughts, Themes (text; Thoughts and Themes one per line,
    /// a theme as "Title: detail").
    func reviews(_ dataSourceID: String, limit: Int = 30) async throws -> [WrittenReview] {
        let json = try await raw("POST", "data_sources/\(dataSourceID.trimmingCharacters(in: .whitespaces))/query",
                                 ["page_size": limit, "sorts": [["property": "Date", "direction": "descending"]]])
        return (json["results"] as? [[String: Any]] ?? []).compactMap { page -> WrittenReview? in
            guard let id = page["id"] as? String, let props = page["properties"] as? [String: Any] else { return nil }
            func text(_ k: String) -> String? {
                guard let p = props[k] as? [String: Any] else { return nil }
                let parts = (p["rich_text"] ?? p["title"]) as? [[String: Any]] ?? []
                let s = parts.compactMap { $0["plain_text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s
            }
            let title = props.first { ($0.value as? [String: Any])?["type"] as? String == "title" }.flatMap { text($0.key) }
            let type = ((props["Type"] as? [String: Any])?["select"] as? [String: Any])?["name"] as? String
            let rating = ((props["Rating"] as? [String: Any])?["select"] as? [String: Any])?["name"] as? String
            let date = (((props["Date"] as? [String: Any])?["date"] as? [String: Any])?["start"] as? String).flatMap(DateParse.notion)
            let lines: (String) -> [String] = { k in
                (text(k) ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-•* ").union(.whitespaces)) }.filter { !$0.isEmpty }
            }
            return WrittenReview(
                id: id.notionID, week: type?.lowercased() == "week", date: date ?? Date.distantPast,
                headline: title, verdict: text("Verdict"), summary: text("Summary"),
                thoughts: lines("Thoughts"),
                themes: lines("Themes").map { l -> (String, String?) in
                    let p = l.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    return (p[0], p.count > 1 ? p[1] : nil)
                },
                created: (page["created_time"] as? String).flatMap(DateParse.notion),
                rating: rating.flatMap { DayGrade(rawValue: $0.lowercased()) })
        }
    }
}

extension Config {
    /// Private Notion data source the agent writes reviews to. Empty: the page shows Flow's numbers only.
    static var reviewsDataSourceID: String {
        get { defaults.string(forKey: "reviewsDataSourceID") ?? "" }
        set { defaults.set(newValue, forKey: "reviewsDataSourceID") }
    }
    static var lastSeenReview: String {
        get { defaults.string(forKey: "lastSeenReview") ?? "" }
        set { defaults.set(newValue, forKey: "lastSeenReview") }
    }
}

// MARK: Numbers

/// Everything the review shows that Flow can work out itself.
@MainActor
struct ReviewNumbers {
    nonisolated static var cal: Calendar { var c = Calendar(identifier: .iso8601); c.timeZone = .current; return c }

    let store: TaskStore
    let log: [FocusEntry]
    /// One calendar for all the sums of a page, so they agree on where a day starts.
    let calendar: Calendar
    /// Focus minutes per day (start of day).
    let daily: [Date: Double]
    /// Focus minutes per week (start of week).
    let weekly: [Date: Double]

    init(store: TaskStore, log: [FocusEntry] = FocusLog.all, calendar: Calendar = ReviewNumbers.cal) {
        self.store = store
        self.log = log
        self.calendar = calendar
        var daily: [Date: Double] = [:], weekly: [Date: Double] = [:]
        // The log is in time order, so neighbours mostly share a day and a week: ask the calendar only when one ends.
        var day = Date.distantPast..<Date.distantPast, week = day
        for e in log {
            if !day.contains(e.end) { let i = calendar.dateInterval(of: .day, for: e.end)!; day = i.start..<i.end }
            if !week.contains(e.end) { let i = calendar.dateInterval(of: .weekOfYear, for: e.end)!; week = i.start..<i.end }
            daily[day.lowerBound, default: 0] += e.minutes
            weekly[week.lowerBound, default: 0] += e.minutes
        }
        self.daily = daily
        self.weekly = weekly
    }

    /// Good, okay or weak against your usual day: the median of days with any focus in the four weeks before.
    /// Good from 20% above it, weak below half of it. Nothing logged: no grade.
    func grade(_ d: Date) -> DayGrade? {
        let s = calendar.startOfDay(for: d)
        guard let m = daily[s], m > 0 else { return nil }
        let from = calendar.date(byAdding: .day, value: -28, to: s)!
        let past = daily.filter { $0.key >= from && $0.key < s && $0.value > 0 }.map(\.value).sorted()
        guard !past.isEmpty else { return .ok }
        let usual = past.count % 2 == 1 ? past[past.count / 2] : (past[past.count / 2 - 1] + past[past.count / 2]) / 2
        return m >= usual * 1.2 ? .good : m < usual * 0.5 ? .weak : .ok
    }

    func focus(in range: Range<Date>, task id: String? = nil) -> Double {
        log.filter { range.contains($0.end) && (id == nil || $0.taskID == id) }.reduce(0.0) { $0 + $1.minutes }
    }

    private static func total(_ es: [FocusEntry]) -> Double { es.reduce(0.0) { $0 + $1.minutes } }

    func done(in range: Range<Date>) -> [TaskItem] {
        store.tasks.filter { $0.isDone && !$0.external && $0.ai != .done && ($0.edited.map(range.contains) ?? false) }
            .sorted { ($0.edited ?? .distantPast) < ($1.edited ?? .distantPast) }
    }

    func day(_ d: Date) -> Range<Date> {
        let s = calendar.startOfDay(for: d)
        return s..<calendar.date(byAdding: .day, value: 1, to: s)!
    }

    func week(_ d: Date) -> Range<Date> {
        let s = calendar.dateInterval(of: .weekOfYear, for: d)!.start
        return s..<calendar.date(byAdding: .day, value: 7, to: s)!
    }

    /// Comparisons for the third figure: label and change in focus time.
    func dayComparisons(_ d: Date) -> [(String, String)] {
        let today = focus(in: day(d))
        let yesterday = focus(in: day(calendar.date(byAdding: .day, value: -1, to: d)!))
        let weekStart = week(d).lowerBound
        let earlierThisWeek = stride(from: 0, to: calendar.dateComponents([.day], from: weekStart, to: day(d).lowerBound).day ?? 0, by: 1)
            .map { focus(in: day(calendar.date(byAdding: .day, value: $0, to: weekStart)!)) }
        let start = day(d).lowerBound
        let pastDays = daily.filter { $0.key < start }.map(\.value)
        let lastWeek = focus(in: day(calendar.date(byAdding: .day, value: -7, to: d)!))
        let weekday = d.formatted(.dateTime.weekday(.wide))
        return [("on last \(weekday)", pct(today, lastWeek)),
                ("on yesterday", pct(today, yesterday)),
                ("on this week", pct(today, avg(earlierThisWeek))),
                ("on all time", pct(today, avg(pastDays)))]
    }

    func weekComparisons(_ d: Date) -> [(String, String)] {
        let this = focus(in: week(d))
        let last = focus(in: week(calendar.date(byAdding: .day, value: -7, to: d)!))
        let start = week(d).lowerBound
        let earlier = weekly.filter { $0.key < start }.map(\.value)
        return [("on last week", pct(this, last)), ("on your average", pct(this, avg(earlier))),
                ("on your best week", pct(this, earlier.max() ?? 0))]
    }

    func perArea(_ r: Range<Date>) -> [(String, Double)] {
        Dictionary(grouping: log.filter { r.contains($0.end) }, by: \.area)
            .map { (k, v) -> (String, Double) in (k, Self.total(v)) }
            .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
    }

    func perDay(_ r: Range<Date>) -> [(String, Double)] {
        let f = DateFormatter(); f.dateFormat = "EEE"
        return (0..<7).map { i -> (String, Double) in
            let d = calendar.date(byAdding: .day, value: i, to: r.lowerBound)!
            return (f.string(from: d), focus(in: day(d)))
        }
    }

    /// Projects with steps finished this week: from → to of total.
    func moved(_ r: Range<Date>) -> [(TaskItem, Int, Int, Int)] {
        store.graph.projects.compactMap { p -> (TaskItem, Int, Int, Int)? in
            let steps = store.graph.steps(of: p)
            let now = steps.filter(\.isDone).count
            let thisWeek = steps.filter { $0.isDone && ($0.edited.map(r.contains) ?? false) }.count
            return thisWeek > 0 ? (p, now - thisWeek, now, steps.count) : nil
        }
    }

    /// Waits past the limit, then my tasks open too long (snoozed ones too), longest first.
    func stuck() -> [(TaskItem, String)] {
        let waits = store.tasks.filter { !$0.external && !$0.isDone && store.waitTooLong($0) }
            .map { t in (t, store.waitDays(t) ?? 0) }.sorted { $0.1 > $1.1 }
            .map { ($0.0, "waiting " + Aging.label($0.1)) }
        let open = store.openTooLong(includeSnoozed: true).map { ($0.task, "open " + Aging.label($0.days)) }
        return waits + open
    }

    private func avg(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }
    private func pct(_ a: Double, _ b: Double) -> String {
        guard b > 0 else { return "—" }
        let p = Int(((a - b) / b * 100).rounded())
        return p > 0 ? "+\(p)%" : p < 0 ? "−\(-p)%" : "±0%"
    }
}

// MARK: Page

/// Looks back only: what got done, how much focus, and the agent's few words. Day by default, Week on demand.
struct ReviewPage: View {
    @Environment(\.theme) var th
    @EnvironmentObject var store: TaskStore
    @State private var weekMode = false
    /// Opens on yesterday: today isn't over yet.
    @State private var picked = ReviewNumbers.cal.date(byAdding: .day, value: -1, to: Date())!
    @State private var showCal = false
    @State private var cmp = 0
    @State private var written: [WrittenReview] = []

    private var cal: Calendar { ReviewNumbers.cal }

    var body: some View {
        let n = ReviewNumbers(store: store)
        BigPage(top: 36, d2: true) {
            HStack(spacing: 28) {
                modeButton("Day", week: false)
                modeButton("Week", week: true)
            }
            datePicker(n).padding(.top, 12)
            if weekMode { week(n, picked) } else { day(n, picked) }
        }
        .task { await loadWritten() }
        .onChange(of: weekMode) { _, _ in cmp = 0 }
        .onChange(of: picked) { _, _ in cmp = 0 }
    }

    // MARK: Date

    private func step(_ dir: Int) {
        guard let d = cal.date(byAdding: .day, value: dir * (weekMode ? 7 : 1), to: picked), canShow(d) else { return }
        picked = d
    }

    /// Nothing in the future. Today and this week are allowed: useful in the evening.
    private func canShow(_ d: Date) -> Bool {
        weekMode ? cal.dateInterval(of: .weekOfYear, for: d)!.start <= Date() : cal.startOfDay(for: d) <= Date()
    }

    /// "‹ Friday 11 Dec ›" on the right edge. The date itself opens the month calendar.
    private func datePicker(_ n: ReviewNumbers) -> some View {
        let next = cal.date(byAdding: .day, value: weekMode ? 7 : 1, to: picked)!
        return HStack(spacing: 14) {
            Spacer()
            arrow("‹", enabled: true) { step(-1) }
            Button { showCal.toggle() } label: {
                Text(weekMode ? weekLabel(n.week(picked)) : picked.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
                    .font(.system(size: 17).monospacedDigit()).foregroundStyle(th.muted)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showCal, arrowEdge: .bottom) {
                DayCalendar(picked: $picked, weekMode: weekMode, grade: { d in
                    written.first { !$0.week && cal.isDate($0.date, inSameDayAs: d) }?.rating ?? n.grade(d)
                }) { showCal = false }
                .environment(\.theme, th)
            }
            arrow("›", enabled: canShow(next)) { step(1) }
        }
    }

    private func arrow(_ s: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(s).font(.system(size: 20)).foregroundStyle(enabled ? th.muted : th.faded)
                .padding(.horizontal, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(s == "‹" ? "Previous" : "Next")
    }

    private func modeButton(_ s: String, week: Bool) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { weekMode = week } } label: {
            Text(s).font(.system(size: 24, weight: .medium)).tracking(BigType.tracking(24, 0.01))
                .foregroundStyle(weekMode == week ? th.text : th.muted)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Day

    @ViewBuilder private func day(_ n: ReviewNumbers, _ d: Date) -> some View {
        let r = n.day(d)
        let done = n.done(in: r)
        let w = written.first { !$0.week && ReviewNumbers.cal.isDate($0.date, inSameDayAs: d) }
        verdict(w?.verdict ?? dayVerdict(d, done))
        figures(done.count, n.focus(in: r), n.dayComparisons(d))
        BigLabel(text: "Done").padding(.top, 34).padding(.bottom, 10)
        if done.isEmpty {
            Text(cal.isDateInToday(d) ? "Nothing finished yet today." : "Nothing finished that day.")
                .font(.system(size: 17)).foregroundStyle(th.muted)
        }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(done) { t in DoneLine(task: t) }
        }
        if let w, !w.thoughts.isEmpty { thought(w.thoughts.joined(separator: " ")) }
    }

    /// When the agent hasn't written the day up: a plain line from the numbers.
    private func dayVerdict(_ d: Date, _ done: [TaskItem]) -> String {
        let when = cal.isDateInToday(d) ? "today" : "that day"
        guard !done.isEmpty else { return "Nothing finished \(when) yet." }
        let top = Dictionary(grouping: done, by: \.area).max { $0.value.count < $1.value.count }?.key
        let n = done.count == 1 ? "One thing done" : "\(Self.word(done.count)) things done"
        return n + (top.map { done.count > 1 ? ", mostly \($0)." : ", in \($0)." } ?? ".")
    }

    static func word(_ n: Int) -> String {
        let w = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"]
        return n < w.count ? w[n] : "\(n)"
    }

    // MARK: Week

    @ViewBuilder private func week(_ n: ReviewNumbers, _ d: Date) -> some View {
        let r = n.week(d)
        let w = written.first { $0.week && r.contains($0.date) }
        let num = ReviewNumbers.cal.component(.weekOfYear, from: r.lowerBound)
        let done = n.done(in: r).count
        verdict(w?.verdict ?? w?.headline ?? (done == 0 ? "A quiet week \(num)." : "Week \(num): \(done) done."))
        figures(done, n.focus(in: r), n.weekComparisons(d))
        WeekBars(days: n.perDay(r), start: r.lowerBound).padding(.top, 22)
        let areas = n.perArea(r)
        if !areas.isEmpty {
            BigLabel(text: "By area").padding(.top, 44).padding(.bottom, 14)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(areas, id: \.0) { a in AreaLine(area: a.0, minutes: a.1, max: areas.first?.1 ?? 1) }
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
        if let s = w?.summary ?? w.flatMap({ $0.thoughts.isEmpty ? nil : $0.thoughts.joined(separator: " ") }) {
            thought(s)
        }
    }

    // MARK: Pieces

    private func verdict(_ s: String) -> some View {
        Text(s).font(.system(size: 52, weight: .semibold)).tracking(BigType.tracking(52, 0.035))
            .foregroundStyle(th.text).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 820, alignment: .leading)
            .padding(.top, 26)
    }

    /// The agent's few words, as plain text at the end.
    private func thought(_ s: String) -> some View {
        Text(s).font(.system(size: 24)).tracking(BigType.tracking(24, 0.01)).lineSpacing(9)
            .foregroundStyle(th.soft)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.top, 40)
    }

    /// One sentence: "4 done · 3h 10m focused · +20% on last Friday". The comparison cycles on click.
    private func figures(_ done: Int, _ minutes: Double, _ comparisons: [(String, String)]) -> some View {
        let usable = comparisons.filter { $0.1 != "—" }
        let c = usable.isEmpty ? nil : usable[cmp % usable.count]
        func value(_ s: String) -> Text { Text(s).foregroundColor(th.text).fontWeight(.semibold) }
        let dot = Text("   ·   ").foregroundColor(th.faint)
        let first = value("\(done)") + Text(" done") + dot
            + value(minutes > 0 ? Fmt.minutes(minutes) : "0m") + Text(" focused")
        return HStack(spacing: 0) {
            first.fixedSize()
            if let c {
                Button { cmp += 1 } label: {
                    (dot + value(c.1) + Text(" " + c.0)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Compare with something else")
            }
        }
        .font(.system(size: 30).monospacedDigit()).tracking(BigType.tracking(30, 0.02))
        .foregroundStyle(th.muted)
        .padding(.top, 22)
    }

    private func weekLabel(_ r: Range<Date>) -> String {
        let end = ReviewNumbers.cal.date(byAdding: .day, value: -1, to: r.upperBound)!
        let sameMonth = ReviewNumbers.cal.isDate(r.lowerBound, equalTo: end, toGranularity: .month)
        return (sameMonth ? r.lowerBound.formatted(.dateTime.day()) : r.lowerBound.formatted(.dateTime.day().month(.abbreviated)))
            + " – " + end.formatted(.dateTime.day().month(.abbreviated))
    }

    private func loadWritten() async {
        let ds = Config.reviewsDataSourceID
        guard !ds.isEmpty else { return }
        if let r = try? await NotionClient(token: Config.notionToken).reviews(ds) {
            written = r
            if let latest = r.first { Config.lastSeenReview = latest.id; store.newReview = false }
        }
    }
}

/// A finished task in the day review: area dot, title struck through in muted big type.
private struct DoneLine: View {
    @Environment(\.theme) var th
    let task: TaskItem
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            TaskMark(color: th.tint(task.area))
                .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 26 * 0.35 - 5 }
            Text(task.title).font(.system(size: 26, weight: .medium)).tracking(BigType.tracking(26, 0.028))
                .strikethrough(true, pattern: .solid, color: th.muted)
                .foregroundStyle(th.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, -28)
    }
}

/// Week review, By area: name, a bar in the area's colour, time.
private struct AreaLine: View {
    @Environment(\.theme) var th
    let area: String
    let minutes: Double
    let max: Double
    var body: some View {
        HStack(spacing: 18) {
            Text(area).font(.system(size: 19)).foregroundStyle(th.text).lineLimit(1)
                .frame(width: 200, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(th.line)
                    Capsule().fill(th.tint(area)).frame(width: g.size.width * minutes / Swift.max(max, 1))
                }
            }
            .frame(height: 8)
            Text(Fmt.minutes(minutes)).font(.system(size: 17).monospacedDigit()).foregroundStyle(th.muted)
                .frame(width: 90, alignment: .leading)
        }
    }
}

/// Week review: focus per day, Monday to Sunday, today in ink, the day's letter under each bar.
private struct WeekBars: View {
    @Environment(\.theme) var th
    let days: [(String, Double)]
    let start: Date
    var body: some View {
        let top = days.map(\.1).max() ?? 0
        HStack(alignment: .bottom, spacing: 14) {
            ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                let date = ReviewNumbers.cal.date(byAdding: .day, value: i, to: start)!
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(ReviewNumbers.cal.isDateInToday(date) ? th.text : d.1 > 0 ? th.muted : th.line)
                        .frame(height: top > 0 ? Swift.max(4, 70 * d.1 / top) : 4)
                    Text(String(d.0.prefix(1))).font(.system(size: 13)).foregroundStyle(th.faint)
                }
                .frame(maxWidth: .infinity)
                .help(d.1 > 0 ? Fmt.minutes(d.1) : "No focus")
            }
        }
        .frame(maxWidth: 520)
    }
}

// MARK: Calendar

enum DayGrade: String { case good, ok = "okay", weak }

/// Month calendar under the date: each day tinted by how it went. In Week view a click picks the whole week.
private struct DayCalendar: View {
    @Environment(\.theme) var th
    @Binding var picked: Date
    let weekMode: Bool
    let grade: (Date) -> DayGrade?
    let done: () -> Void
    @State private var month: Date? = nil

    private var cal: Calendar { ReviewNumbers.cal }

    var body: some View {
        let m = month ?? cal.dateInterval(of: .month, for: picked)!.start
        let first = cal.dateInterval(of: .month, for: m)!.start
        let count = cal.range(of: .day, in: .month, for: first)!.count
        let lead = (cal.component(.weekday, from: first) + 5) % 7
        let thisMonth = cal.dateInterval(of: .month, for: Date())!.start
        let pickedWeek = cal.dateInterval(of: .weekOfYear, for: picked)!
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                arrow("chevron.left", enabled: true) { month = cal.date(byAdding: .month, value: -1, to: first) }
                Spacer()
                Text(first.formatted(.dateTime.month(.wide).year())).font(.system(size: 14, weight: .semibold)).foregroundStyle(th.text)
                Spacer()
                arrow("chevron.right", enabled: first < thisMonth) { month = cal.date(byAdding: .month, value: 1, to: first) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 7), spacing: 4) {
                ForEach(Array(["M", "T", "W", "T", "F", "S", "S"].enumerated()), id: \.offset) { _, w in
                    Text(w).font(.system(size: 11)).foregroundStyle(th.muted)
                }
                ForEach(0..<(lead + count), id: \.self) { i in
                    if i < lead { Color.clear.frame(width: 32, height: 32) }
                    else { cell(cal.date(byAdding: .day, value: i - lead, to: first)!, pickedWeek) }
                }
            }
            HStack(spacing: 14) {
                key(.good, "good"); key(.ok, "okay"); key(.weak, "weak")
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(width: 292)
        .background(th.card)
    }

    private func cell(_ d: Date, _ week: DateInterval) -> some View {
        let future = cal.startOfDay(for: d) > Date()
        let g = future ? nil : grade(d)
        let isPicked = !weekMode && cal.isDate(d, inSameDayAs: picked)
        let inWeek = weekMode && week.contains(d)
        return Button {
            picked = d; done()
        } label: {
            Text("\(cal.component(.day, from: d))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(future ? th.faint : g == nil ? th.muted : th.text)
                .frame(width: 32, height: 32)
                .background(g.map(fill) ?? .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isPicked || inWeek ? th.text : cal.isDateInToday(d) ? th.muted : .clear,
                                lineWidth: isPicked || inWeek ? 2 : 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(future)
    }

    private func fill(_ g: DayGrade) -> Color {
        switch g {
        case .good: return th.dark ? Color(hex: 0x2C5236) : Color(hex: 0xCFE6D3)
        case .ok: return th.dark ? Color(hex: 0x252525) : Color(hex: 0xECEEF0)
        case .weak: return th.dark ? Color(hex: 0x5A2A26) : Color(hex: 0xF6D3CB)
        }
    }

    private func key(_ g: DayGrade, _ s: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3).fill(fill(g)).frame(width: 10, height: 10)
            Text(s).font(.system(size: 12)).foregroundStyle(th.muted)
        }
    }

    private func arrow(_ icon: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(enabled ? th.muted : th.faint)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
    }
}
