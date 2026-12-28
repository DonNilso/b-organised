import Foundation
import Testing
@testable import Flow

/// Times the date helpers that run once per Notion page and once per task row.
/// Skipped unless asked for: `BENCH_DATES=1 swift test -c release -Xswiftc -enable-testing --filter DateBench`
struct DateBench {
    /// Median wall time in ms of `f`, over enough runs to fill ~0.3 s (at least 5).
    private static func time(_ f: () -> Void) -> Double {
        var samples: [Double] = []
        let begin = DispatchTime.now().uptimeNanoseconds
        while samples.count < 5 || (DispatchTime.now().uptimeNanoseconds - begin < 300_000_000 && samples.count < 2000) {
            let a = DispatchTime.now().uptimeNanoseconds
            f()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6)
        }
        samples.sort()
        return samples[samples.count / 2]
    }

    /// A Notion page shaped like the API's, with the four dates a task carries.
    private static func page(_ i: Int) -> [String: Any] {
        func date(_ s: String?) -> [String: Any] {
            ["type": "date", "date": s.map { ["start": $0] as [String: Any] } ?? NSNull()]
        }
        let day = String(format: "2026-12-%02d", i % 28 + 1)
        return ["object": "page", "id": String(format: "%032x", i + 1),
                "created_time": "\(day)T10:11:00.000Z", "last_edited_time": "\(day)T12:13:00.000Z",
                "url": "https://www.notion.so/\(i)",
                "properties": [
                    "Name": ["type": "title", "title": [["plain_text": "Task \(i)"]]],
                    "Status": ["type": "select", "select": ["name": "Not started"]],
                    "Due": date(i % 5 < 2 ? day : nil),
                    "Waiting since": date(i % 10 == 9 ? day : nil),
                ] as [String: Any]]
    }

    @Test func dates() {
        guard ProcessInfo.processInfo.environment["BENCH_DATES"] != nil else { return }
        let mapping = SourceMapping.standard(id: "src", name: "Tasks", dataSourceID: "ds1")
        let pages = (0..<1000).map(Self.page)
        let today = Date(), week = today.addingTimeInterval(3 * 86_400), later = today.addingTimeInterval(30 * 86_400)
        let rows: [(String, Double)] = [
            ("DateParse.notion, date-time with ms", Self.time { for _ in 0..<1000 { _ = DateParse.notion("2026-12-20T10:11:00.000Z") } }),
            ("DateParse.notion, date-time without ms", Self.time { for _ in 0..<1000 { _ = DateParse.notion("2026-12-20T10:11:00+01:00") } }),
            ("DateParse.notion, date only", Self.time { for _ in 0..<1000 { _ = DateParse.notion("2026-12-20") } }),
            ("Fmt.due, today", Self.time { for _ in 0..<1000 { _ = Fmt.due(today) } }),
            ("Fmt.due, this week", Self.time { for _ in 0..<1000 { _ = Fmt.due(week) } }),
            ("Fmt.due, later", Self.time { for _ in 0..<1000 { _ = Fmt.due(later) } }),
            ("DayPlan.key", Self.time { for _ in 0..<1000 { _ = DayPlan.key() } }),
            ("NotionClient.parse, 1000 pages", Self.time { for p in pages { _ = NotionClient.parse(p, mapping) } }),
        ]
        print("| Call (x1000) | ms |\n|---|---|")
        for (name, ms) in rows { print("| \(name) | \(String(format: ms < 10 ? "%.2f" : "%.0f", ms)) |") }
    }
}
