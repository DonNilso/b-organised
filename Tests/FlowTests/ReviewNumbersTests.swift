import Foundation
import Testing
@testable import Flow

/// The review's focus comparisons, checked against the plain way of working them out: every entry asked
/// of the calendar, every time.
@MainActor
struct ReviewNumbersTests {
    /// Sessions ending `hours` apart. Minutes are multiples of a quarter, so sums are exact in any order.
    private static func log(_ count: Int, every hours: Double, until end: Date) -> [FocusEntry] {
        (0..<count).map { i in
            FocusEntry(end: end.addingTimeInterval(-Double(count - i) * hours * 3600), minutes: 15 + Double(i % 200) / 4,
                       area: ["Work", "Home", "Health"][i % 3], taskID: "t\(i % 40)", title: "Task \(i % 40)")
        }
    }

    @MainActor private struct Plain {
        let log: [FocusEntry]
        let n: ReviewNumbers
        var cal: Calendar { n.calendar }

        var daily: [Date: Double] {
            Dictionary(grouping: log) { cal.startOfDay(for: $0.end) }.mapValues(total)
        }
        var weekly: [Date: Double] {
            Dictionary(grouping: log) { n.week($0.end).lowerBound }.mapValues(total)
        }
        func dayComparisons(_ d: Date) -> [String] {
            let today = n.focus(in: n.day(d))
            let yesterday = n.focus(in: n.day(cal.date(byAdding: .day, value: -1, to: d)!))
            let weekStart = n.week(d).lowerBound
            let earlierThisWeek = (0..<(cal.dateComponents([.day], from: weekStart, to: n.day(d).lowerBound).day ?? 0))
                .map { n.focus(in: n.day(cal.date(byAdding: .day, value: $0, to: weekStart)!)) }
            let pastDays = Dictionary(grouping: log.filter { $0.end < n.day(d).lowerBound }) { cal.startOfDay(for: $0.end) }
                .values.map(total)
            let lastWeek = n.focus(in: n.day(cal.date(byAdding: .day, value: -7, to: d)!))
            return [pct(today, lastWeek), pct(today, yesterday), pct(today, avg(earlierThisWeek)), pct(today, avg(pastDays))]
        }
        func weekComparisons(_ d: Date) -> [String] {
            let this = n.focus(in: n.week(d))
            let last = n.focus(in: n.week(cal.date(byAdding: .day, value: -7, to: d)!))
            let earlier = Dictionary(grouping: log.filter { $0.end < n.week(d).lowerBound }) { n.week($0.end).lowerBound }
                .values.map(total)
            return [pct(this, last), pct(this, avg(earlier)), pct(this, earlier.max() ?? 0)]
        }
        private func total(_ es: [FocusEntry]) -> Double { es.reduce(0.0) { $0 + $1.minutes } }
        private func avg(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }
        private func pct(_ a: Double, _ b: Double) -> String {
            guard b > 0 else { return "—" }
            let p = Int(((a - b) / b * 100).rounded())
            return p > 0 ? "+\(p)%" : p < 0 ? "−\(-p)%" : "±0%"
        }
    }

    /// Zones with a clock change at night, one at midnight (Santiago, Beirut), a half-hour one and none.
    @Test(arguments: ["Europe/Berlin", "America/Los_Angeles", "America/Santiago", "Asia/Beirut", "Australia/Lord_Howe", "Asia/Kolkata", "UTC"])
    func sameAsThePlainWay(zone: String) {
        var cal = ReviewNumbers.cal
        cal.timeZone = TimeZone(identifier: zone)!

        let now = Date(timeIntervalSince1970: 1_798_000_000)   // late December 2026
        let ordered = Self.log(600, every: 13, until: now)
        var rng = SystemRandomNumberGenerator()
        for log in [ordered, ordered.shuffled(using: &rng), []] {
            let n = ReviewNumbers(store: TaskStore(), log: log, calendar: cal)
            let plain = Plain(log: log, n: n)
            #expect(n.daily == plain.daily)
            #expect(n.weekly == plain.weekly)
            for back in stride(from: 0, to: 340, by: 11) {
                let d = now.addingTimeInterval(-Double(back) * 86_400 - 3_333)
                #expect(n.dayComparisons(d).map(\.1) == plain.dayComparisons(d))
                #expect(n.weekComparisons(d).map(\.1) == plain.weekComparisons(d))
            }
        }
    }

    /// Timing, off unless asked for: `REVIEW_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter reviewTiming`
    @Test func reviewTiming() {
        guard ProcessInfo.processInfo.environment["REVIEW_BENCH"] != nil else { return }
        let store = TaskStore()
        let now = Date()
        func ms(_ f: () -> Void) -> Double {
            let runs = (0..<200).map { _ in let a = DispatchTime.now().uptimeNanoseconds; f(); return Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6 }
            return runs.sorted()[runs.count / 2]
        }
        for count in [1500, 6000] {
            let log = Self.log(count, every: 5.8, until: now)
            let plain = Plain(log: log, n: ReviewNumbers(store: store, log: log))
            let rows: [(String, () -> Void, () -> Void)] = [
                ("Day view", { _ = plain.daily; _ = plain.dayComparisons(now) }, { _ = ReviewNumbers(store: store, log: log).dayComparisons(now) }),
                ("Week view", { _ = plain.daily; _ = plain.weekComparisons(now) }, { _ = ReviewNumbers(store: store, log: log).weekComparisons(now) }),
            ]
            for (name, old, new) in rows {
                let a = ms(old), b = ms(new)
                print("REVIEW \(count) sessions\t\(name)\tbefore \(String(format: "%.2f", a)) ms\tafter \(String(format: "%.2f", b)) ms\t\(String(format: "%.0f", a / b))x")
            }
        }
    }
}
