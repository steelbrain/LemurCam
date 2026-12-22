@testable import LemurCam
import XCTest

/// Frames lost on the way never arrive, unlike late ones, so after a lost packet the
/// jitter buffer stayed empty and every late frame showed until a delay refilled it.
internal final class JitterRefillTests: XCTestCase {
    private let target = Tuning.jitterBufferPrimingThreshold

    /// Drains once per frame that arrives, from `held` frames, and returns how many
    /// frames are held after each tick and how many ticks sent the last frame again.
    private func run(ticks: Int, held start: Int, refill: inout JitterRefill) -> (held: [Int], repeats: Int) {
        var held = start
        var repeats = 0
        let depths = (0..<ticks).map { _ in
            held += 1
            if refill.repeatsLastFrame(held: held, target: target) { repeats += 1 } else { held -= 1 }
            return held
        }
        return (depths, repeats)
    }

    func testABufferThatNeverRanEmptyRepeatsNothing() {
        var refill = JitterRefill()
        let steady = run(ticks: 100, held: 2, refill: &refill)
        XCTAssertEqual(steady.repeats, 0)
    }

    func testABufferThatRanEmptyFillsUpAgainAFrameAtATime() {
        var refill = JitterRefill()
        XCTAssertTrue(refill.repeatsLastFrame(held: 0, target: target), "nothing to send")

        let after = run(ticks: target * Tuning.jitterBufferRefillTicks, held: 0, refill: &refill)
        XCTAssertEqual(after.held.last, target)
        XCTAssertEqual(after.repeats, target)
        XCTAssertEqual(run(ticks: 100, held: target, refill: &refill).repeats, 0, "then it only holds them")
    }

    /// The frames of a camera's pause arrive all at once after it: nothing is missing.
    func testABurstThatRefillsTheBufferEndsIt() {
        var refill = JitterRefill()
        _ = refill.repeatsLastFrame(held: 0, target: target)
        XCTAssertFalse(refill.repeatsLastFrame(held: target + 1, target: target))
        XCTAssertEqual(run(ticks: 100, held: 1, refill: &refill).repeats, 0)
    }
}
