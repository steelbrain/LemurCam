@testable import LemurCam
import XCTest

/// What is shown for a camera whose stream is over: one switched away from, whose
/// status nothing updated any more, and one whose stream failed, whose last frame could
/// still reach the preview and cover the error.
@MainActor
internal final class StreamCoordinatorOldCameraTests: XCTestCase {
    private var fixture: CoordinatorHarness?

    override func setUp() async throws {
        try await super.setUp()
        fixture = CoordinatorHarness()
    }

    override func tearDown() async throws {
        fixture?.cleanUp()
        fixture = nil
        try await super.tearDown()
    }

    func testTheCameraSwitchedAwayFromIsNoLongerShownAsConnected() async throws {
        let harness = try XCTUnwrap(fixture)
        let front = try XCTUnwrap(harness.addRTSP("front"))
        let back = try XCTUnwrap(harness.addRTSP("back"))
        await connect(front, in: harness)

        harness.manager.setActiveSource(id: back)
        XCTAssertEqual(harness.status(front), .disconnected)

        await connect(back, in: harness)
        harness.manager.setActiveSource(id: nil)
        XCTAssertEqual(harness.status(back), .disconnected, "None picked")
    }

    func testTheCameraSwitchedAwayFromKeepsNoErrorOrReconnect() async throws {
        let harness = try XCTUnwrap(fixture)
        let front = try XCTUnwrap(harness.addRTSP("front"))
        let back = try XCTUnwrap(harness.addRTSP("back"))
        await connect(front, in: harness)
        harness.pipeline.emit(.error("dropped"))
        let failed = await waitUntil { harness.status(front) == .reconnecting }
        XCTAssertTrue(failed)
        XCTAssertNotNil(harness.manager.errorMessages[front])

        harness.manager.setActiveSource(id: back)

        XCTAssertEqual(harness.status(front), .disconnected)
        XCTAssertNil(harness.manager.errorMessages[front])
    }

    func testALateFrameDoesNotCoverTheErrorOfAFailedStream() async throws {
        let harness = try XCTUnwrap(fixture)
        let camera = try XCTUnwrap(harness.addRTSP("front"))
        let preview = harness.coordinator.previewStore
        await connect(camera, in: harness)
        harness.pipeline.emit(.error("dropped"))
        let failed = await waitUntil { harness.status(camera) == .reconnecting }
        XCTAssertTrue(failed)

        try harness.deliverDecodedFrames(Tuning.jitterBufferPrimingThreshold)
        let shown = await waitUntil(timeout: 0.5) { preview.latestFrame != nil }

        XCTAssertFalse(shown)
        XCTAssertFalse(harness.coordinator.isForwardingCameraFrames)
    }

    private func connect(_ camera: UUID, in harness: CoordinatorHarness) async {
        harness.coordinator.previewStore.isPreviewEnabled = true
        harness.pipeline.emit(.streaming)
        let connected = await waitUntil { harness.status(camera) == .connected }
        XCTAssertTrue(connected)
    }
}
