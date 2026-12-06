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
func theRunningDockHasAStableIdentity() throws {
    let pid = try #require(DockSession.runningDockProcessIdentifier())
    let start = try #require(DockSession.startTime(pid: pid))
    #expect(Double(start.tv_sec) < Date().timeIntervalSince1970) // real-time: compares the kernel process start time with the wall clock
    let first = try #require(DockSession.current())
    #expect(first.hasPrefix("\(pid):"))
    #expect(DockSession.current() == first)
}

/// This process's own start time is a second check of the `sysctl` read that needs no Dock.
@Test func thisProcessHasAStartTimeInThePast() throws {
    let start = try #require(DockSession.startTime(pid: getpid()))
    #expect(start.tv_sec > 0)
    #expect(Double(start.tv_sec) <= Date().timeIntervalSince1970) // real-time: compares the kernel process start time with the wall clock
}
