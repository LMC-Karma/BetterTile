import Foundation
import Testing
@testable import BetterTileCore

struct ResultPillVisibilityTests {
    private func storedValue(_ configuration: BetterTileConfiguration) throws -> String? {
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        return object["resultPills"] as? String
    }

    /// A configuration saved before this setting existed keeps today's pills.
    @Test func missingKeyDecodesAsAlways() throws {
        let legacy = try ConfigurationStore.decode(Data(#"{"schemaVersion":12,"showDockIcon":true}"#.utf8))
        #expect(legacy.resultPills == .always)
        #expect(legacy.showDockIcon)
        let older = try ConfigurationStore.decode(Data(#"{"schemaVersion":11}"#.utf8))
        #expect(older.resultPills == .always)
    }

}
