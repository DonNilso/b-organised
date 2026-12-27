import Foundation
import Testing
@testable import Flow

/// Answers api.notion.com requests from local fixtures after a fixed delay, and logs when each one started.
final class NotionStub: URLProtocol {
    struct Hit { let at: Date; let overlapping: Bool; let path: String; let recent: Bool }
    typealias Answer = (status: Int, json: [String: Any])

    private static let lock = NSLock()
    nonisolated(unsafe) private static var latency = 0.0
    nonisolated(unsafe) private static var answer: (String, [String: Any]) -> Answer = { _, _ in (404, [:]) }
    nonisolated(unsafe) private static var inFlight = 0
    nonisolated(unsafe) private static var log: [Hit] = []

    static func serve(latency: Double, _ answer: @escaping (String, [String: Any]) -> Answer) {
        URLProtocol.registerClass(NotionStub.self)
        lock.withLock { self.latency = latency; self.answer = answer; log = [] }
    }

    static var hits: [Hit] { lock.withLock { log } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "api.notion.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url!.path.replacingOccurrences(of: "/v1/", with: "")
        let body = request.httpBodyStream.flatMap(Self.json) ?? [:]
        let (latency, answer) = Self.lock.withLock {
            Self.log.append(Hit(at: Date(), overlapping: Self.inFlight > 0, path: path, recent: "\(body)".contains("last_edited_time")))
            Self.inFlight += 1
            return (Self.latency, Self.answer)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + latency) { [self] in
            let (status, json) = answer(path, body)
            Self.lock.withLock { Self.inFlight -= 1 }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func json(_ stream: InputStream) -> [String: Any]? {
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// A fake workspace: task databases with their open and recently edited pages, and single pages by id.
struct NotionFixture {
    var open: [String: [[String: Any]]] = [:]
    var edited: [String: [[String: Any]]] = [:]
    var pages: [String: NotionStub.Answer] = [:]

    static func id(_ n: Int) -> String { String(format: "%032x", n) }

    static func source(_ n: Int) -> SourceMapping { .standard(id: "source\(n)", name: "Tasks \(n)", dataSourceID: id(n)) }

    static func page(_ n: Int, in source: Int, status: String = "Not started", trashed: Bool = false) -> [String: Any] {
        [
            "id": id(n), "in_trash": trashed,
            "parent": ["type": "data_source_id", "data_source_id": id(source)],
            "properties": [
                "Name": ["title": [["plain_text": "Task \(n)"]]],
                "Status": ["select": ["name": status]],
            ],
        ]
    }

    func serve(latency: Double) {
        NotionStub.serve(latency: latency) { path, body in
            let parts = path.split(separator: "/").map(String.init)
            if parts.first == "pages" { return pages[parts[1]] ?? (404, ["message": "not found"]) }
            let list = "\(body)".contains("last_edited_time") ? edited[parts[1]] : open[parts[1]]
            guard let list else { return (500, ["message": "boom"]) }
            let from = (body["start_cursor"] as? String).flatMap(Int.init) ?? 0
            let to = min(from + 100, list.count)
            return (200, ["results": Array(list[from..<to]), "has_more": to < list.count, "next_cursor": "\(to)"])
        }
    }
}

/// Refresh reads now run side by side. These pin down that the result is the same as one after another,
/// and that the overlap stays inside Notion's rate limit.
@Suite(.serialized) struct NotionReadTests {
    private typealias F = NotionFixture
    private let client = NotionClient(token: "test")

    @Test func tasksKeepSourceOrderAndPaging() async throws {
        var f = F()
        f.open[F.id(1)] = (100..<350).map { F.page($0, in: 1) }
        f.edited[F.id(1)] = [F.page(100, in: 1), F.page(900, in: 1, status: "Done"), F.page(901, in: 1)]
        f.open[F.id(2)] = [F.page(500, in: 2)]
        f.edited[F.id(2)] = [F.page(950, in: 2, status: "Done")]
        f.serve(latency: 0.01)

        let results = await client.tasks([F.source(1), F.source(2)], me: "me")
        try #require(results.count == 2)
        #expect(try results[0].get().map(\.id) == (100..<350).map(F.id) + [F.id(900)])
        #expect(try results[1].get().map(\.id) == [F.id(500), F.id(950)])
        #expect(try results[1].get().allSatisfy { $0.source == "source2" })
    }

    /// A task finished between the two queries shows in one of them only when open is asked first.
    @Test func eachSourceAsksOpenBeforeRecent() async throws {
        try await Task.sleep(for: .seconds(1.1))
        var f = F()
        for s in 1...2 {
            f.open[F.id(s)] = (0..<150).map { F.page(s * 1000 + $0, in: s) }
            f.edited[F.id(s)] = (0..<150).map { F.page(s * 1000 + 500 + $0, in: s, status: "Done") }
        }
        f.serve(latency: 0.4)

        _ = await client.tasks([F.source(1), F.source(2)], me: "me")
        let hits = NotionStub.hits
        #expect(hits.count == 8)
        #expect(hits.contains { $0.overlapping })
        for s in 1...2 {
            let mine = hits.filter { $0.path.contains(F.id(s)) }
            #expect(mine.map(\.recent) == [false, false, true, true])
            #expect(zip(mine, mine.dropFirst()).allSatisfy { $1.at.timeIntervalSince($0.at) >= 0.4 })
        }
    }

    @Test func aFailingSourceKeepsTheOthers() async throws {
        var f = F()
        f.open[F.id(1)] = [F.page(100, in: 1)]
        f.edited[F.id(1)] = []
        f.open[F.id(3)] = [F.page(300, in: 3)]
        f.serve(latency: 0.01)

        let results = await client.tasks([F.source(1), F.source(2), F.source(3)], me: "me")
        try #require(results.count == 3)
        #expect(try results[0].get().map(\.id) == [F.id(100)])
        for failed in results[1...] {
            #expect { try failed.get() } throws: { $0.localizedDescription == "Notion 500: boom" }
        }
    }

    @Test func relatedSortsPagesIntoFoundGoneAndFailed() async {
        var f = F()
        f.pages[F.id(10)] = (200, F.page(10, in: 1, status: "Done"))
        f.pages[F.id(11)] = (200, F.page(11, in: 1, trashed: true))
        f.pages[F.id(12)] = (200, F.page(12, in: 7))
        f.pages[F.id(13)] = (403, ["message": "restricted"])
        f.pages[F.id(15)] = (500, ["message": "boom"])
        f.serve(latency: 0.01)

        let r = await client.related(Set((10...15).map(F.id)), sources: [F.source(1)])
        #expect(r.found.map(\.id) == [F.id(10)])
        #expect(r.found.allSatisfy { $0.external && $0.isDone })
        #expect(r.gone == Set([11, 12, 13, 14].map(F.id)))
        #expect(r.failed == [F.id(15)])
    }

    @Test func relatedLooksUpAtMostSixtyPages() async {
        var f = F()
        for n in 0..<70 { f.pages[F.id(n)] = (200, F.page(n, in: 1)) }
        f.serve(latency: 0)

        let r = await client.related(Set((0..<70).map(F.id)), sources: [F.source(1)])
        #expect(NotionStub.hits.count == 60)
        #expect(r.found.count == 60 && r.gone.isEmpty && r.failed.count == 10)
        #expect(Set(r.found.map(\.id)).union(r.failed) == Set((0..<70).map(F.id)))
    }

    /// Once slow requests overlap, no more than 3 start in any second.
    @Test func overlapStaysWithinThreeASecond() async throws {
        try await Task.sleep(for: .seconds(1.1))
        var f = F()
        for n in 0..<12 { f.pages[F.id(n)] = (200, F.page(n, in: 1)) }
        f.serve(latency: 0.4)

        _ = await client.related(Set((0..<12).map(F.id)), sources: [F.source(1)])
        let hits = NotionStub.hits
        #expect(hits.count == 12)
        #expect(hits.contains { $0.overlapping })
        for hit in hits {
            let before = hits.filter { $0.at < hit.at && hit.at.timeIntervalSince($0.at) < 0.9 }
            #expect(before.count < 3)
        }
    }

    /// Fast answers already come quicker than 3 a second one after another, so they never overlap.
    @Test func fastRequestsStayOneAfterAnother() async throws {
        try await Task.sleep(for: .seconds(1.1))
        var f = F()
        for n in 0..<12 { f.pages[F.id(n)] = (200, F.page(n, in: 1)) }
        f.serve(latency: 0.05)

        let start = Date()
        _ = await client.related(Set((0..<12).map(F.id)), sources: [F.source(1)])
        #expect(NotionStub.hits.count == 12)
        #expect(!NotionStub.hits.contains { $0.overlapping })
        #expect(Date().timeIntervalSince(start) < 1)
    }
}

/// Wall time of the Notion reads of one refresh, against local fixtures with a fixed delay per request.
/// `FLOW_BENCH=1 swift test --filter RefreshBenchmark` prints the table.
@Suite(.serialized) struct RefreshBenchmark {
    private typealias F = NotionFixture

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FLOW_BENCH"] != nil))
    func refreshReads() async throws {
        let cases: [(name: String, sources: Int, tasks: Int, related: Int)] = [
            ("1 database", 1, 40, 0), ("2 databases", 2, 40, 0), ("2 databases, 5 related pages", 2, 40, 5),
            ("2 databases of 250 tasks, 20 related pages", 2, 250, 20), ("1 database, 60 related pages", 1, 40, 60),
        ]
        let client = NotionClient(token: "test")
        print("| Refresh reads | Requests | Delay per request | Wall time | Most requests started in 1 s |")
        print("|---|---|---|---|---|")
        for delay in [0, 0.1, 0.3, 0.6] {
            for c in cases {
                var f = F()
                let sources = (1...c.sources).map(F.source)
                for s in 1...c.sources {
                    f.open[F.id(s)] = (0..<c.tasks).map { F.page(s * 1000 + $0, in: s) }
                    f.edited[F.id(s)] = [F.page(s * 1000 + 999, in: s, status: "Done")]
                }
                let related = Set((0..<c.related).map { F.id(9000 + $0) })
                for n in 0..<c.related { f.pages[F.id(9000 + n)] = (200, F.page(9000 + n, in: 1)) }

                var times: [Double] = [], peak = 0, requests = 0
                for _ in 0..<3 {
                    try await Task.sleep(for: .seconds(1.1))
                    f.serve(latency: delay)
                    let start = Date()
                    let results = await client.tasks(sources, me: "me")
                    let r = await client.related(related, sources: sources)
                    times.append(Date().timeIntervalSince(start))
                    #expect(try results.map { try $0.get().count } == sources.map { _ in c.tasks + 1 })
                    #expect(r.found.count == c.related)
                    let hits = NotionStub.hits
                    requests = hits.count
                    peak = max(peak, hits.map { h in hits.filter { $0.at >= h.at && $0.at.timeIntervalSince(h.at) < 1 }.count }.max() ?? 0)
                }
                let median = times.sorted()[1]
                print("| \(c.name) | \(requests) | \(Int(delay * 1000)) ms | \(String(format: "%.2f", median)) s | \(peak) |")
            }
        }
    }
}
