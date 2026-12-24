import Testing

@Suite(.appTestApplication)
struct NativeLaneMembershipTests {
    @Test func laneFunctionsMatchThePinnedListForEachProduct() throws {
        try NativeLaneMembership.check()
    }

}
