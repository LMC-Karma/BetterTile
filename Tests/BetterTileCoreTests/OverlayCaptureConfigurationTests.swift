import Foundation
import Testing
@testable import BetterTileCore

struct OverlayCaptureConfigurationTests {
    private func captureValue(_ configuration: BetterTileConfiguration) throws -> Bool? {
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        return object["showsOverlaysInScreenRecordings"] as? Bool
    }

    @Test func missingCapturePreferenceDecodesAsFalse() throws {
        #expect(try captureValue(ConfigurationStore.decode(Data(#"{"schemaVersion":12}"#.utf8))) == false)
    }

}

