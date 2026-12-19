import CoreGraphics
import Testing

@Suite("Popover: the visible part ends between blocks")
struct ScrollFitTests {
    // Blocks ending at 150, 420, 700 and 840 (a readout, notices, the limit, the action tiles).
    let bottoms: [CGFloat] = [150, 420, 700, 840]

    @Test func endsAfterTheLastBlockThatFitsWhole() {
        #expect(ScrollFit.visibleHeight(blockBottoms: bottoms, room: 800, leading: 1, gap: 8) == 709)
    }

    @Test func aBlockThatWouldOnlyJustFitStillFits() {
        #expect(ScrollFit.visibleHeight(blockBottoms: bottoms, room: 849, leading: 1, gap: 8) == 849)
        #expect(ScrollFit.visibleHeight(blockBottoms: bottoms, room: 848, leading: 1, gap: 8) == 709)
    }

    @Test func orderOfReportsDoesntMatter() {
        #expect(ScrollFit.visibleHeight(blockBottoms: bottoms.reversed(), room: 800, leading: 1, gap: 8) == 709)
    }

    @Test func whenNotEvenTheFirstBlockFitsItUsesAllTheRoom() {
        #expect(ScrollFit.visibleHeight(blockBottoms: bottoms, room: 120, leading: 1, gap: 8) == 120)
        #expect(ScrollFit.visibleHeight(blockBottoms: [], room: 300, leading: 1, gap: 8) == 300)
    }
}
