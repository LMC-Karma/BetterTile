import Foundation
import Testing
@testable import BetterTileCore

struct ResultPillVisibilityTests {
    private func storedValue(_ configuration: BetterTileConfiguration) throws -> String? {
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        return object["resultPills"] as? String
    }

    @Test(arguments: [11, 12]) func missingKeyDecodesAsProblemsOnly(schema: Int) throws {
        let decoded = try ConfigurationStore.decode(Data(#"{"schemaVersion":\#(schema),"showDockIcon":true}"#.utf8))
        #expect(decoded.resultPills == .problemsOnly)
        #expect(decoded.showDockIcon)
    }

    /// A stored choice stays, including the earlier default, and keeps its saved spelling.
    @Test(arguments: [
        (ResultPillVisibility.always, "always"), (.problemsOnly, "problemsOnly"), (.never, "never"),
    ]) func storedValueSurvivesDecodeAndEncode(value: ResultPillVisibility, stored: String) throws {
        let decoded = try ConfigurationStore.decode(Data(#"{"schemaVersion":12,"resultPills":"\#(stored)"}"#.utf8))
        #expect(decoded.resultPills == value)
        #expect(try storedValue(decoded) == stored)
    }
}
