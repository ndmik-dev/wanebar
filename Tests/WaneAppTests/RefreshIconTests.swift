import Testing
@testable import WaneApp

@Test func refreshArrowTurnsClockwiseAtConstantSpeed() {
    #expect(RefreshIcon.angle(elapsed: 0) == 0)
    #expect(RefreshIcon.angle(elapsed: 0.25) == 90)
    #expect(RefreshIcon.angle(elapsed: 0.75) == 270)
    #expect(RefreshIcon.angle(elapsed: 1.25) == 90)
}
