import Foundation

/// Lets independent Notion reads run side by side without going past Notion's limit of about 3 requests a second.
/// A request starts at once when no other is in flight, as when they ran one after another. It overlaps
/// others only while fewer than `perSecond` requests started in the last second.
actor RequestPace {
    static let notion = RequestPace(perSecond: 3)

    private let perSecond: Int
    private let window = Duration.seconds(1)
    private var inFlight = 0
    private var starts: [ContinuousClock.Instant] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var timer: Task<Void, Never>?

    init(perSecond: Int) { self.perSecond = perSecond }

    nonisolated func run<T>(_ work: () async throws -> T) async rethrows -> T {
        await enter()
        do {
            let result = try await work()
            await leave()
            return result
        } catch {
            await leave()
            throw error
        }
    }

    private func enter() async {
        while !mayStart() {
            await withCheckedContinuation { waiting.append($0) }
        }
        inFlight += 1
        starts.append(.now)
    }

    private func mayStart() -> Bool {
        let now = ContinuousClock.now
        starts.removeAll { $0 + window <= now }
        if inFlight == 0 || starts.count < perSecond { return true }
        let free = starts[starts.count - perSecond] + window
        if timer == nil {
            timer = Task {
                try? await Task.sleep(until: free)
                self.wake(timed: true)
            }
        }
        return false
    }

    private func leave() {
        inFlight -= 1
        if inFlight == 0 { wake(timed: false) }
    }

    private func wake(timed: Bool) {
        if timed { timer = nil }
        let resumed = waiting
        waiting = []
        for c in resumed { c.resume() }
    }
}
