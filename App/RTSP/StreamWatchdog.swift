import Foundation
import os

/// Tracks a stream's progress for the stall check: when the last video frame arrived,
/// and since when a keyframe has been waiting for the decoder to produce a picture.
/// Frames are marked on the frame loop and decodes on VideoToolbox's output thread,
/// hence the lock. Times are uptime nanoseconds, passed in by tests.
internal final class StreamWatchdog: Sendable {
    enum Stall: Equatable, Sendable {
        /// No video frame arrived within `Tuning.streamStallTimeoutNs`.
        case noData
        /// A keyframe arrived, but no frame decoded within
        /// `Tuning.videoDecodeStallTimeoutNs` of it: the decoder session or the format
        /// description failed. Packets alone would keep the status at "streaming"
        /// with the picture frozen. Waiting for a keyframe (at stream start, or after
        /// packet loss) never counts: with long keyframe intervals that is normal.
        case noDecodedVideo

        var error: any Error {
            switch self {
            case .noData: return RTSPStreamPipeline.StreamStallError()
            case .noDecodedVideo: return RTSPStreamPipeline.VideoDecodeStallError()
            }
        }
    }

    private struct State: Sendable {
        var lastFrame: UInt64
        /// When the oldest keyframe still waiting for a decoded picture arrived; nil
        /// once the decoder produced a frame after it.
        var undecodedKeyframeSince: UInt64?
        var stall: Stall?
    }

    private let state: OSAllocatedUnfairLock<State>

    /// The data clock starts now: a stream that never sends a frame counts from here.
    init(now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        state = OSAllocatedUnfairLock(initialState: State(lastFrame: now))
    }

    /// The stall the last `checkForStall` found, if any. Once found it stays.
    var stall: Stall? {
        state.withLock { $0.stall }
    }

    /// A video frame arrived. A keyframe starts the decode clock unless an earlier
    /// keyframe is already waiting for a decoded picture.
    func markFrameReceived(isKeyframe: Bool = false, now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        state.withLock { state in
            state.lastFrame = max(state.lastFrame, now)
            if isKeyframe, state.undecodedKeyframeSince == nil {
                state.undecodedKeyframeSince = now
            }
        }
    }

    /// The decoder produced a picture, so it is working: stop the decode clock.
    func markFrameDecoded() {
        state.withLock { $0.undecodedKeyframeSince = nil }
    }

    /// Record and return a stall, or nil while the stream is progressing. A missing
    /// frame flow is reported first: without frames there is nothing to decode.
    func checkForStall(
        now: UInt64 = DispatchTime.now().uptimeNanoseconds,
        dataTimeout: UInt64 = Tuning.streamStallTimeoutNs,
        decodeTimeout: UInt64 = Tuning.videoDecodeStallTimeoutNs
    ) -> Stall? {
        state.withLock { state in
            guard state.stall == nil else { return state.stall }
            // A mark can land between reading `now` and taking the lock, so a
            // timestamp may be later than `now`; count that as no time passed.
            func elapsed(since time: UInt64) -> UInt64 { now > time ? now - time : 0 }
            if elapsed(since: state.lastFrame) >= dataTimeout {
                state.stall = .noData
            } else if let keyframeAt = state.undecodedKeyframeSince, elapsed(since: keyframeAt) >= decodeTimeout {
                state.stall = .noDecodedVideo
            }
            return state.stall
        }
    }

    /// Nanoseconds until a stall could next be found: the earliest moment `checkForStall`
    /// can find one if nothing more arrives. Never longer than the shorter timeout, since
    /// a keyframe can start the decode clock meanwhile.
    func timeUntilNextCheck(
        now: UInt64 = DispatchTime.now().uptimeNanoseconds,
        dataTimeout: UInt64 = Tuning.streamStallTimeoutNs,
        decodeTimeout: UInt64 = Tuning.videoDecodeStallTimeoutNs
    ) -> UInt64 {
        state.withLock { state in
            var next = min(state.lastFrame + dataTimeout, now + min(dataTimeout, decodeTimeout))
            if let keyframeAt = state.undecodedKeyframeSince { next = min(next, keyframeAt + decodeTimeout) }
            return next > now ? next - now : 0
        }
    }
}

extension StreamWatchdog {
    /// Runs `operation` until it ends or the stream stalls. A stall cancels it and is
    /// thrown at once. Checking only every 10 s, and closing the session politely (which
    /// waits for the camera's answer) before saying so, left a camera that lost power
    /// shown as connected for up to 25 s.
    func endingAStall(
        dataTimeout: UInt64 = Tuning.streamStallTimeoutNs,
        decodeTimeout: UInt64 = Tuning.videoDecodeStallTimeoutNs,
        _ operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                while true {
                    let wait = self.timeUntilNextCheck(dataTimeout: dataTimeout, decodeTimeout: decodeTimeout)
                    try await Task.sleep(nanoseconds: wait)
                    guard let stall = self.checkForStall(dataTimeout: dataTimeout, decodeTimeout: decodeTimeout)
                    else { continue }
                    Log.rtsp.warning("Stream watchdog: \(stall.error.localizedDescription)")
                    throw stall.error
                }
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }
}
