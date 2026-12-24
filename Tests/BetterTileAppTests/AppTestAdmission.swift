import BetterTileTestSupport
import Foundation
import Testing

/// Plain Swift Testing can start thousands of cases together. Give the native
/// host a bounded number of tests before their individual case timers start.
/// A lane uses the same cancellation and starvation checks as the UI lease.
actor AppTestLanes {
    private let lanes: [AsyncTestLease]
    private var next = 0

    init(width: Int) {
        precondition(width > 0)
        lanes = (0..<width).map { _ in AsyncTestLease() }
    }

    func nextLane() -> AsyncTestLease {
        defer { next = (next + 1) % lanes.count }
        return lanes[next]
    }
}

struct AppTestApplicationTrait: TestTrait, SuiteTrait, TestScoping {
    private let host = NativeApplicationTrait(keepsApplicationRunning: true)
    var isRecursive: Bool { true }

    static func needsLanes(width: String?) -> Bool {
        (width.flatMap(Int.init) ?? 0) <= 0
    }

    // Tools/test.sh sets Swift Testing's own width. Keep that scheduling
    // policy intact, including the smaller widths used for diagnosis.
    static let lanes = needsLanes(width: ProcessInfo.processInfo.environment[
        "SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH"
    ]) ? AppTestLanes(width: 32) : nil
    @TaskLocal static var holdsLane = false

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        host.scopeProvider(for: test, testCase: testCase) == nil ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        // Settings already serializes its tests on a separate UI lease.
        guard testCase == nil, let lanes = Self.lanes, !Self.holdsLane,
              !test.traits.contains(where: { $0 is SettingsUITrait }) else {
            try await host.provideScope(for: test, testCase: testCase, performing: function)
            return
        }
        let lane = await lanes.nextLane()
        let token = try await lane.acquire(holder: test.name)
        do {
            try await Self.$holdsLane.withValue(true) {
                try await host.provideScope(for: test, testCase: nil) {
                    // A parameterized test occupies one lane across its cases.
                    try await ParallelizationTrait.serialized.provideScope(for: test, testCase: nil, performing: function)
                }
            }
        } catch {
            await lane.release(token)
            throw error
        }
        await lane.release(token)
    }
}

extension Trait where Self == AppTestApplicationTrait {
    static var appTestApplication: Self { Self() }
}
