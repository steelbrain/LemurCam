@testable import LemurCam
import XCTest

/// A steady camera's measured rate wobbles a little with its timestamps. Reported each
/// time the wobble crossed the edge between two whole numbers, or a late-stamped
/// keyframe entered or left the window, it re-armed the jitter buffer's timer several
/// times a second, which dropped frames, froze the picture and filled the log.
internal final class VideoFrameRateStabilityTests: XCTestCase {
    /// SplitMix64, so the jitter is the same on every run.
    private struct Jitter {
        private var state: UInt64 = 42

        /// A value in -1...1.
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            mixed ^= mixed >> 31
            return Double(mixed >> 11) / Double(1 << 52) - 1
        }
    }

    /// The rates reported over `seconds` of a camera at `fps` whose stamps are off by up
    /// to `jitter` seconds, and by `late` more on every `keyframeInterval`th frame.
    private func reports(
        fps: Double, seconds: Double, jitter: Double = 0, late: Double = 0, keyframeInterval: Int = 1
    ) -> [Double] {
        var estimator = VideoFrameRateEstimator()
        var noise = Jitter()
        return (0..<Int(fps * seconds)).compactMap { frame in
            let lateness = frame.isMultiple(of: keyframeInterval) ? late : 0
            return estimator.record(timestamp: 1000 + Double(frame) / fps + noise.next() * jitter + lateness)
        }
    }

    /// Between two whole numbers, or at the edge where a rate is rounded.
    func testARateBetweenWholeNumbersIsReportedOnce() {
        for fps in [14.7, 18.35, 22.4, 24.5, 27.5, 29.5] {
            for jitter in [0, 0.002] {
                let reported = reports(fps: fps, seconds: 600, jitter: jitter)
                XCTAssertLessThanOrEqual(reported.count, 2, "\(fps) fps, \(jitter) s: \(reported)")
                XCTAssertEqual(reported.last ?? 0, fps, accuracy: fps * 0.025)
            }
        }
    }

    func testAKeyframeStampedLateChangesNothing() {
        for (fps, keyframeInterval, late) in [(15.0, 30, 0.08), (20, 40, 0.06), (30, 60, 0.1)] {
            let reported = reports(fps: fps, seconds: 120, late: late, keyframeInterval: keyframeInterval)
            XCTAssertEqual(reported, [fps], "\(fps) fps, keyframes \(late) s late")
        }
    }

    /// A real change is still followed, within a window and the frames that confirm it.
    func testAChangedRateIsReportedSoon() {
        for (before, after) in [(30.0, 15.0), (15, 30), (30, 25), (25, 30), (12, 25)] {
            var estimator = VideoFrameRateEstimator()
            for frame in 0..<200 { _ = estimator.record(timestamp: 1000 + Double(frame) / before) }
            let change = 1000 + 200 / before
            let frames = Tuning.frameRateWindowFrames + Tuning.frameRateConfirmationFrames
            for frame in 0..<frames { _ = estimator.record(timestamp: change + Double(frame) / after) }

            XCTAssertEqual(estimator.reportedRate ?? 0, after, accuracy: after * 0.02, "\(before) to \(after) fps")
        }
    }
}
