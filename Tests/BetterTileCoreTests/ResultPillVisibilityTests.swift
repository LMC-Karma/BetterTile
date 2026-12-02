import Foundation
import Testing
@testable import BetterTileCore

struct ResultPillVisibilityTests {
    private func storedValue(_ configuration: BetterTileConfiguration) throws -> String? {
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        return object["resultPills"] as? String
    }

    @Test func newConfigurationShowsEveryPill() throws {
        #expect(BetterTileConfiguration().resultPills == .always)
        #expect(try storedValue(BetterTileConfiguration()) == "always")
    }

    /// A configuration saved before this setting existed keeps today's pills.
    @Test func missingKeyDecodesAsAlways() throws {
        let legacy = try ConfigurationStore.decode(Data(#"{"schemaVersion":12,"showDockIcon":true}"#.utf8))
        #expect(legacy.resultPills == .always)
        #expect(legacy.showDockIcon)
        let older = try ConfigurationStore.decode(Data(#"{"schemaVersion":11}"#.utf8))
        #expect(older.resultPills == .always)
    }

    @Test(arguments: ResultPillVisibility.allCases) func valueRoundTripsThroughTheStore(value: ResultPillVisibility) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ResultPills-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigurationStore(fileURL: root.appending(path: "configuration.json"))
        try store.save(BetterTileConfiguration(resultPills: value))
        let loaded = try store.load()
        #expect(loaded.resultPills == value)
        #expect(try storedValue(loaded) == value.rawValue)
        #expect(loaded.schemaVersion == BetterTileConfiguration.currentSchemaVersion)
    }

    @Test func storedRawValuesAreStable() {
        #expect(ResultPillVisibility.allCases.map(\.rawValue) == ["always", "problemsOnly", "never"])
        #expect(ResultPillVisibility.allCases.map(\.title) == ["Always", "Only problems", "Never"])
    }

    @Test func eachValueDecidesSuccessesAndProblems() {
        #expect(ResultPillVisibility.always.shows(isProblem: false))
        #expect(ResultPillVisibility.always.shows(isProblem: true))
        #expect(!ResultPillVisibility.problemsOnly.shows(isProblem: false))
        #expect(ResultPillVisibility.problemsOnly.shows(isProblem: true))
        #expect(!ResultPillVisibility.never.shows(isProblem: false))
        #expect(!ResultPillVisibility.never.shows(isProblem: true))
    }

    @Test func changeSetIsOnlyResultPills() {
        let original = BetterTileConfiguration()
        var changed = original
        changed.resultPills = .never
        #expect(ConfigurationChangeSet.between(original, changed) == [.resultPills])
        #expect(ConfigurationChangeSet.all.contains(.resultPills))
    }

    @Test(arguments: ResultPillVisibility.allCases) func diagnosticsListsTheValue(value: ResultPillVisibility) {
        let settings = DiagnosticsReport.settings(configuration: BetterTileConfiguration(resultPills: value),
                                                  automaticUpdateChecks: nil)
        #expect(settings.contains { $0.name == "Result pills" && $0.value == value.title })
    }
}
