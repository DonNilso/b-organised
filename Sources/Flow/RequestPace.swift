import Foundation

/// Lets independent Notion reads run side by side without sending more than one after another would,
/// or more than Notion's limit of about 3 requests a second.
/// A request that is alone starts at once, as when they ran one after another. A request overlaps
/// another only while answers are slow enough that one after another stays under the limit, and from
/// then on no more than `perSecond` requests start in any second, alone or not.
actor RequestPace {
    static let notion = RequestPace(perSecond: 3)

    private let perSecond: Int
    private let window = Duration.seconds(1)
    /// Starts count a little longer than a second: requests released exactly a second apart can reach
    /// Notion a few milliseconds closer together than they left.
    private let startWindow = Duration.milliseconds(1050)
    private var inFlight = 0
    private var starts: [(at: ContinuousClock.Instant, overlapped: Bool)] = []
    private var answers: [(at: ContinuousClock.Instant, took: Duration)] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var timer: Task<Void, Never>?

    init(perSecond: Int) { self.perSecond = perSecond }

    nonisolated func run<T>(_ work: () async throws -> T) async rethrows -> T {
        let started = await enter()
        do {
            let result = try await work()
            await leave(started)
            return result
        } catch {
            await leave(started)
            throw error
        }
    }

    private func enter() async -> ContinuousClock.Instant {
        while !mayStart() {
            await withCheckedContinuation { waiting.append($0) }
        }
        let now = ContinuousClock.now
        starts.append((now, inFlight > 0))
        inFlight += 1
        return now
    }

    private func mayStart() -> Bool {
        let now = ContinuousClock.now
        starts.removeAll { $0.at + startWindow <= now }
        let paced = inFlight > 0 || starts.contains { $0.overlapped }
        if !paced { return true }
        if starts.count < perSecond { return inFlight == 0 || answersAreSlow(now) }
        if timer == nil {
            let free = starts[starts.count - perSecond].at + startWindow
            timer = Task {
                try? await Task.sleep(until: free)
                self.wake(timed: true)
            }
        }
        return false
    }

    /// Whether one request after another would stay under the limit: there are answers from the last
    /// second and each took at least a `perSecond`th of a second.
    private func answersAreSlow(_ now: ContinuousClock.Instant) -> Bool {
        answers.removeAll { $0.at + window <= now }
        return !answers.isEmpty && answers.allSatisfy { $0.took * perSecond >= window }
    }

    private func leave(_ started: ContinuousClock.Instant) {
        let now = ContinuousClock.now
        inFlight -= 1
        answers.removeAll { $0.at + window <= now }
        answers.append((now, now - started))
        wake(timed: false)
    }

    private func wake(timed: Bool) {
        if timed { timer = nil }
        let resumed = waiting
        waiting = []
        for c in resumed { c.resume() }
    }
}
