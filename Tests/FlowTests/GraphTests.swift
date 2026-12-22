import Foundation
import Testing
@testable import Flow

/// The task graph decides what shows as ready. These pin down the cases that once made
/// a task look ready when it wasn't.
struct GraphTests {
    private func task(_ id: String, status: TaskStatus = .notStarted, parent: String? = nil,
                      blockedBy: [String] = [], external: Bool = false) -> TaskItem {
        TaskItem(id: id, source: "todos", title: id, status: status, area: "Personal",
                 due: nil, waitingOn: nil, parentID: parent, blockedBy: blockedBy, minutes: 0,
                 notes: nil, url: nil, edited: nil, external: external)
    }

    @Test func readyWithoutBlockers() {
        let g = TaskGraph([task("a")])
        #expect(g.lane(g.all["a"]!) == .now)
    }

    @Test func openBlockerKeepsItInNext() {
        let g = TaskGraph([task("a", blockedBy: ["b"]), task("b")])
        #expect(g.lane(g.all["a"]!) == .next)
    }

    @Test func doneBlockerFreesIt() {
        let g = TaskGraph([task("a", blockedBy: ["b"]), task("b", status: .done)])
        #expect(g.lane(g.all["a"]!) == .now)
    }

    /// Someone else's blocker, loaded only by id, still blocks and never shows in my lists.
    @Test func externalBlockerBlocksButIsHidden() {
        let g = TaskGraph([task("a", blockedBy: ["j"]), task("j", external: true)])
        #expect(g.lane(g.all["a"]!) == .next)
        #expect(nil == g.lane(g.all["j"]!))
        #expect(g.items(in: .now).isEmpty)
    }

    /// A blocker that couldn't be loaded this time counts as open, not done.
    @Test func unresolvedBlockerCountsAsOpen() {
        let g = TaskGraph([task("a", blockedBy: ["x"])], unresolved: ["x"])
        #expect(g.lane(g.all["a"]!) == .next)
    }

    /// A blocker that was looked up and is gone (deleted, not shared) counts as done.
    @Test func goneBlockerCountsAsDone() {
        let g = TaskGraph([task("a", blockedBy: ["x"])])
        #expect(g.lane(g.all["a"]!) == .now)
    }

    @Test func projectShowsThroughItsSteps() {
        let g = TaskGraph([task("p"), task("s1", parent: "p"), task("s2", parent: "p", blockedBy: ["s1"])])
        #expect(g.isProject(g.all["p"]!))
        #expect(nil == g.lane(g.all["p"]!))
        #expect(g.items(in: .now).map(\.id) == ["s1"])
        #expect(g.progress(g.all["p"]!).total == 2)
        #expect(g.looseTasks.map(\.id) == [])
    }

    @Test func waitingWins() {
        let g = TaskGraph([task("a", status: .waiting, blockedBy: ["b"]), task("b")])
        #expect(g.lane(g.all["a"]!) == .waiting)
    }

    @Test func focusTimeSkipsPause() {
        var f = FocusSession(taskID: "a", title: "a", startedAt: Date(timeIntervalSinceNow: -600))
        f.pausedSeconds = f.elapsed(); f.paused = true
        #expect(abs((f.elapsed(Date(timeIntervalSinceNow: 3600))) - 600) < 1)
    }

    /// The agent's tasks stay out of my lists while it works, and come to Now when it needs me.
    @Test func agentTasksLeaveNowUntilTheyNeedMe() {
        var busy = task("a"); busy.ai = .onIt
        var queued = task("b", status: .waiting); queued.ai = .queued
        var needs = task("c", status: .waiting); needs.ai = .needsYou
        var prepped = task("d"); prepped.aiNote = "Prepped a reading list"
        let g = TaskGraph([busy, queued, needs, prepped])
        #expect(g.lane(g.all["a"]!) == nil)
        #expect(g.lane(g.all["b"]!) == nil)
        #expect(g.lane(g.all["c"]!) == .now)
        #expect(g.lane(g.all["d"]!) == .now)
        #expect(!g.looseTasks.contains { $0.id == "a" })
    }

    /// Today's plan: tasks from one project sit under it, where the first of them was.
    @Test func planGroupsByProject() {
        let g = TaskGraph([task("p"), task("a", parent: "p"), task("b", parent: "p"), task("x")])
        let items = ["a", "x", "b"].map { g.all[$0]! }
        let groups = PlanGroups.make(items, g)
        #expect(groups.map { $0.id } == ["p.p", "x"])
        if case .project(_, let steps) = groups[0] { #expect(steps.map(\.id) == ["a", "b"]) } else { Issue.record("no group") }
    }

    /// Outside its page a project's due date shows only within a week or when overdue.
    @Test func projectDueOnlyWithinAWeek() {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 10))!
        func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: now)! }
        #expect(ProjectDue.word(nil, now: now) == nil)
        #expect(ProjectDue.word(day(-2), now: now) == "overdue")
        #expect(ProjectDue.word(day(0), now: now) == "due today")
        #expect(ProjectDue.word(day(1), now: now) == "due tomorrow")
        #expect(ProjectDue.word(day(7), now: now) != nil)
        #expect(ProjectDue.word(day(8), now: now) == nil)
    }

    /// A project planned as a whole shows its next ready task, and isn't shown twice with its own tasks.
    @Test func plannedProjectShowsNextStep() {
        let g = TaskGraph([task("p"), task("a", status: .done, parent: "p"), task("b", parent: "p"),
                           task("q"), task("c", parent: "q")])
        let groups = PlanGroups.make(["p", "q", "c"].map { g.all[$0]! }, g)
        #expect(groups.map { $0.id } == ["p.p", "p.q"])
        if case .project(_, let steps) = groups[0] { #expect(steps.map(\.id) == ["b"]) } else { Issue.record("no group") }
        if case .project(_, let steps) = groups[1] { #expect(steps.map(\.id) == ["c"]) } else { Issue.record("no group") }
    }
}

/// A new plan day starts at 5:00, so a late night still belongs to the day before.
struct DayPlanTests {
    @Test func lateNightCountsAsTheDayBefore() {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 10; c.hour = 2
        let lateNight = Calendar.current.date(from: c)!
        c.hour = 9
        let morning = Calendar.current.date(from: c)!
        #expect(DayPlan.key(lateNight) == "2026-12-09")
        #expect(DayPlan.key(morning) == "2026-12-10")
        #expect(DayPlan.dayStart(morning) <= morning)
        #expect(Calendar.current.component(.hour, from: DayPlan.dayStart(morning)) == 5)
    }
}

/// The agent writes the day plan as ids or links, one per line.
struct DayPlansTests {
    @Test func readsIdsAndLinksInOrder() {
        let text = """
        42fd2a94-a83e-81e2-834c-dd0b38ca6360
        https://www.notion.so/Book-train-to-Berlin-0123456789abcdef0123456789ABCDEF?pvs=4
        https://app.notion.com/p/Cafe-fedcba9876543210fedcba9876543210

        42fd2a94a83e81e2834cdd0b38ca6360
        not an id
        """
        #expect(DayPlans.ids(text) == ["42fd2a94a83e81e2834cdd0b38ca6360", "0123456789abcdef0123456789abcdef",
                                    "fedcba9876543210fedcba9876543210"])
    }
}

/// ⌘K: every word must appear; word starts count more.
@MainActor
struct SearchTests {
    @Test func everyWordMustMatchAndWordStartsCountMore() {
        let hay = "hackathon: draft partner emails legal tech hackathon munox"
        #expect(SearchModel.score(hay, ["hack", "em"]) == 6)
        #expect(SearchModel.score(hay, ["hack", "julius"]) == nil)
        #expect(SearchModel.score(hay, ["ails"])! < SearchModel.score(hay, ["ema"])!)
    }
}

/// The D field: what typed dates mean, seen from Thursday 10 Dec 2026.
struct DueParseTests {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> DueParse.Result {
        .date(cal.date(from: DateComponents(year: y, month: m, day: d))!)
    }
    private func p(_ s: String) -> DueParse.Result {
        DueParse.parse(s, today: cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!, cal: cal)
    }

    @Test func wordsAndOffsets() {
        #expect(p("today") == day(2026, 12, 10))
        #expect(p("Tomorrow") == day(2026, 12, 11))
        #expect(p("+3") == day(2026, 12, 13))
        #expect(p("none") == .clear)
        #expect(p("") == .empty)
        #expect(p("soon") == .invalid)
    }

    @Test func weekdaysAreTheNextOne() {
        #expect(p("fri") == day(2026, 12, 11))
        #expect(p("monday") == day(2026, 12, 14))
        #expect(p("thu") == day(2026, 12, 17))       // today's weekday means a week ahead
    }

    @Test func dayAndMonth() {
        #expect(p("12 jan") == day(2027, 1, 12))      // already passed this year
        #expect(p("24 dec") == day(2026, 12, 24))
        #expect(p("3 mär") == day(2027, 3, 3))
        #expect(p("12.1.") == day(2027, 1, 12))
        #expect(p("31.2.") == .invalid)
    }
}

/// Without priority, lists sort by due date, then name.
struct OrderTests {
    @Test func dueFirstThenName() {
        func t(_ id: String, _ due: Double?) -> TaskItem {
            TaskItem(id: id, source: "todos", title: id, status: .notStarted, area: "Personal",
                     due: due.map { Date(timeIntervalSince1970: $0) }, waitingOn: nil, parentID: nil,
                     blockedBy: [], minutes: 0, notes: nil, url: nil, edited: nil)
        }
        let sorted = [t("c", nil), t("b", 200), t("a", nil), t("d", 100)].sorted(by: TaskGraph.order)
        #expect(sorted.map(\.id) == ["d", "b", "a", "c"])
    }
}

/// Wait and age labels on the clock chip.
struct AgingTests {
    @Test func labels() {
        #expect(Aging.label(1) == "1 day")
        #expect(Aging.label(6) == "6 days")
        #expect(Aging.label(13) == "13 days")
        #expect(Aging.label(14) == "2 weeks")
        #expect(Aging.label(23) == "3 weeks")
    }

    @Test func daysCountCalendarDays() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let late = cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 23))!
        let early = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 1))!
        #expect(Aging.days(since: late, now: early, cal: cal) == 6)
    }
}

@Suite struct CaptureLinesTests {
    @Test func oneTaskPerLine() {
        #expect(CaptureLines.split("Buy milk\n\n  Call Sam \nEmail Sarah") == ["Buy milk", "Call Sam", "Email Sarah"])
    }
    @Test func listMarkersGo() {
        let pasted = "- Buy milk\n• Call Sam\n1. Email Sarah\n2) Book train\n- [ ] Pay rent\n* Read paper"
        #expect(CaptureLines.split(pasted) == ["Buy milk", "Call Sam", "Email Sarah", "Book train", "Pay rent", "Read paper"])
    }
    @Test func singleLineStaysOne() {
        #expect(CaptureLines.split("Finish the econometrics lectures") == ["Finish the econometrics lectures"])
        #expect(CaptureLines.split("2026 budget review").first == "2026 budget review")
    }

}

/// What can go on the blocked websites list: plain domains only, the same rule the root helper checks.
struct SiteNameTests {
    @Test func cleansWhatsPasted() {
        #expect(SiteName.normalize("https://www.YouTube.com/watch?v=abc") == "youtube.com")
        #expect(SiteName.normalize("  reddit.com/r/swift ") == "reddit.com")
        #expect(SiteName.normalize("m.youtube.com") == "m.youtube.com")
        #expect(SiteName.normalize("news.ycombinator.com:443") == "news.ycombinator.com")
    }

    @Test func refusesWhatIsntADomain() {
        #expect(SiteName.normalize("localhost") == nil)
        #expect(SiteName.normalize("youtube") == nil)
        #expect(SiteName.normalize("evil.com;rm -rf /") == nil)
        #expect(SiteName.normalize("printer.local") == nil)
        #expect(SiteName.normalize("") == nil)
    }
}
