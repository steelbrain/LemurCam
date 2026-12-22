// This import brings in the app's bridging header (the C ring API), a use the analyzer misses.
// swiftlint:disable:next unused_import
@testable import LemurCam
import XCTest

/// Covers how the pacer builds its cushion (`LemurAudioRingPacer.filling`). Playing
/// frames as soon as they came left next to none, so the start of every recording
/// clicked, and so did a camera with a slightly slow clock, over and over.
internal final class LemurAudioRingCushionTests: XCTestCase {
    private typealias Simulation = RingPacerSimulation
    private typealias Support = RingTestSupport
    private let target = Int(LEMUR_AUDIO_RING_TARGET_FRAMES)
    private let maxRead = Int(LEMUR_AUDIO_RING_FILL_READ_MAX_FRAMES)
    private let second = 48_000

    /// Runs `seconds` of 960-frame packets from a camera whose clock is off by
    /// `partsPerMillion`, each up to about 10 ms late (seeded, the same every run).
    private func runJittered(_ sim: Simulation, seconds: Int, partsPerMillion: Double, readChunk: Int = 512) {
        var random = SeededRandom()
        let period = 960 / (1 + partsPerMillion / 1_000_000)
        var packet = 1
        var arrival = period
        for time in stride(from: readChunk, through: seconds * second, by: readChunk) {
            while arrival <= Double(time) {
                sim.produce(960)
                packet += 1
                let delay = -96 * log(Double.random(in: 0.01...1, using: &random))
                arrival = max(arrival, Double(packet) * period + delay)
            }
            sim.consume(readChunk)
        }
    }

    func testPlaybackStartsOnceTheCushionIsThere() {
        let sim = Simulation()
        sim.produce(target)
        sim.consume(512)
        XCTAssertEqual(sim.lastPlayed, 0, "still short of the target plus this read")
        XCTAssertEqual(sim.backlog, target, "the frames wait in the ring")

        sim.produce(512)
        sim.consume(512)
        XCTAssertEqual(sim.lastPlayed, 512, "from the first frame, nothing skipped")
        XCTAssertEqual(sim.backlog, target)
    }

    func testStartOfASteadyStreamHasNoGaps() {
        for readChunk in [256, 512, 1024, 4096] {
            let sim = Simulation()
            runJittered(sim, seconds: 20, partsPerMillion: 0, readChunk: readChunk)

            XCTAssertEqual(sim.gaps, 0, "reads of \(readChunk)")
            XCTAssertEqual(sim.skips, 0, "reads of \(readChunk)")
            XCTAssertLessThanOrEqual(sim.startSilence, target + 2 * readChunk + 960)
        }
    }

    func testASlowCameraClockCostsOneGapPerCushion() {
        let sim = Simulation()
        // 1000 ppm slow, far more than a real camera's clock, so the test is short: 48
        // frames a second, so two minutes use up 5760 frames, a bit more than two
        // cushions. Without refilling, each missing packet was a gap.
        runJittered(sim, seconds: 120, partsPerMillion: -1000)

        XCTAssertGreaterThan(sim.gaps, 0)
        XCTAssertLessThanOrEqual(sim.gaps, 4)
    }

    func testTheEndOfTheAudioIsPlayedNotHeld() {
        let sim = Simulation()
        sim.produce(960) // less than a cushion, and nothing after it
        for _ in 0..<20 { sim.consume(512) }

        XCTAssertEqual(sim.lastPlayed, 960)
        XCTAssertEqual(sim.backlog, 0)
    }

    func testAReadTooLargeToWaitForPlaysWhatThereIs() {
        let sim = Simulation()
        sim.produce(maxRead)
        sim.consume(maxRead + 1)

        XCTAssertEqual(sim.lastPlayed, maxRead)
    }

    func testEveryAllowedReadSizeGetsItsCushionWithTheLargestReserve() {
        let sim = Simulation()
        sim.pacer.reserve = .max
        for _ in 0..<(Int(Support.capacity) / 960) where sim.lastPlayed == 0 {
            sim.produce(960)
            sim.consume(maxRead)
        }
        XCTAssertGreaterThan(sim.lastPlayed, 0, "waiting never outlasts the ring")
        XCTAssertEqual(sim.underrunFrames, 0)
    }
}

/// SplitMix64.
private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64 = 42

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
