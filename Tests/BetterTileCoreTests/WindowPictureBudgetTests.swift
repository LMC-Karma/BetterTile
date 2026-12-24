import BetterTileCore
import Testing

@Suite struct WindowPictureBudgetTests {
    private typealias Size = WindowPictureBudget.PixelSize
    private let mebibyte = WindowPictureBudget.mebibyte

    @Test func aPictureLargerThanTheSoftLimitIsHalved() {
        // A 6K display at 2x is 77.7 MiB.
        #expect(WindowPictureBudget().resolution(for: Size(width: 6016, height: 3384)) == .half)
    }

    @Test func aPictureLargerThanTheHardLimitAtHalfResolutionIsRefused() {
        let budget = WindowPictureBudget(softLimit: mebibyte, hardLimit: 4 * mebibyte)
        #expect(budget.resolution(for: Size(width: 2048, height: 2048)) == .half)
        #expect(budget.resolution(for: Size(width: 2050, height: 2048)) == nil)
    }

    @Test func invalidSizesHaveNoPicture() {
        #expect(WindowPictureBudget().resolution(for: Size(width: 0, height: 100)) == nil)
        #expect(WindowPictureBudget().resolution(for: Size(width: 100, height: -1)) == nil)
        #expect(WindowPictureBudget().resolution(for: Size(width: 40_000, height: 10)) == nil)
        #expect(WindowPictureBudget().resolution(for: Size(width: .nan, height: 10, scale: 2)) == nil)
    }

}
