import Foundation
import Testing
@testable import Flow

/// "Open too long" reads the focus log and the progress times once per pass. These pin the result to
/// what looking each task up on its own gave.
struct OpenTooLongTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private static func task(_ id: String, created: Date? = nil) -> TaskItem {
        TaskItem(id: id, source: "todos", title: id, status: .notStarted, area: "Personal",
                 due: nil, waitingOn: nil, parentID: nil, blockedBy: [], minutes: 0,
                 notes: nil, url: nil, edited: nil, created: created)
    }

    private static func focus(_ id: String, _ end: Date) -> FocusEntry {
        FocusEntry(end: end, minutes: 25, area: "Personal", taskID: id, title: id)
    }

    /// The lookup as it was: one scan of the whole log and one read of the progress times per task.
    private static func scan(_ t: TaskItem, log: [FocusEntry], touched: [String: Double]) -> Date? {
        let focus = log.last { $0.taskID == t.id }?.end
        let touched = touched[t.id].map { Date(timeIntervalSince1970: $0) }
        return [t.created, focus, touched].compactMap { $0 }.max()
    }

    private static func days(_ d: Date, now: Date, cal: Calendar) -> Int {
        max(0, cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0)
    }

    @Test func lastFocusIsTheLastLoggedNotTheNewest() {
        let log = [Self.focus("a", Self.ago(2)), Self.focus("b", Self.ago(1)), Self.focus("a", Self.ago(9))]
        let index = Aging.ProgressIndex(log: log, touched: [:])
        #expect(index.last(Self.task("a")) == Self.ago(9))
        #expect(index.last(Self.task("b")) == Self.ago(1))
    }

    @Test func newestOfCreatedFocusAndTouched() {
        let log = [Self.focus("a", Self.ago(5)), Self.focus("b", Self.ago(30))]
        let index = Aging.ProgressIndex(log: log, touched: ["b": Self.ago(3).timeIntervalSince1970])
        #expect(index.last(Self.task("a", created: Self.ago(40))) == Self.ago(5))
        #expect(index.last(Self.task("b", created: Self.ago(40))) == Self.ago(3))
        #expect(index.last(Self.task("c", created: Self.ago(40))) == Self.ago(40))
        #expect(index.last(Self.task("d")) == nil)
    }

    @Test func sameAsLookingEachTaskUp() {
        let tasks = (0..<400).map { Self.task("t\($0)", created: $0 % 9 == 0 ? nil : Self.ago(Double($0 % 120))) }
        let log = (0..<900).map { Self.focus("t\(($0 * 7) % 500)", Self.ago(Double(($0 * 37) % 200) / 3)) }
        let touched = Dictionary(uniqueKeysWithValues: stride(from: 0, to: 400, by: 3).map {
            ("t\($0)", Self.ago(Double($0 % 50)).timeIntervalSince1970)
        })
        let index = Aging.ProgressIndex(log: log, touched: touched)
        for t in tasks {
            #expect(index.last(t) == Self.scan(t, log: log, touched: touched))
        }
    }

    /// Every hour across two years with clock changes, and a few days ahead of now.
    @Test func dayCountIsTheSameForEveryDate() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        var count = Aging.DayCount(now: Self.now, cal: cal)
        for hour in stride(from: -17_520, through: 72, by: 1) {
            let d = Self.now.addingTimeInterval(Double(hour) * 3600 + 1234)
            #expect(count.days(since: d) == Self.days(d, now: Self.now, cal: cal))
            #expect(Aging.days(since: d, now: Self.now, cal: cal) == Self.days(d, now: Self.now, cal: cal))
        }
    }

    /// Not a test: times one pass over BENCH_N tasks against a 1,500-entry focus log, before and after.
    ///   BENCH_N=3000 swift test -c release -Xswiftc -enable-testing --filter OpenTooLongTests
    @Test func benchmark() {
        guard let n = ProcessInfo.processInfo.environment["BENCH_N"].flatMap({ Int($0) }) else { return }
        let now = Date()
        let tasks = (0..<n).map { Self.task("t\($0)", created: now.addingTimeInterval(-Double($0 % 120) * 86_400)) }
        let log = (0..<1500).map { Self.focus("t\(($0 * 7) % n)", now.addingTimeInterval(-Double(1500 - $0) * 5.8 * 3600)) }
        let touched = Dictionary(uniqueKeysWithValues: stride(from: 0, to: n, by: 3).map {
            ("t\($0)", now.timeIntervalSince1970 - Double($0 % 50) * 86_400)
        })
        let cal = Calendar.current

        func median(_ pass: () -> [Int]) -> (ms: Double, days: [Int]) {
            let times = (0..<15).map { _ -> Double in
                let start = DispatchTime.now().uptimeNanoseconds
                _ = pass()
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            }
            return (times.sorted()[times.count / 2], pass())
        }
        let before = median {
            tasks.compactMap { t in Self.scan(t, log: log, touched: touched).map { Self.days($0, now: now, cal: cal) } }
        }
        let after = median {
            let index = Aging.ProgressIndex(log: log, touched: touched)
            var count = Aging.DayCount(now: now, cal: cal)
            return tasks.compactMap { t in index.last(t).map { count.days(since: $0) } }
        }
        #expect(before.days == after.days)
        print(String(format: "AGING n=%d  before %.2f ms  after %.2f ms  %.1fx", n, before.ms, after.ms, before.ms / after.ms))
    }
}
