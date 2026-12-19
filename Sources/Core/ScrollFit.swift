import CoreGraphics

/// Where a scrolling list of blocks should end when it doesn't fit: in the gap after the last block
/// that fits whole, so no block shows cut in half. The rest scrolls into view.
public enum ScrollFit {
    /// - Parameters:
    ///   - blockBottoms: where each block ends, measured from the top of the list.
    ///   - room: the most height available.
    ///   - leading: space above the first block inside the scroll area.
    ///   - gap: how much of the gap below the last whole block to show.
    /// - Returns: the visible height; `room` when not even the first block fits whole.
    public static func visibleHeight(blockBottoms: [CGFloat], room: CGFloat, leading: CGFloat, gap: CGFloat) -> CGFloat {
        blockBottoms.map { $0 + leading + gap }.filter { $0 <= room }.max() ?? room
    }
}
