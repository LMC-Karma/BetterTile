import Foundation
import Testing
@testable import BetterTileMacOS

// MARK: - Update indicator

private let update042 = AvailableUpdate(displayVersion: "0.4.2", buildVersion: "7")

/// Replays a sequence of updater outcomes from the starting state.
private func finalState(
    after events: [UpdateIndicatorEvent],
    from start: UpdateIndicatorState = .idle
) -> UpdateIndicatorState {
    events.reduce(start) { UpdateIndicator.state(after: $1, from: $0) }
}

@Test(.macOSTestApplication) func skippingAVersionClearsTheIndicator() {
    #expect(UpdateIndicator.state(after: .userSkippedUpdate, from: .updateAvailable(update042)) == .idle)
}

@Test(.macOSTestApplication) func aConfirmedNoUpdateResultClearsTheIndicator() {
    #expect(UpdateIndicator.state(after: .confirmedNoUpdate, from: .updateAvailable(update042)) == .idle)
    #expect(UpdateIndicator.state(after: .confirmedNoUpdate, from: .idle) == .idle)
}

@Test(.macOSTestApplication, arguments: [
    ([UpdateIndicatorEvent](), UpdateIndicatorState.idle),
    ([.foundValidUpdate(update042)], .updateAvailable(update042)),
    ([.foundValidUpdate(update042), .userBeganInstallingUpdate], .updateAvailable(update042)),
    ([.foundValidUpdate(update042), .userDeferredUpdate], .updateAvailable(update042)),
])
func aFailedCheckPreservesWhicheverStateWasAlreadyShown(scenario: ([UpdateIndicatorEvent], UpdateIndicatorState)) {
    #expect(finalState(after: scenario.0 + [.checkFailed]) == scenario.1)
}

@Test(.macOSTestApplication) func aStoredFutureUpdateSurvivesRelaunch() {
    #expect(
        UpdateIndicator.restoredState(.updateAvailable(update042), runningBuildVersion: "6")
            == .updateAvailable(update042)
    )
}

@Test(.macOSTestApplication) func anInstalledOrOlderStoredUpdateClearsOnRelaunch() {
    #expect(UpdateIndicator.restoredState(.updateAvailable(update042), runningBuildVersion: "7") == .idle)
    #expect(UpdateIndicator.restoredState(.updateAvailable(update042), runningBuildVersion: "8") == .idle)
    #expect(UpdateIndicator.restoredState(.updateAvailable(update042), runningBuildVersion: "unknown") == .idle)
}

// MARK: - Feedback link

@Test(.macOSTestApplication, arguments: [
    ("0.1.0", "2", "[Bug] BetterTile 0.1.0 (2): "),
    ("1.2 β?&=#", "2 +&=#", "[Bug] BetterTile 1.2 β?&=# (2 +&=#): "),
])
func feedbackURLContainsOnlyTheBugTemplateAndEscapedRunningVersion(scenario: (String, String, String)) throws {
    let url = try #require(FeedbackLink.url(version: scenario.0, build: scenario.1))
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    let items = try #require(components.queryItems)

    #expect(components.scheme == "https")
    #expect(components.host == "github.com")
    #expect(components.path == "/LMC-Karma/BetterTile/issues/new")
    #expect(components.port == nil)
    #expect(components.user == nil)
    #expect(components.password == nil)
    #expect(components.fragment == nil)
    #expect(items.count == 2)
    #expect(items.contains(URLQueryItem(name: "template", value: "bug.yml")))
    #expect(items.contains(URLQueryItem(name: "title", value: scenario.2)))
}

// MARK: - Application volume

// MARK: - Sibling application launch

@Test(.macOSTestApplication) func siblingLaunchAsksBeforeRequestingTermination() {
    #expect(SiblingApplicationLaunch.nextDecision(
        userChoseToQuitSibling: nil,
        terminationRequestAccepted: nil,
        siblingIsTerminated: false,
        deadlinePassed: false
    ) == .askUser)
    #expect(SiblingApplicationLaunch.nextDecision(
        userChoseToQuitSibling: false,
        terminationRequestAccepted: nil,
        siblingIsTerminated: false,
        deadlinePassed: false
    ) == .quitCurrentApplication)
    #expect(SiblingApplicationLaunch.nextDecision(
        userChoseToQuitSibling: true,
        terminationRequestAccepted: nil,
        siblingIsTerminated: false,
        deadlinePassed: false
    ) == .requestTermination)
}

@Test(.macOSTestApplication) func siblingLaunchWaitsForAnAcceptedTerminationRequest() {
    #expect(SiblingApplicationLaunch.nextDecision(
        userChoseToQuitSibling: true,
        terminationRequestAccepted: true,
        siblingIsTerminated: false,
        deadlinePassed: false
    ) == .waitForTermination)
    #expect(SiblingApplicationLaunch.nextDecision(
        userChoseToQuitSibling: true,
        terminationRequestAccepted: true,
        siblingIsTerminated: true,
        deadlinePassed: false
    ) == .continueLaunching)
}

@Test(.macOSTestApplication) func siblingLaunchReportsRejectedOrTimedOutTermination() {
    #expect(SiblingApplicationLaunch.nextDecision(
        userChoseToQuitSibling: true,
        terminationRequestAccepted: false,
        siblingIsTerminated: false,
        deadlinePassed: false
    ) == .showTerminationFailure)
    #expect(SiblingApplicationLaunch.nextDecision(
        userChoseToQuitSibling: true,
        terminationRequestAccepted: true,
        siblingIsTerminated: false,
        deadlinePassed: true
    ) == .showTerminationFailure)
}
