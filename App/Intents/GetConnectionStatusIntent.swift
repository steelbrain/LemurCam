import AppIntents
import Foundation

internal struct GetConnectionStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Connection Status"
    static let description: IntentDescription = "Get the connection status of a LemurCam camera source"
    static let openAppWhenRun = false

    @Parameter(title: "Camera")
    var camera: CameraEntity

    func perform() async -> some IntentResult & ReturnsValue<String> {
        .result(value: await Self.statusText(for: camera.id, in: IntentContext.sourceManager()))
    }

    @MainActor
    static func statusText(for cameraID: UUID, in sourceManager: SourceManager) -> String {
        let label = sourceManager.connectionStatuses[cameraID]?.rawValue ?? "Unknown"
        if let error = sourceManager.errorMessages[cameraID] {
            return "\(label): \(error)"
        }
        return label
    }
}
