import CoreMedia
@testable import LemurCam
import XCTest

/// The resolution shown was the session description's for as long as the stream ran:
/// none for a camera that doesn't put it there, and the old one after a change.
internal final class StreamInfoSizeTests: XCTestCase {
    func testTheSizeShownFollowsTheFrames() {
        var info = RTSPStreamPipeline.StreamInfo(width: nil, height: nil, codec: "H.264")
        XCTAssertTrue(info.update(size: CMVideoDimensions(width: 640, height: 360)))
        XCTAssertFalse(info.update(size: CMVideoDimensions(width: 640, height: 360)), "nothing new to show")
        XCTAssertTrue(info.update(size: CMVideoDimensions(width: 1280, height: 720)))
        XCTAssertEqual(info, .init(width: 1280, height: 720, codec: "H.264"))
    }
}
