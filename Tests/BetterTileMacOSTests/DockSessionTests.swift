import AppKit
import Darwin
import Testing
@testable import BetterTileMacOS

@Test func dockSessionIdentityNamesTheProcessAndItsStartTime() {
    #expect(DockSession.identity(pid: 412, startTime: timeval(tv_sec: 1_764_900_000, tv_usec: 42)) == "412:1764900000.000042")
    #expect(DockSession.identity(pid: 412, startTime: nil) == nil)
}

/// A process identifier that no process uses gives no start time, so the identity is unknown.
@Test func aMissingProcessGivesNoStartTime() {
    var missing: pid_t = 99_990
    while kill(missing, 0) == 0 || errno != ESRCH { missing -= 1 }
    #expect(DockSession.startTime(pid: missing) == nil)
    #expect(DockSession.identity(pid: missing, startTime: DockSession.startTime(pid: missing)) == nil)
    #expect(DockSession.startTime(pid: 0) == nil)
    #expect(DockSession.startTime(pid: -1) == nil)
}

/// The real read: the running Dock's start time is in the past, and two reads are equal.
@Test(.enabled(if: DockSession.runningDockProcessIdentifier() != nil))
func theRunningDockHasAStableIdentity() {
    expectStableDockIdentity(
        dockPID: { DockSession.runningDockProcessIdentifier() },
        startTime: { DockSession.startTime(pid: $0) },
        current: { DockSession.current() }
    )
}

/// A CI runner's Dock can quit or restart between reads. Seen once on CI: the enable check found
/// a Dock and the test's own read found none. These fakes replay that, so the check must end
/// without an issue and check nothing.
@Test func aDockThatQuitsBeforeTheReadIsNotAFailure() {
    #expect(!expectStableDockIdentity(dockPID: { nil }, startTime: { _ in nil }, current: { nil }))
}

@Test func aDockThatRestartsBetweenReadsIsNotAFailure() {
    let start = timeval(tv_sec: 1_764_900_000, tv_usec: 42)
    #expect(!expectStableDockIdentity(dockPID: { 412 }, startTime: { _ in start }, current: { "907:1764900500.000001" }))
    #expect(!expectStableDockIdentity(dockPID: { 412 }, startTime: { _ in start }, current: { nil }))
}

@Test func aSteadyDockIsChecked() {
    let start = timeval(tv_sec: 1_764_900_000, tv_usec: 42)
    #expect(expectStableDockIdentity(
        dockPID: { 412 },
        startTime: { _ in start },
        current: { DockSession.identity(pid: 412, startTime: start) }
    ))
}

/// Checks the Dock's identity when the three reads describe one Dock process. Returns false, with
/// no issue, when the Dock is gone or has changed between reads.
@discardableResult
private func expectStableDockIdentity(
    dockPID: () -> pid_t?,
    startTime: (pid_t) -> timeval?,
    current: () -> String?
) -> Bool {
    guard let pid = dockPID(), let start = startTime(pid),
          let first = current(), first.hasPrefix("\(pid):") else { return false }
    #expect(Double(start.tv_sec) < Date().timeIntervalSince1970) // real-time: compares the kernel process start time with the wall clock
    #expect(first == DockSession.identity(pid: pid, startTime: start))
    #expect(current() == first)
    return true
}

/// This process's own start time is a second check of the `sysctl` read that needs no Dock.
@Test func thisProcessHasAStartTimeInThePast() throws {
    let start = try #require(DockSession.startTime(pid: getpid()))
    #expect(start.tv_sec > 0)
    #expect(Double(start.tv_sec) <= Date().timeIntervalSince1970) // real-time: compares the kernel process start time with the wall clock
}
