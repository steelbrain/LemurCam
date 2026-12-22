@testable import LemurCam
import XCTest

/// A stream with B-frames sends a frame after the later one it is predicted from, and
/// decoded frames were shown in the order they were sent, so such a stream played back
/// and forth. `FrameDisplayOrder` puts them in the order of their timestamps.
internal final class FrameDisplayOrderTests: XCTestCase {
    /// Sends `frames` (display positions, in the order sent, at 30 fps) and returns
    /// them in the order they came out.
    private func shown(
        _ frames: [Int], in order: inout FrameDisplayOrder<Int>, mayReorder: Bool = true
    ) -> [Int] {
        frames.flatMap { order.add($0, at: 1000 + Double($0) / 30, mayReorder: mayReorder) }
    }

    /// `groups` groups of a P-frame and the two B-frames shown before it, after frame 0.
    private func sentWithTwoBFrames(groups: Int) -> [Int] {
        // Typed: Xcode 26's compiler gives up on it otherwise.
        let sent: [[Int]] = (0..<groups).map { group in
            let last = group * 3
            return [last + 3, last + 1, last + 2]
        }
        return [0] + sent.joined()
    }

    func testBFramesAreShownInDisplayOrder() {
        var order = FrameDisplayOrder<Int>()

        let out = shown(sentWithTwoBFrames(groups: 10), in: &order)

        // Frame 3 went out before the first B-frame showed that frames are reordered.
        XCTAssertEqual(out, [0, 3] + Array(4..<30))
        XCTAssertEqual(order.depth, 1)
    }

    /// B-frames that other B-frames are predicted from need two frames held.
    func testABFramePyramidIsShownInDisplayOrder() {
        var order = FrameDisplayOrder<Int>()

        let groups: [[Int]] = (0..<10).map { group in
            [4, 2, 1, 3].map { group * 4 + $0 }
        }
        let out = shown([0] + groups.joined(), in: &order)

        XCTAssertEqual(order.depth, 2)
        XCTAssertEqual(out, out.sorted(), "never backwards")
        XCTAssertEqual(Array(out.dropFirst(2)), Array(5...38), "after the first group, every frame")
    }

    func testAStreamInOrderIsPassedOnAtOnce() {
        var order = FrameDisplayOrder<Int>()

        for frame in 0..<100 {
            XCTAssertEqual(shown([frame], in: &order), [frame])
        }
    }

    /// A camera without B-frames can stamp a keyframe later than the frame after it.
    /// Its frames are in order as they are, and none may be held or dropped.
    func testAStreamThatCannotReorderKeepsItsOrderWhateverItsTimestamps() {
        var order = FrameDisplayOrder<Int>()
        let sent = [0, 1, 4, 2, 3, 5, 8, 6, 7]

        XCTAssertEqual(shown(sent, in: &order, mayReorder: false), sent)
        XCTAssertEqual(order.depth, 0)
    }

    /// The camera set its clock back by more than a stream can reorder: the frames held
    /// go out and the new clock is followed, instead of dropping frames until it caught up.
    func testAClockSetBackStartsOver() {
        for step in [3600.0, 1.0] {
            var order = FrameDisplayOrder<Int>()
            _ = shown(sentWithTwoBFrames(groups: 10), in: &order)

            let earlier = 1000 - step
            var out: [Int] = []
            for frame in 100..<160 {
                out += order.add(frame, at: earlier + Double(frame - 100) / 30, mayReorder: true)
            }

            XCTAssertEqual(out, [30] + Array(100..<160), "\(step) s back")
        }
    }

    /// Set back by less than the frames remembered, the clock looks like frames sent far
    /// ahead. The stream then stayed that many frames late until the next reconnect.
    func testAClockSetBackALittleDoesNotDelayTheStreamForGood() {
        var order = FrameDisplayOrder<Int>()
        _ = shown(sentWithTwoBFrames(groups: 10), in: &order)
        XCTAssertEqual(order.depth, 1)

        for frame in sentWithTwoBFrames(groups: 150) {
            _ = order.add(frame, at: 1000 + Double(30 - 9 + frame) / 30, mayReorder: true)
        }
        XCTAssertEqual(order.depth, 1)
    }

    /// B-frames that stay away for a while are still in order when they come back.
    func testBFramesThatComeBackAreStillInOrder() {
        var order = FrameDisplayOrder<Int>()
        let start = sentWithTwoBFrames(groups: 10)
        let still = Array(31..<131)
        let back = sentWithTwoBFrames(groups: 10).dropFirst().map { $0 + 130 }

        let out = shown(start + still + back, in: &order)
        XCTAssertEqual(out, [0] + Array(3..<160))
    }
}
