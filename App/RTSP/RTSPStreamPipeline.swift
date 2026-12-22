import CoreMedia
import CoreVideo
import Foundation
import IPCamKit
import os

/// Names one `connect` call. State changes are reported with the connection they
/// belong to, so a change from a connection that has since been cancelled or
/// replaced can be told apart from one about the current connection.
internal struct StreamConnectionID: Hashable, Sendable {
    let rawValue: UInt64

    /// Before the first `connect`.
    static let initial = Self(rawValue: 0)

    func next() -> Self {
        Self(rawValue: rawValue &+ 1)
    }
}

/// The pipeline surface `StreamCoordinator` drives. `RTSPStreamPipeline` is the
/// production conformer; tests substitute a recording fake to exercise retry and
/// demand handling without a camera.
internal protocol StreamPipeline: AnyObject, Sendable {
    /// Called with each decoded frame and the connection it came from, on the
    /// decoder's output thread.
    var onPixelBuffer: (@Sendable (CVPixelBuffer, StreamConnectionID) -> Void)? { get set }
    /// Called with each state change and the connection it belongs to: the ID the
    /// `connect` call that started it returned.
    var onStateChanged: (@Sendable (RTSPStreamPipeline.State, StreamConnectionID) -> Void)? { get set }
    /// Called with a connected stream's video format and the connection it describes.
    var onStreamInfo: (@Sendable (RTSPStreamPipeline.StreamInfo, StreamConnectionID) -> Void)? { get set }
    /// Called with the camera's video frame rate, measured from its frames'
    /// timestamps (`VideoFrameRateEstimator`), when first known and whenever it
    /// changes, and the connection it belongs to; on the frame-consuming task.
    var onVideoFrameRate: (@Sendable (Double, StreamConnectionID) -> Void)? { get set }
    var onAudioPCM: (@Sendable (UnsafePointer<Float>, Int) -> Void)? { get set }

    /// Starts a new connection, replacing any current one, and returns its ID.
    func connect(url: String, credentials: SourceCredentials?) -> StreamConnectionID
    func disconnect()
    func cancelSilently()
}

internal final class RTSPStreamPipeline: StreamPipeline {
    enum State: Equatable, Sendable {
        case idle
        case connecting
        case streaming
        case disconnected
        /// `hostUnreachable`: no connection to the camera's host could be made (see
        /// `failureState(for:afterSetup:)`), as opposed to a camera that answered.
        case error(String, hostUnreachable: Bool = false)
    }

    struct TimeoutError: LocalizedError {
        var errorDescription: String? {
            "Connection timed out after \(Tuning.connectionTimeoutNs / 1_000_000_000) seconds"
        }
    }

    struct StreamStallError: LocalizedError {
        var errorDescription: String? {
            "Stream stalled — no data received for \(Tuning.streamStallTimeoutNs / 1_000_000_000) seconds"
        }
    }

    struct VideoDecodeStallError: LocalizedError {
        var errorDescription: String? {
            let seconds = Tuning.videoDecodeStallTimeoutNs / 1_000_000_000
            return "Video stalled — a keyframe arrived but nothing decoded for \(seconds) seconds"
        }
    }

    struct NoVideoStreamError: LocalizedError {
        var errorDescription: String? {
            "Camera session has no supported video stream"
        }
    }

    struct StreamInfo: Equatable, Sendable {
        /// What the session description says, or nil when it doesn't, until the first
        /// frame; from then on the size of the frames, which a camera can change.
        var width: Int?
        var height: Int?
        let codec: String

        /// Takes the size of a frame, and returns whether it is another one.
        mutating func update(size: CMVideoDimensions) -> Bool {
            let previous = self
            width = Int(size.width)
            height = Int(size.height)
            return self != previous
        }
    }

    var onPixelBuffer: (@Sendable (CVPixelBuffer, StreamConnectionID) -> Void)? {
        get { callbacks.withLock { $0.onPixelBuffer } }
        set { callbacks.withLock { $0.onPixelBuffer = newValue } }
    }

    var onStateChanged: (@Sendable (State, StreamConnectionID) -> Void)? {
        get { callbacks.withLock { $0.onStateChanged } }
        set { callbacks.withLock { $0.onStateChanged = newValue } }
    }

    var onStreamInfo: (@Sendable (StreamInfo, StreamConnectionID) -> Void)? {
        get { callbacks.withLock { $0.onStreamInfo } }
        set { callbacks.withLock { $0.onStreamInfo = newValue } }
    }

    var onVideoFrameRate: (@Sendable (Double, StreamConnectionID) -> Void)? {
        get { callbacks.withLock { $0.onVideoFrameRate } }
        set { callbacks.withLock { $0.onVideoFrameRate = newValue } }
    }

    /// Decoded camera audio as 48 kHz Float32 interleaved stereo PCM, ready for the
    /// virtual-microphone ring. Called from the frame-consuming task (not the main
    /// actor); the pointer is valid only for the duration of the call.
    var onAudioPCM: (@Sendable (UnsafePointer<Float>, Int) -> Void)? {
        get { callbacks.withLock { $0.onAudioPCM } }
        set { callbacks.withLock { $0.onAudioPCM = newValue } }
    }

    private struct Callbacks: Sendable {
        var onPixelBuffer: (@Sendable (CVPixelBuffer, StreamConnectionID) -> Void)?
        var onStateChanged: (@Sendable (State, StreamConnectionID) -> Void)?
        var onStreamInfo: (@Sendable (StreamInfo, StreamConnectionID) -> Void)?
        var onVideoFrameRate: (@Sendable (Double, StreamConnectionID) -> Void)?
        var onAudioPCM: (@Sendable (UnsafePointer<Float>, Int) -> Void)?
    }

    private let callbacks = OSAllocatedUnfairLock<Callbacks>(initialState: Callbacks())
    private let pipelineState = OSAllocatedUnfairLock<State>(initialState: .idle)
    private let streamTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    private let latestConnection = OSAllocatedUnfairLock(initialState: StreamConnectionID.initial)

    var state: State {
        pipelineState.withLock { $0 }
    }

    func connect(url: String, credentials: SourceCredentials?) -> StreamConnectionID {
        // Cancel previous task without firing state callbacks
        cancelStreamTask()

        let connection = latestConnection.withLock { latest in
            latest = latest.next()
            return latest
        }
        setState(.connecting, connection: connection)

        let rtspCredentials: Credentials? = credentials.map {
            Credentials(username: $0.username, password: $0.password)
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runStream(url: url, credentials: rtspCredentials, connection: connection)
        }
        streamTask.withLock {
            $0 = task
        }
        return connection
    }

    /// Disconnect and transition to .disconnected state (fires onStateChanged).
    func disconnect() {
        cancelStreamTask()
        if state != .idle {
            setState(.disconnected, connection: latestConnection.withLock { $0 })
        }
    }

    /// Cancel any active stream without firing state callbacks.
    /// Used during deliberate source switches to avoid spurious retry scheduling.
    func cancelSilently() {
        cancelStreamTask()
    }

    // MARK: - Private

    private func runStream(url: String, credentials: Credentials?, connection: StreamConnectionID) async {
        let session = RTSPClientSession(url: url, credentials: credentials)
        var setUp = false

        do {
            let description = try await connectWithTimeout(session: session)
            setUp = true
            guard !Task.isCancelled else {
                await session.stop()
                return
            }

            guard let video = description.video else {
                throw NoVideoStreamError()
            }

            setState(.streaming, connection: connection)
            Log.rtsp.info("Stream connected: \(video.codec)")

            let watchdog = StreamWatchdog()
            try await watchdog.endingAStall {
                try await self.play(session, video: video, audio: description.audio, watchdog, connection)
            }

            await session.stop()

            if !Task.isCancelled {
                setState(.disconnected, connection: connection)
                Log.rtsp.info("Stream ended normally")
            }
        } catch {
            // A connection cancelled while connecting (a source switch, demand gone)
            // ends with `start()` throwing `CancellationError`: no failure to show or
            // retry, as nothing reports a cancelled connection.
            if !Task.isCancelled {
                setState(Self.failureState(for: error, afterSetup: setUp), connection: connection)
                Log.rtsp.error("Stream error: \(error)")
            }
            await session.stop()
        }
    }

    private func connectWithTimeout(
        session: RTSPClientSession
    ) async throws -> SessionDescription {
        try await Self.withConnectTimeout(nanoseconds: Tuning.connectionTimeoutNs) { try await session.start() }
    }

    private func cancelStreamTask() {
        streamTask.withLock {
            $0?.cancel()
            $0 = nil
        }
    }

    private func setState(_ newValue: State, connection: StreamConnectionID) {
        pipelineState.withLock {
            $0 = newValue
        }
        callbacks.withLock { $0.onStateChanged }?(newValue, connection)
    }

    private func emitPixelBuffer(_ pixelBuffer: CVPixelBuffer, connection: StreamConnectionID) {
        callbacks.withLock { $0.onPixelBuffer }?(pixelBuffer, connection)
    }

    private func emitStreamInfo(_ info: StreamInfo, connection: StreamConnectionID) {
        callbacks.withLock { $0.onStreamInfo }?(info, connection)
    }

    private func emitVideoFrameRate(_ fps: Double, connection: StreamConnectionID) {
        Log.rtsp.info("Camera frame rate: \(String(format: "%.2f", fps)) fps")
        callbacks.withLock { $0.onVideoFrameRate }?(fps, connection)
    }

    private func emitAudioPCM(_ samples: UnsafePointer<Float>, frames: Int) {
        callbacks.withLock { $0.onAudioPCM }?(samples, frames)
    }

}

private extension RTSPStreamPipeline {
    /// What a stream's frames go through: the NAL processor and video decoder, and
    /// the audio decoder when the stream has audio.
    struct FrameStages {
        let processor: NALProcessor
        let video: VideoDecoder
        let audio: AudioDecoder?
    }

    /// Decodes the session's frames until the stream ends, or this task is cancelled.
    func play(
        _ session: RTSPClientSession, video: VideoStream, audio: AudioStream?,
        _ watchdog: StreamWatchdog, _ connection: StreamConnectionID
    ) async throws {
        let decoder = makeVideoDecoder(watchdog: watchdog, connection: connection)
        defer { decoder.tearDown() }
        let audioDecoder = audio.map(makeAudioDecoder)
        defer { audioDecoder?.tearDown() }

        var info = StreamInfo(
            width: video.resolution?.width, height: video.resolution?.height,
            codec: video.codec == .h264 ? "H.264" : "H.265"
        )
        emitStreamInfo(info, connection: connection)

        let stages = FrameStages(processor: makeProcessor(for: video), video: decoder, audio: audioDecoder)
        var frameRate = VideoFrameRateEstimator()
        for try await item in session.frames() {
            if Task.isCancelled { break }
            if case .video(let frame) = item, let fps = frameRate.record(timestamp: frame.timestamp) {
                emitVideoFrameRate(fps, connection: connection)
            }
            guard let size = consumeFrameItem(item, watchdog: watchdog, stages: stages) else { continue }
            if info.update(size: size) { emitStreamInfo(info, connection: connection) }
        }
    }

    func makeProcessor(for video: VideoStream) -> NALProcessor {
        NALProcessor(
            codec: video.codec,
            sps: video.sps ?? Data(),
            pps: video.pps ?? Data(),
            vps: video.vps
        )
    }

    func makeVideoDecoder(watchdog: StreamWatchdog, connection: StreamConnectionID) -> VideoDecoder {
        let decoder = VideoDecoder()
        decoder.onDecodedFrame = { [weak self] pixelBuffer in
            watchdog.markFrameDecoded()
            self?.emitPixelBuffer(pixelBuffer, connection: connection)
        }
        return decoder
    }

    func makeAudioDecoder(_ audio: AudioStream) -> AudioDecoder {
        Log.rtsp.info("Audio stream: \(String(describing: audio.codec)) @\(audio.sampleRate)Hz")
        let decoder = AudioDecoder(stream: audio)
        decoder.onPCM = { [weak self] samples, frames in self?.emitAudioPCM(samples, frames: frames) }
        return decoder
    }

    /// Returns the size of the picture, for a video frame that is decoded.
    func consumeFrameItem(
        _ item: PublicCodecItem, watchdog: StreamWatchdog, stages: FrameStages
    ) -> CMVideoDimensions? {
        switch item {
        case .video(let frame):
            watchdog.markFrameReceived(isKeyframe: frame.isKeyframe)
            guard let processed = stages.processor.process(frame) else { return nil }
            stages.video.updateFormatDescription(processed.formatDescription, isKeyframe: processed.isKeyframe)
            stages.video.decode(processed, displayTime: frame.timestamp)
            return CMVideoFormatDescriptionGetDimensions(processed.formatDescription)
        case .audio(let frame):
            stages.audio?.decode(frame)
            return nil
        default:
            return nil
        }
    }
}

// MARK: - Connect Timeout

extension RTSPStreamPipeline {
    /// Run `start`, failing with `TimeoutError` once `timeoutNs` passes. Whichever
    /// comes first, `start`'s result or the timeout, is the result, and the other is
    /// cancelled, as `start` is when the caller is cancelled. IPCamKit's
    /// `RTSPClientSession.start()` ends at once when cancelled: it closes the
    /// connection, as `stop()` does, and throws `CancellationError`. So the limit
    /// holds, and a source switch doesn't leave a connect to the old camera running.
    /// After a timeout the result is `TimeoutError`, whatever `start` returns or
    /// throws afterwards.
    static func withConnectTimeout<Value: Sendable>(
        nanoseconds timeoutNs: UInt64,
        start: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { try await start() }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNs)
                throw TimeoutError()
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw TimeoutError() }
            return value
        }
    }
}
