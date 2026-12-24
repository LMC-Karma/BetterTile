import AppKit
import Testing
import BetterTileTestSupport
@testable import BetterTileCore
@testable import BetterTileMacOS

@Suite(.macOSTestApplication) @MainActor
struct DiagnosticsSupportTests {

    @Test func recordsKindAndFixedTitleButNeverTheDetail() {
        var log = DiagnosticsResultLog()
        log.record(ResultPillFeedback.failure("Quarterly Plan.docx cannot fit its minimum size."))
        log.record(.failure(title: ResultPillLayout.title(naming: "Quarterly Plan.docx") { "\($0) is floating" },
                            detail: "Drag Quarterly Plan.docx into a pane."))
        log.record(.layoutResult(title: "Board Meeting applied", detail: "Safari stayed in place.",
                                 kind: .warning, actions: []))
        #expect(log.entries == [
            DiagnosticsResult(kind: .failure, message: "Can’t fit this layout"),
            DiagnosticsResult(kind: .failure, message: nil),
            DiagnosticsResult(kind: .warning, message: nil),
        ])
    }
}

