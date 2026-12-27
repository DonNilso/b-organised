import Foundation
import os
import Testing
@testable import Flow

/// The date helpers share formatters instead of building one per call. These hold them to what a
/// fresh formatter gives, including after the locale or time zone changes.
struct DateTests {
    /// `DateParse.notion` as it was when it built its formatters on every call.
    private func fresh(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd"; day.timeZone = .current
        return day.date(from: s)
    }

    @Test func parsesWhatNotionSends() {
        #expect(DateParse.notion("2026-12-20T10:11:00.000Z") == Date(timeIntervalSince1970: 1_797_761_460))
        #expect(DateParse.notion("2026-12-20T10:11:00+01:00") == Date(timeIntervalSince1970: 1_797_757_860))
        #expect(DateParse.notion("2026-12-20") == Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20)))
        #expect(DateParse.notion("") == nil)
        #expect(DateParse.notion("next week") == nil)
    }

    @Test func parsesLikeAFreshFormatter() {
        let cases = [
            "2026-12-20T10:11:00.000Z", "2026-12-20T10:11:00Z", "2026-12-20T10:11:00z", "2026-12-20t10:11:00Z",
            "2026-12-20T10:11:00.000+01:00", "2026-12-20T10:11:00+01:00", "2026-12-20T10:11:00-0830", "2026-12-20T10:11:00+01",
            "2026-12-20T10:11:00.5Z", "2026-12-20T10:11:00.12Z", "2026-12-20T10:11:00.123456Z", "2026-12-20T10:11:00.9996Z",
            "2026-12-20T10:11:00,000Z", "2026-12-20T10:11:00.Z", "2026-12-20T10:11:00", "2026-12-20T10:11Z", "2026-12-20T10Z",
            "2026-12-20 10:11:00Z", "20261220T101100Z", "2026-12-20T101100Z", "2026-W51-7T10:11:00Z", "2026-354T10:11:00Z",
            "2026-02-30T10:11:00Z", "2026-13-01T10:11:00Z", "2026-12-20T24:00:00Z", "2026-12-20T23:59:60Z", "2026-12-20T25:11:00Z",
            "0001-01-01T00:00:00Z", "9999-12-31T23:59:59.999Z", "+2026-12-20T10:11:00Z", " 2026-12-20T10:11:00Z", "2026-12-20T10:11:00Z ",
            "2026-12-20", "2026-02-30", "2026-13-01", "2026-1-2", "2026-12-2", "26-12-20", "2026/12/20", "20261220", "2026-12-20 ",
            "2026-12-20T", "2026-12", "2026", "", "tomorrow", "１２３４-12-20", "2024-02-29", "2023-02-29", "1970-01-01", "2026-03-29",
        ]
        for s in cases { #expect(DateParse.notion(s) == fresh(s), "\(s)") }

        // Every single-character change to the three shapes Notion sends.
        let alphabet = Array("0123456789-:.,+TtZz /W")
        for shape in ["2026-12-20T10:11:00.000Z", "2026-12-20T10:11:00+01:00", "2026-12-20"] {
            let chars = Array(shape)
            for i in chars.indices {
                for c in alphabet {
                    var replaced = chars; replaced[i] = c
                    var inserted = chars; inserted.insert(c, at: i)
                    for s in [String(replaced), String(inserted)] { #expect(DateParse.notion(s) == fresh(s), "\(s)") }
                }
                var removed = chars; removed.remove(at: i)
                #expect(DateParse.notion(String(removed)) == fresh(String(removed)), "\(String(removed))")
            }
        }
    }

    @Test func sharedFormatterMatchesAFreshOne() {
        let dates = (0..<400).map { Date(timeIntervalSince1970: 1_780_000_000 + Double($0) * 86_400 * 1.37) }
        for format in ["EEE", "d MMM", "yyyy-MM-dd"] {
            let f = DateFormatter(); f.dateFormat = format
            for d in dates { #expect(LocalFormat.formatter(format).string(from: d) == f.string(from: d)) }
        }
    }

    @Test func followsTimeZoneAndLocale() {
        let late = Date(timeIntervalSince1970: 1_797_807_600)   // Sun 20 Dec 2026 23:00 UTC, Monday in Tokyo
        let utc = TimeZone(identifier: "UTC")!, tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let en = Locale(identifier: "en_US"), de = Locale(identifier: "de_DE")
        func text(_ format: String, _ locale: Locale, _ zone: TimeZone) -> String {
            LocalFormat.formatter(format, locale: locale, timeZone: zone).string(from: late)
        }
        #expect(text("yyyy-MM-dd", en, utc) == "2026-12-20")
        #expect(text("yyyy-MM-dd", en, tokyo) == "2026-12-21")
        #expect(text("EEE", en, utc) == "Sun")
        #expect(text("EEE", en, tokyo) == "Mon")
        #expect(text("EEE", de, tokyo) == "Mo.")
        #expect(text("d MMM", de, utc) == "20 Dez.")
        #expect(text("d MMM", en, utc) == "20 Dec")
        #expect(LocalFormat.formatter("yyyy-MM-dd", locale: en, timeZone: tokyo).date(from: "2026-12-21")
                == Date(timeIntervalSince1970: 1_797_778_800))
        #expect(LocalFormat.formatter("EEE", locale: en, timeZone: utc) === LocalFormat.formatter("EEE", locale: en, timeZone: utc))
    }

    @Test func parsesFromManyThreadsAtOnce() {
        let wrong = OSAllocatedUnfairLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: 8) { thread in
            for i in 0..<500 {
                let seconds = 1_700_000_000 + (i * 7919 + thread * 104_729) % 100_000_000
                let date = Date(timeIntervalSince1970: Double(seconds))
                let stamp = date.formatted(.iso8601)   // "2026-12-20T10:11:00Z"
                if DateParse.notion(stamp) != date || DateParse.notion(stamp.dropLast() + ".000Z") != date
                    || DateParse.notion(String(stamp.prefix(10))) == nil {
                    wrong.withLock { $0 += 1 }
                }
            }
        }
        #expect(wrong.withLock { $0 } == 0)
    }
}
