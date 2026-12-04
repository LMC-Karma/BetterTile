import Dispatch
import Foundation
import Testing

/// Holds a test's cases until the main queue keeps up, so each case's time limit measures the test's own work.
///
/// A full App test run starts about 1,500 tests together. Each main-actor step of one test waits behind the queued
/// steps of every other test. For roughly the first minute of the run, one main-queue turn can take 20 s or more.
/// A test that needs dozens of sequential turns, such as a manual-clock driver that visits every policy deadline,
/// can spend its whole 60 s limit in that queue although it needs well under a second alone.
struct MainQueueSettledTrait: TestTrait, TestScoping {
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        // Swift Testing starts each case's time limit inside this outer function scope.
        // Wait here, before that budget starts.
        guard !test.isSuite, testCase == nil else { return nil }
        return self
    }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        let hold = await MainQueueSettling.wait()
        let outcome = hold.settled ? "after the main queue kept up" : "without a settled main queue"
        let seconds = Double(hold.waited.components.seconds) + Double(hold.waited.components.attoseconds) / 1e18
        FileHandle.standardError.write(Data(
            "Main-queue hold: \(test.name) started its cases \(outcome); waited \(String(format: "%.1f", seconds)) s.\n".utf8))
        try await function()
    }
}

extension Trait where Self == MainQueueSettledTrait {
    /// The test's cases start only after the main queue keeps up. See `MainQueueSettledTrait`.
    static var mainQueueSettled: Self { Self() }
}

enum MainQueueSettling {
    /// Waits until `quietRoundTrips` consecutive main-queue round trips each take less than `latencyLimit`.
    /// After `waitLimit` it stops waiting and reports `settled == false`; the test then runs as it would without the
    /// hold. This function is not isolated, so each probe measures the main queue only, not a hop back to the caller.
    static func wait(quietRoundTrips: Int = 5, latencyLimit: Duration = .milliseconds(50),
                     probeInterval: Duration = .milliseconds(100),
                     waitLimit: Duration = .seconds(300)) async -> (settled: Bool, waited: Duration) {
        let clock = ContinuousClock() // real-time: main-queue latency comes from other tests' work, which no test clock models
        let start = clock.now
        var quiet = 0
        while quiet < quietRoundTrips {
            if Task.isCancelled || clock.now - start >= waitLimit { return (false, clock.now - start) }
            let sent = clock.now
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            quiet = clock.now - sent < latencyLimit ? quiet + 1 : 0
            try? await clock.sleep(for: probeInterval) // real-time: spaces the probes so a quiet result spans this interval
        }
        return (true, clock.now - start)
    }
}
