@testable import LemurCam
import XCTest

/// Whether a stream can send frames out of display order is read from its bits. The
/// slices and parameter sets are from x264 and x265 encodes, and the expected values
/// are what ffmpeg's `trace_headers` prints for them.
internal final class FrameReorderingTests: XCTestCase {
    private static let predictedSlice = Data([0x41, 0x9A, 0x24, 0x63, 0xE0, 0x7E, 0x04])
    private static let bSlice = Data([0x41, 0x9E, 0x42, 0x78, 0x85, 0x7F, 0x00, 0x00, 0x03, 0x00])

    func testH264BSlicesAreToldFromOtherSlices() {
        XCTAssertTrue(FrameReordering.isH264BSlice(Self.bSlice))
        XCTAssertTrue(FrameReordering.isH264BSlice(Data([0x01, 0x9E, 0x61, 0x74])), "one no frame refers to")
        XCTAssertFalse(FrameReordering.isH264BSlice(Self.predictedSlice))
        XCTAssertFalse(FrameReordering.isH264BSlice(Data([0x65, 0x88, 0x84, 0x00])), "a keyframe")
        XCTAssertFalse(FrameReordering.isH264BSlice(Data([0x06, 0x9E, 0x42])), "not a slice")
        XCTAssertFalse(FrameReordering.isH264BSlice(Data([0x41])), "cut off")
        XCTAssertFalse(FrameReordering.isH264BSlice(Data()))
    }

    func testH265ParameterSetsSayHowManyFramesAreReordered() throws {
        let cases = [
            "42010101600000030090000003000003003ca00a080f16595964932bc05a020000030002000003003c10": 2,
            "42010101600000030090000003000003003ca00a080f16592a4932bc05a020000003002000000303c1": 0,
            // Three sub-layers.
            "42010401600000030090000003000003003c0000a00a080f1659594aca565924caf0168080000003008000000f04": 2,
            // VideoToolbox, with a conformance window.
            "420101016000000300b0000003000003003ca00a080f162023b916452ffcb9fc4feb016a04040401": 0
        ]
        for (sps, reordered) in cases {
            XCTAssertEqual(FrameReordering.maxH265ReorderedFrames(sps: try data(sps)), reordered, sps)
        }
    }

    func testAnH265ParameterSetThatIsCutOffSaysNothing() throws {
        let sps = try data("42010101600000030090000003000003003ca00a080f16595964932bc05a02")
        for length in 0..<20 {
            XCTAssertNil(FrameReordering.maxH265ReorderedFrames(sps: sps.prefix(length)), "\(length) bytes")
        }
    }

    /// The first B-frame marks the whole stream: from then on every frame may have to wait.
    func testTheFirstBFrameMarksAnH264Stream() {
        let processor = NALProcessor(codec: .h264, sps: H264TestStream.sps, pps: H264TestStream.pps, vps: nil)
        let slices = [Self.predictedSlice, Self.bSlice, Self.predictedSlice]
        let frames = [H264TestStream.keyframe()] + slices.map { VideoFrameInput(nalus: [$0], isKeyframe: false) }

        XCTAssertEqual(frames.compactMap { processor.process($0)?.mayReorder }, [false, false, true, true])
    }

    private func data(_ hex: String) throws -> Data {
        let digits = Array(hex)
        return Data(try stride(from: 0, to: digits.count, by: 2).map {
            try XCTUnwrap(UInt8(String(digits[$0...($0 + 1)]), radix: 16))
        })
    }
}
