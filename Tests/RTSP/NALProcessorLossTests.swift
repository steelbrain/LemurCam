@testable import LemurCam
import XCTest

/// Locks the keyframe gate after packet loss. IPCamKit reports lost packets in
/// `PublicVideoFrame.loss`; the frames after a loss can reference pictures that never
/// arrived, so decoding them smears the picture until the next keyframe. The
/// processor used to ignore `loss` and pass those frames on; it now drops them and
/// resumes at the next keyframe.
internal final class NALProcessorLossTests: XCTestCase {

    private func makeProcessor() -> NALProcessor {
        NALProcessor(codec: .h264, sps: H264TestStream.sps, pps: H264TestStream.pps, vps: nil)
    }

    func testDeltaFramesAfterAKeyframeAreDecoded() {
        let processor = makeProcessor()

        XCTAssertNotNil(processor.process(H264TestStream.keyframe()))
        XCTAssertNotNil(processor.process(H264TestStream.deltaFrame()))
        XCTAssertNotNil(processor.process(H264TestStream.deltaFrame()))
    }

    func testDeltaFramesBeforeTheFirstKeyframeAreDropped() {
        let processor = makeProcessor()

        XCTAssertNil(processor.process(H264TestStream.deltaFrame()))
        XCTAssertNotNil(processor.process(H264TestStream.keyframe()))
    }

    func testLossDropsDeltaFramesUntilTheNextKeyframe() {
        let processor = makeProcessor()
        XCTAssertNotNil(processor.process(H264TestStream.keyframe()))
        XCTAssertNotNil(processor.process(H264TestStream.deltaFrame()))

        XCTAssertNil(processor.process(H264TestStream.deltaFrame(loss: 3)), "the frame after a loss must be dropped")
        XCTAssertNil(processor.process(H264TestStream.deltaFrame()), "delta frames stay dropped until a keyframe")
        XCTAssertNil(processor.process(H264TestStream.deltaFrame()))

        let resumed = processor.process(H264TestStream.keyframe())
        XCTAssertEqual(resumed?.isKeyframe, true, "decoding resumes at the next keyframe")
        XCTAssertNotNil(processor.process(H264TestStream.deltaFrame()), "and continues with the frames after it")
    }

    /// A keyframe decodes on its own, so loss right before one needs no wait.
    func testLossBeforeAKeyframeDoesNotDropIt() {
        let processor = makeProcessor()
        XCTAssertNotNil(processor.process(H264TestStream.keyframe()))

        XCTAssertNotNil(processor.process(H264TestStream.keyframe(loss: 1)))
        XCTAssertNotNil(processor.process(H264TestStream.deltaFrame()))
    }

    /// Such a stream has one keyframe, at its start: waiting for another froze the
    /// picture for good. From x264 with `open-gop=1`: an I-frame's messages.
    func testAStreamWithoutFurtherKeyframesResumesAtARecoveryPoint() {
        let recoveryPoint = Data([0x06, 0x06, 0x01, 0xC4, 0x80])
        let intraSlice = Data([0x41, 0x88, 0x84, 0x05, 0x7F, 0xE8])
        let bSlice = Data([0x01, 0x9E, 0x61, 0x74, 0x42, 0x3F])
        let predictedSlice = Data([0x41, 0x9A, 0x24, 0x63, 0xE0, 0x7E, 0x04])
        func frame(_ nalus: Data..., loss: UInt16 = 0) -> VideoFrameInput {
            VideoFrameInput(nalus: nalus, isKeyframe: false, loss: loss)
        }
        let processor = makeProcessor()
        XCTAssertNotNil(processor.process(H264TestStream.keyframe()))
        XCTAssertNil(processor.process(frame(predictedSlice, loss: 1)))
        XCTAssertNil(processor.process(frame(predictedSlice)))

        XCTAssertNotNil(processor.process(frame(recoveryPoint, intraSlice)))
        XCTAssertNil(processor.process(frame(bSlice)), "shown before it, and predicted from a frame that was lost")
        XCTAssertNil(processor.process(frame(bSlice)))
        XCTAssertNotNil(processor.process(frame(predictedSlice)))
        XCTAssertNotNil(processor.process(frame(bSlice)))
    }

    func testRecoveryPointMessagesAreToldFromOthers() {
        XCTAssertTrue(H264RecoveryPoint.marks(Data([0x06, 0x06, 0x01, 0xC4, 0x80])))
        XCTAssertTrue(H264RecoveryPoint.marks(Data([0x06, 0x01, 0x02, 0x10, 0x20, 0x06, 0x01, 0xC4, 0x80])), "second")
        XCTAssertFalse(H264RecoveryPoint.marks(Data([0x06, 0x01, 0x02, 0x06, 0x01, 0x80])), "in another's payload")
        XCTAssertFalse(H264RecoveryPoint.marks(Data([0x06, 0xFF, 0x06, 0x01, 0x00, 0x80])), "type 261")
        XCTAssertFalse(H264RecoveryPoint.marks(Data([0x06, 0x05, 0xFF, 0x20, 0x06])), "cut off")
        XCTAssertFalse(H264RecoveryPoint.marks(Data([0x41, 0x06, 0x01, 0xC4, 0x80])), "a slice")
        XCTAssertFalse(H264RecoveryPoint.marks(Data([0x06])))
        XCTAssertFalse(H264RecoveryPoint.marks(Data()))
    }

    func testLossWhileWaitingForAKeyframeKeepsWaiting() {
        let processor = makeProcessor()

        XCTAssertNil(processor.process(H264TestStream.deltaFrame(loss: 2)))
        XCTAssertNil(processor.process(H264TestStream.deltaFrame()))
        XCTAssertNotNil(processor.process(H264TestStream.keyframe()))
    }
}
