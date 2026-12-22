import Foundation
import os

internal struct DualLogger {
    private static let emitSink = DualLoggerSink()

    static var onEmit: (@Sendable (String, String, String) -> Void)? {
        get { emitSink.value }
        set { emitSink.value = newValue }
    }

    private let logger: Logger
    private let category: String

    init(subsystem: String, category: String) {
        self.logger = Logger(subsystem: subsystem, category: category)
        self.category = category
    }

    func debug(_ message: String) {
        logger.debug("\(message, privacy: .public)")
        emit("DEBUG", message)
    }

    func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        emit("INFO", message)
    }

    func warning(_ message: String) {
        logger.warning("\(message, privacy: .public)")
        emit("WARN", message)
    }

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        emit("ERROR", message)
    }

    func fault(_ message: String) {
        logger.fault("\(message, privacy: .public)")
        emit("FAULT", message)
    }

    private func emit(_ level: String, _ message: String) {
        let line = "[\(category)] \(level): \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
        Self.onEmit?(category, level, message)
    }
}

private final class DualLoggerSink: Sendable {
    /// Holds the closure in a struct because a closure must not be the lock's state
    /// itself: `withLock` is generic, so each read would convert the closure and
    /// store it back wrapped in one more, until calling it overflowed the stack.
    private struct State {
        var callback: (@Sendable (String, String, String) -> Void)?
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    var value: (@Sendable (String, String, String) -> Void)? {
        get {
            state.withLock { $0.callback }
        }
        set {
            state.withLock { $0.callback = newValue }
        }
    }
}
