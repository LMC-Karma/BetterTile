import AppKit
import BetterTileCore
import Testing
import BetterTileTestSupport
@testable import BetterTileMacOS

private func appKitGesture(_ kind: GlobalGestureEventKind, x: Double) -> GlobalGestureEvent {
    GlobalGestureEvent(kind: kind, position: BTPoint(x: x, y: 17), button: 0, modifiers: [], timestamp: 1)
}

@Test(.macOSTestApplication) @MainActor func appKitPressKeepsItsGestureWhenThePointerLeavesTheWindow() {
    var queries = 0
    var filter = AppKitWindowGestureFilter(appKitWindowAtPoint: { point in
        queries += 1
        return point.x < 200
    })
    let own = [appKitGesture(.leftMouseDown, x: 100), appKitGesture(.leftMouseDragged, x: 600), appKitGesture(.leftMouseUp, x: 600)]
        .map { filter.allows($0) }
    #expect(own == [false, false, false])
    #expect(queries == 1)
    let native = [appKitGesture(.leftMouseDown, x: 600), appKitGesture(.leftMouseDragged, x: 100), appKitGesture(.leftMouseUp, x: 100)]
        .map { filter.allows($0) }
    #expect(native == [true, true, true])
    #expect(queries == 2)
}

@Test(.macOSTestApplication) @MainActor func aNewPressReplacesAppKitOwnershipAfterALostRelease() {
    var filter = AppKitWindowGestureFilter(appKitWindowAtPoint: { $0.x < 200 })
    let allowed = [appKitGesture(.leftMouseDown, x: 100), appKitGesture(.leftMouseDown, x: 600),
                   appKitGesture(.leftMouseUp, x: 600), appKitGesture(.leftMouseUp, x: 100)].map { filter.allows($0) }
    #expect(allowed == [false, true, true, true])
}
