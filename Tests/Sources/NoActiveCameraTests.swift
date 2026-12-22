@testable import LemurCam
import XCTest

/// "None" picked as the active camera, across launches. `load()` reads the active camera
/// from `UserDefaults.standard`, so the original value is saved and restored to keep the
/// host app's real state untouched.
@MainActor
internal final class NoActiveCameraTests: XCTestCase {
    private var tempURL: URL?
    private var manager: SourceManager?
    private var savedActiveID: String?

    override func setUp() async throws {
        try await super.setUp()
        savedActiveID = UserDefaults.standard.string(forKey: LemurCamConfig.activeSourceKey)
        tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("sources.json")
        guard let tempURL else { return }
        // An in-memory store stands in for the Keychain, so the real one is never touched.
        manager = SourceManager(storage: SourceStorage(fileURL: tempURL), keychain: InMemoryCredentialStore())
    }

    override func tearDown() async throws {
        if let savedActiveID {
            UserDefaults.standard.set(savedActiveID, forKey: LemurCamConfig.activeSourceKey)
        } else {
            UserDefaults.standard.removeObject(forKey: LemurCamConfig.activeSourceKey)
        }
        if let tempURL {
            try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent())
        }
        try await super.tearDown()
    }

    private func seed(_ sources: [CameraSource]) throws {
        let url = try XCTUnwrap(tempURL)
        SourceStorage(fileURL: url).save(sources)
    }

    /// Picking "None" removed the stored value, which `load()` read as "never picked":
    /// the first camera was active again after a relaunch.
    func testNoActiveCameraIsKeptAcrossLaunches() throws {
        let sourceManager = try XCTUnwrap(manager)
        let url = try XCTUnwrap(tempURL)
        try seed([CameraSource(name: "A", sourceType: .rtsp(RTSPSourceInfo(url: "rtsp://a")))])
        UserDefaults.standard.removeObject(forKey: LemurCamConfig.activeSourceKey)
        sourceManager.load()
        XCTAssertNotNil(sourceManager.activeSourceID)

        sourceManager.setActiveSource(id: nil)
        let relaunched = SourceManager(storage: SourceStorage(fileURL: url), keychain: InMemoryCredentialStore())
        relaunched.load()

        XCTAssertEqual(relaunched.sources.count, 1)
        XCTAssertNil(relaunched.activeSourceID)
    }

    /// Removing the last camera leaves none active too; the next one added is.
    func testACameraAddedAfterRemovingTheLastOneIsActive() throws {
        let sourceManager = try XCTUnwrap(manager)
        let url = try XCTUnwrap(tempURL)
        try sourceManager.addSource(name: "A", sourceType: .rtsp(RTSPSourceInfo(url: "rtsp://a")))
        try sourceManager.removeSource(id: XCTUnwrap(sourceManager.sources.first).id)

        let relaunched = SourceManager(storage: SourceStorage(fileURL: url), keychain: InMemoryCredentialStore())
        relaunched.load()
        XCTAssertNil(relaunched.activeSourceID)
        try relaunched.addSource(name: "B", sourceType: .rtsp(RTSPSourceInfo(url: "rtsp://b")))

        XCTAssertEqual(relaunched.activeSourceID, relaunched.sources.first?.id)
    }

    /// The active camera's entry is damaged. The first of the others took its place, so a
    /// call showed a camera the user hadn't picked, and nothing said why.
    func testNoCameraStandsInForADamagedActiveOne() throws {
        let sourceManager = try XCTUnwrap(manager)
        let url = try XCTUnwrap(tempURL)
        try seed(["Bedroom", "Porch"].map {
            CameraSource(name: $0, sourceType: .rtsp(RTSPSourceInfo(url: "rtsp://\($0.lowercased())")))
        })
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        let porch = try XCTUnwrap(entries[1]["id"] as? String)
        entries[1]["sourceType"] = "damaged"
        try JSONSerialization.data(withJSONObject: entries).write(to: url)
        UserDefaults.standard.set(porch, forKey: LemurCamConfig.activeSourceKey)

        sourceManager.load()

        XCTAssertEqual(sourceManager.sources.map(\.name), ["Bedroom"])
        XCTAssertNil(sourceManager.activeSourceID)
        XCTAssertEqual(sourceManager.saveProblemMessage?.hasPrefix("One of your saved cameras is damaged"), true)
    }
}
