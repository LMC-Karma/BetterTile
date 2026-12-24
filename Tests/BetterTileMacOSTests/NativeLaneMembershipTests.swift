import Testing

@Suite(.macOSTestApplication)
struct NativeLaneMembershipTests {
    @Test func laneFunctionsMatchThePinnedListForEachProduct() throws {
        try NativeLaneMembership.check()
    }

}
