import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor
private final class FakeCaptureAccess: ScreenCaptureAccessReading {
    var mode = WindowMotionMode.spring
    var reduce = false
    var identityChecks = false
    var granted: Bool
    private(set) var reads = 0
    init(granted: Bool) { self.granted = granted }
    var isGranted: Bool { reads += 1; return granted }
}

@MainActor
private final class CountingMotion: WindowMotion {
    private(set) var count = 0
    func perform(_ request: WindowMotionRequest, commit: () throws -> Void) rethrows {
        count += 1
        try commit()
    }
}

private let request = WindowMotionRequest(kind: .keyboardSnap, moves: [WindowMotionMove(
    windowID: WindowID(rawValue: "w"), from: BTRect(x: 0, y: 0, width: 100, height: 100),
    to: BTRect(x: 100, y: 0, width: 100, height: 100))])

@Test(.macOSTestApplication) @MainActor func routerPlaysSpringOnlyWithSettingGrantAndNoReduceMotion() throws {
    let access = FakeCaptureAccess(granted: true)
    let spring = CountingMotion()
    let router = WindowMotionRouter(mode: { access.mode }, access: access, reducesMotion: { access.reduce }, spring: spring)
    var commits = 0

    router.perform(request) { commits += 1 }
    #expect(spring.count == 1)

    // Revoked in System Settings between two placements: read again each time.
    access.granted = false
    router.perform(request) { commits += 1 }
    #expect(spring.count == 1)
    #expect(router.state == .instant(.screenRecordingNotAllowed))

    access.granted = true
    access.reduce = true
    router.perform(request) { commits += 1 }
    #expect(spring.count == 1)

    access.reduce = false
    access.mode = .instant
    let readsBefore = access.reads
    router.perform(request) { commits += 1 }
    #expect(spring.count == 1)
    // Instant never reads the grant.
    #expect(access.reads == readsBefore)

    #expect(commits == 4)
}

@Test(.macOSTestApplication) @MainActor func routerSkipsSpringPreparationWithoutPermissionOrWindowIdentity() {
    let access = FakeCaptureAccess(granted: false)
    let spring = SpringMotionEngine()
    let router = WindowMotionRouter(mode: { .spring }, access: access, reducesMotion: { false },
                                    identityChecksEnabled: { access.identityChecks }, spring: spring)
    #expect(router.activeMotion == nil)
    #expect(router.state == .instant(.identityChecksDisabled))
    #expect(access.reads == 0)
    access.identityChecks = true
    #expect(router.activeMotion == nil)
    #expect(access.reads == 1)
    access.granted = true
    #expect(router.activeMotion === spring)
    access.granted = false
    #expect(router.activeMotion == nil)
}

