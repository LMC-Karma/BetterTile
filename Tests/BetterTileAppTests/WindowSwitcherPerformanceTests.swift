// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Darwin
import Foundation
import Testing
@testable import BetterTileApp

// BETTERTILE_WINDOW_SWITCHER_BENCH=1 swift test -c release -Xswiftc -enable-testing \
//   -Xswiftc -DBETTERTILE_TEST_HOOKS --filter WindowSwitcherPerformanceTests
@MainActor
struct WindowSwitcherPerformanceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERTILE_WINDOW_SWITCHER_BENCH"] == "1"
                   && ProcessInfo.processInfo.environment["CI"] == nil,
                   "Requires an explicit local window switcher benchmark run."))
    func sessionInput() {
        print("Main-thread CPU time per input. Excludes UI, Accessibility and frame presentation.")
        for count in [2, 12, 40] {
            let rows = (0..<count).map { index in
                WindowSwitcherRow(id: WindowID(rawValue: "window-\(index)"),
                                  appName: index.isMultiple(of: 2) ? "Mail" : "Notes",
                                  title: index.isMultiple(of: 2) ? "Inbox \(index)" : "Draft \(index)",
                                  workspaceLabel: "Desktop \(index % 2 + 1)")
            }
            let session = WindowSwitcherSession(rows: rows, focusedID: rows[0].id) { _ in }
            session.beginBrowsing()

            var selectedIndex = 1
            measure("\(count) rows, move (one full cycle forward then one reverse)") { index in
                let forward = (index / count).isMultiple(of: 2)
                let direction: WindowSwitcherSession.Direction = forward ? .forward : .reverse
                let elapsed = cpuTime { session.move(direction) }
                selectedIndex = (selectedIndex + (forward ? 1 : count - 1)) % count
                #expect(session.selectedID == rows[selectedIndex].id)
                return elapsed
            }

            let queries = [("mail", count / 2), ("draft", count / 2), ("desktop 1", count / 2),
                           ("missing", 0), ("", count)]
            measure("\(count) rows, search (app, title, workspace, no match, clear)") { index in
                let (query, matches) = queries[index % queries.count]
                let elapsed = cpuTime { session.search(query) }
                #expect(session.results.count == matches)
                return elapsed
            }
        }
    }

    private func cpuTime(_ input: () -> Void) -> UInt64 {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        input()
        return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
    }

    private func measure(_ name: String, sample: (Int) -> UInt64) {
        // Both ranges contain complete cycles for every row count and query sequence.
        for index in 0..<240 { _ = sample(index) }
        let sorted = (0..<1_200).map(sample).sorted()
        func percentile(_ percent: Int) -> Double {
            let rank = (sorted.count * percent + 99) / 100
            return Double(sorted[rank - 1]) / 1_000_000
        }
        let p95 = percentile(95)
        print(String(format: "%@  warmup=240  n=%d  p50 %.6f ms  p95 %.6f ms  "
                        + "p95 CPU share of 8.33 ms = %.3f%%, of 16.67 ms = %.3f%%",
                     name, sorted.count, percentile(50), p95, 100 * p95 / 8.33, 100 * p95 / 16.67))
    }
}
