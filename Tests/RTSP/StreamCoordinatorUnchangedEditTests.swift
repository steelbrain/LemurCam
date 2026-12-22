@testable import LemurCam
import XCTest

/// Saving the edit form with nothing about the connection changed: a new name, or just
/// Save. It cut the picture of a running call for the seconds a reconnect takes.
@MainActor
internal final class StreamCoordinatorUnchangedEditTests: XCTestCase {
    private var fixture: CoordinatorHarness?
    private let address = SourceType.rtsp(RTSPSourceInfo(url: "rtsp://front"))
    private let login = SourceCredentials(username: "viewer", password: "pw")

    override func setUp() async throws {
        try await super.setUp()
        fixture = CoordinatorHarness()
    }

    override func tearDown() async throws {
        fixture?.cleanUp()
        fixture = nil
        try await super.tearDown()
    }

    private func save(
        _ name: String, _ type: SourceType, _ credentials: SourceCredentials?, in harness: CoordinatorHarness
    ) throws {
        let id = try XCTUnwrap(harness.manager.activeSourceID)
        try harness.manager.updateSource(id: id, name: name, sourceType: type, credentials: credentials)
    }

    func testARunningStreamGoesOnWhenItsConnectionIsUnchanged() async throws {
        let harness = try XCTUnwrap(fixture)
        let camera = try XCTUnwrap(harness.addRTSP("front"))
        try save("front", address, login, in: harness)
        harness.coordinator.previewStore.isPreviewEnabled = true
        harness.pipeline.emit(.streaming)
        let connected = await waitUntil { harness.manager.connectionStatuses[camera] == .connected }
        XCTAssertTrue(connected)
        let connects = harness.pipeline.connectedURLs.count

        try save("Front door", address, login, in: harness)
        try save("Front door", address, login, in: harness)

        XCTAssertEqual(harness.manager.sources.first?.name, "Front door")
        XCTAssertEqual(harness.pipeline.connectedURLs.count, connects)

        let changed = SourceCredentials(username: "viewer", password: "new-pw")
        try save("Front door", address, changed, in: harness)
        XCTAssertEqual(harness.pipeline.connectedURLs.count, connects + 1, "another password")
        XCTAssertEqual(harness.pipeline.connectedCredentials.last, changed)
    }

    /// Save is also how a user tries a camera again.
    func testACameraThatIsNotConnectedIsTriedAgain() async throws {
        let harness = try XCTUnwrap(fixture)
        let camera = try XCTUnwrap(harness.addRTSP("front"))
        harness.coordinator.previewStore.isPreviewEnabled = true
        harness.pipeline.emit(.error("refused"))
        let failed = await waitUntil { harness.manager.errorMessages[camera] != nil }
        XCTAssertTrue(failed)
        let connects = harness.pipeline.connectedURLs.count

        try save("front", address, nil, in: harness)
        XCTAssertEqual(harness.pipeline.connectedURLs.count, connects + 1)
    }
}
