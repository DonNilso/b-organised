import Foundation
import Testing
@testable import Flow

/// The Focus sessions row: made at the start with End empty ("focusing now"), filled in at the end.
struct FocusSessionTests {
    private let row = FocusRow(rowID: nil, taskID: "abc", title: "Write the memo", area: "Studies",
                               url: "https://www.notion.so/abc", start: Date(timeIntervalSince1970: 0))

    @Test func startRowHasNoEnd() {
        let p = NotionClient.focusProps(row, creating: true)
        #expect(p["Session"] != nil && p["Start"] != nil && p["Task"] != nil)
        #expect(p["End"] == nil && p["Minutes"] == nil && p["Ended"] == nil)
    }

    @Test func finishOnlyFillsTheEnd() {
        var r = row
        r.rowID = "row"; r.end = Date(timeIntervalSince1970: 1800); r.minutes = 24.6; r.pausedMinutes = 5.4; r.ended = .done
        let p = NotionClient.focusProps(r, creating: false)
        #expect(p["Session"] == nil && p["Start"] == nil)
        #expect((p["Minutes"] as? [String: Any])?["number"] as? Int == 25)
        #expect(((p["Ended"] as? [String: Any])?["select"] as? [String: Any])?["name"] as? String == "Done")
    }

    @Test func unknownAreaIsOther() {
        var r = row
        r.area = "Somewhere"
        let p = NotionClient.focusProps(r, creating: true)
        #expect(((p["Area"] as? [String: Any])?["select"] as? [String: Any])?["name"] as? String == "Other")
    }
}

/// The evening check-out reads the day back from Focus sessions.
struct CheckOutTests {
    private func page(source: String, checkout: String? = nil, start: String) -> [String: Any] {
        var props: [String: Any] = [
            "Session": ["title": [["plain_text": "Venue call with Sam"]]],
            "Source": ["select": ["name": source]],
            "Start": ["date": ["start": start]],
            "Area": ["select": ["name": "Work"]],
        ]
        if let checkout { props["Check-out"] = ["select": ["name": checkout]] }
        return ["id": "abc-def", "properties": props]
    }

    @Test func timerRowsAreFact() {
        let e = DayEntry.parse(page(source: "Timer", start: "2026-12-19T09:10:00.000Z"))
        #expect(e?.kind == .timer && e?.start != nil && e?.area == "Work" && e?.id == "abcdef")
    }

    @Test func checkoutRowsAreGuessesUntilKept() {
        #expect(DayEntry.parse(page(source: "Check-out", checkout: "Guess", start: "2026-12-19T14:05:00Z"))?.kind == .guess)
        #expect(DayEntry.parse(page(source: "Check-out", start: "2026-12-19T14:05:00Z"))?.kind == .guess)
        #expect(DayEntry.parse(page(source: "Check-out", checkout: "Kept", start: "2026-12-19"))?.kind == .kept)
        #expect(DayEntry.parse(page(source: "Check-out", checkout: "Dropped", start: "2026-12-19"))?.kind == .dropped)
    }

    @Test func addedRowsHaveNoTime() {
        let e = DayEntry.parse(page(source: "Check-out", checkout: "Kept", start: "2026-12-19"))
        #expect(e?.start == nil && e?.timeRange == "")
    }

    @Test func durations() {
        #expect(DayEntry.duration(75) == "1h 15m")
        #expect(DayEntry.duration(55) == "55m")
        #expect(DayEntry.duration(120) == "2h")
    }
}

/// Offline edits: shown at once, written later, the newer change wins.
struct LocalSyncTests {
    private func task(status: TaskStatus = .notStarted, edited: Date? = nil) -> TaskItem {
        TaskItem(id: "t", source: "todos", title: "Write memo", status: status, area: "Studies",
                 due: nil, waitingOn: nil, parentID: nil, blockedBy: [], minutes: 30,
                 notes: nil, url: nil, edited: edited)
    }

    @Test func writesWhenNotionStillHasTheOldValue() {
        let e = PendingEdit(taskID: "t", source: "todos", change: .status(.done), base: .status(.notStarted), at: Date())
        #expect(e.check(against: task(edited: Date().addingTimeInterval(60))) == .write)
    }

    @Test func dropsWhenNotionAlreadyHasIt() {
        let e = PendingEdit(taskID: "t", source: "todos", change: .status(.done), base: .status(.notStarted), at: Date())
        #expect(e.check(against: task(status: .done)) == .alreadyThere)
    }

    @Test func newerChangeInNotionWins() {
        let mine = Date()
        let e = PendingEdit(taskID: "t", source: "todos", change: .status(.done), base: .status(.notStarted), at: mine)
        #expect(e.check(against: task(status: .waiting, edited: mine.addingTimeInterval(60))) == .theirsIsNewer)
        #expect(e.check(against: task(status: .waiting, edited: mine.addingTimeInterval(-60))) == .write)
    }

    @Test func changesApplyAndRoundTrip() throws {
        var t = task()
        let changes: [FieldChange] = [.status(.waiting), .waitingOn("Sam"), .minutes(55), .ai("Queued"), .line("Focus: 25 min")]
        for c in changes { c.apply(to: &t) }
        #expect(t.status == .waiting && t.waitingOn == "Sam" && t.minutes == 55 && t.ai == .queued)
        let data = try JSONEncoder.iso.encode(changes)
        #expect(try JSONDecoder.iso.decode([FieldChange].self, from: data) == changes)
        let item = try JSONDecoder.iso.decode(TaskItem.self, from: JSONEncoder.iso.encode(t))
        #expect(item == t)
    }
}
