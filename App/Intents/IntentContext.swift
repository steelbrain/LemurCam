/// Where App Intents find the running app's state. Intents can't use
/// `NSApp.delegate as? AppDelegate`: with `@NSApplicationDelegateAdaptor`, SwiftUI
/// installs its own delegate object, so that cast is always nil.
@MainActor
internal enum IntentContext {
    private static let launch = LaunchGate<SourceManager>()

    /// The app's live source manager, with the saved cameras loaded. Shortcuts opens
    /// LemurCam to run an action, and the action runs on the main actor before
    /// `applicationDidFinishLaunching`: it found no cameras, and Switch Camera did
    /// nothing without saying so. So this waits for the launch to finish.
    static func sourceManager() async -> SourceManager {
        await launch.value()
    }

    static func launchFinished(with sourceManager: SourceManager) {
        launch.open(with: sourceManager)
    }
}

/// Holds back whoever asks for its value until there is one.
@MainActor
internal final class LaunchGate<Value: Sendable> {
    private var opened: Value?
    private var waiting: [CheckedContinuation<Value, Never>] = []

    func value() async -> Value {
        if let opened { return opened }
        return await withCheckedContinuation { waiting.append($0) }
    }

    func open(with value: Value) {
        opened = value
        waiting.forEach { $0.resume(returning: value) }
        waiting = []
    }
}
