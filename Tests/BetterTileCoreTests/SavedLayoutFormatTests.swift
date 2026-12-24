import Foundation
import Testing
@testable import BetterTileCore

@Suite struct SavedLayoutFormatTests {
    func document() -> SavedLayoutDocument {
        .init(name: #"Work // not a comment \" \\"#, mode: .bento, layout: .slot("left"),
              slots: [.init(id: "left", prefer: [.group("Browser // choice"), .app("com.apple.Safari")])],
              extraWindows: .addAsPanes, keepForNewWindows: true)
    }

    @Test func v2RoundTripsWithHeaderWithoutHeaderAndBodyComments() throws {
        let value = document()
        let body = try JSONEncoder().encode(value)
        #expect(try SavedLayoutValidator.decode(body) == value)
        let file = try SavedLayoutValidator.encode(value)
        #expect(file.starts(with: Data(SavedLayoutDocument.fileHeader.utf8)))
        #expect(try SavedLayoutValidator.decode(file) == value)
        let commented = "// [ { 1e999 \" ignored\r\n" + String(decoding: body, as: UTF8.self)
            .replacingOccurrences(of: ",", with: ", // user comment: } ] 1e999\n") + "// EOF comment"
        #expect(try SavedLayoutValidator.decode(Data(commented.utf8)) == value)
        let rewritten = try SavedLayoutValidator.encode(SavedLayoutValidator.decode(Data(commented.utf8)))
        #expect(rewritten == file)
        #expect(!String(decoding: rewritten, as: UTF8.self).contains("user comment"))
    }

    @Test(arguments: [
        ("{}", "$.slots[0].prefer[0]", "exactly one"),
        (#"{"app":"com.apple.Safari","group":"Browser"}"#, "$.slots[0].prefer[0]", "exactly one"),
        (#"{"group":"  \n "}"#, "$.slots[0].prefer[0].group", "nonempty"),
        (#"{"app":"Safari"}"#, "$.slots[0].prefer[0].app", "bundle ID"),
        (#"{"app":42}"#, "$.slots[0].prefer[0].app", "wrong JSON type"),
        (#"{"other":"Browser"}"#, "$.slots[0].prefer[0].other", "Unknown field")
    ]) func invalidPreferenceHasPathAndMessage(item: String, path: String, message: String) throws {
        let json = #"{"version":2,"name":"Bad","mode":"bento","layout":{"slot":"a"},"slots":[{"id":"a","prefer":["# + item + "]}]}"
        do { _ = try SavedLayoutValidator.decode(Data(json.utf8)); Issue.record("Invalid preference accepted") }
        catch let error as SavedLayoutValidationError {
            #expect(error.issues.contains { $0.path == path && $0.message.contains(message) })
        }
    }

    static let commentCases: [(String, String)] = [
        (#"{"version":2,"name":"// data","mode":"manual","slots":[]}"#, "// data"),
        (#"{"version":2,"name":"a\"//x","mode":"manual","slots":[]}"#, #"a"//x"#),
        (#"{"version":2,"name":"a\"", // after escaped quote"# + "\n" + #""mode":"manual","slots":[]}"#, #"a""#),
        (#"{"version":2,"name":"\\", // after escaped slash"# + "\n" + #""mode":"manual","slots":[]}"#, "\\"),
        (#"{"version":2,"name":"EOF","mode":"manual","slots":[]}// no newline"#, "EOF"),
        ("// header\r" + #"{"version":2,"name":"CR","mode":"manual","slots":[]}"#, "CR"),
        ("// header\r\n" + #"{"version":2,"name":"CRLF","mode":"manual","slots":[]}"#, "CRLF")
    ]

    @Test(arguments: Self.commentCases) func commentScannerKeepsStringsAndLineEndings(json: String, name: String) throws {
        #expect(try SavedLayoutValidator.decode(Data(json.utf8)).name == name)
    }

    @Test(arguments: [
        [AppPreference.group("Browser"), .group("browser")],
        [.group("Brówser"), .group("Browser")],
        [.app("com.apple.Safari"), .app("COM.APPLE.SAFARI")]
    ]) func duplicateIdentitiesIgnoreCaseAndGroupDiacritics(items: [AppPreference]) throws {
        var value = document(); value.slots[0].prefer = items
        do { _ = try SavedLayoutValidator.decode(JSONEncoder().encode(value)); Issue.record("Duplicate identity accepted") }
        catch let error as SavedLayoutValidationError {
            #expect(error.issues.contains { $0.path == "$.slots[0].prefer[1]" && $0.message.contains("once") })
        }
    }

}
