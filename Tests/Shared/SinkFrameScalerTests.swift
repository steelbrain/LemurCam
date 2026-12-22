import CoreMedia
import CoreVideo
@testable import LemurCam
import XCTest

/// The scaled picture keeps its proportions, also when the camera's pixels aren't
/// square: a recorder's 960x1080 picture of a 16:9 scene came out at half its width,
/// between black bars.
internal final class SinkFrameScalerTests: XCTestCase {
    /// How much of the middle row and of the middle column is picture (white) and not
    /// a black bar, when a white frame is scaled to 1080p.
    private func pictureSize(
        ofFrame size: (Int, Int), pixelAspectRatio: (Int, Int)?
    ) throws -> (width: Int, height: Int) {
        let scaler = try XCTUnwrap(SinkFrameScaler(resolution: .hd1080))
        let frame = try TestPixelBuffer.make(width: size.0, height: size.1, pixelAspectRatio: pixelAspectRatio)
        let sample = try XCTUnwrap(scaler.scale(frame, presentationTime: .zero))
        let output = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
        XCTAssertEqual(CVPixelBufferGetWidth(output), 1920)
        XCTAssertEqual(CVPixelBufferGetHeight(output), 1080)
        XCTAssertTrue(PixelAspectRatio.isSquare(in: output))
        let columns = try (0..<1920).filter { try TestPixelBuffer.luma(of: output, column: $0, row: 540) > 125 }
        let rows = try (0..<1080).filter { try TestPixelBuffer.luma(of: output, column: 960, row: $0) > 125 }
        return (columns.count, rows.count)
    }

    func testAFrameWithSquarePixelsKeepsItsProportions() throws {
        for ratio in [nil, (1, 1)] {
            let wide = try pictureSize(ofFrame: (1280, 720), pixelAspectRatio: ratio)
            XCTAssertEqual(wide.width, 1920)
            XCTAssertEqual(wide.height, 1080)
            let narrow = try pictureSize(ofFrame: (640, 480), pixelAspectRatio: ratio)
            XCTAssertEqual(narrow.width, 1440, accuracy: 2)
            XCTAssertEqual(narrow.height, 1080)
        }
    }

    func testAFrameWithWidePixelsIsNotSqueezed() throws {
        let halfWidth = try pictureSize(ofFrame: (960, 1080), pixelAspectRatio: (2, 1))
        XCTAssertEqual(halfWidth.width, 1920)
        XCTAssertEqual(halfWidth.height, 1080)
        // 4CIF, a 4:3 picture.
        let standard = try pictureSize(ofFrame: (704, 576), pixelAspectRatio: (12, 11))
        XCTAssertEqual(standard.width, 1440, accuracy: 2)
        XCTAssertEqual(standard.height, 1080)
    }
}
