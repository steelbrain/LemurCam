import CoreVideo
import os

/// Thread-safe jitter buffer that smooths bursty frame delivery from IP cameras.
///
/// IP cameras stall for ~300-400ms during keyframe encoding, creating visible
/// stutters. This buffer accumulates frames during bursts and drains them at a
/// steady rate, absorbing timing gaps. The rate is the camera's own frame rate once
/// it is measured (`setDrainRate(_:)`), so every frame of a 60 fps camera goes out.
/// How much it holds is the Video Buffer setting (`setVideoBuffer(_:)`). With the
/// setting off it holds nothing: each frame goes on as soon as it is enqueued, and
/// the camera's pauses and bursts reach the virtual camera as they come.
internal final class JitterBuffer: Sendable {
    private struct State: Sendable {
        var buffer: [SendablePixelBuffer] = []
        var lastFrame: SendablePixelBuffer?
        var drainTimer: DispatchSourceTimer?
        /// Frames are being sent on: the drain timer was armed once enough frames
        /// were held, or, with no buffer, a frame came since the last reset.
        var isPrimed = false
        var sizing: JitterBufferSizing
        var depthTracker: JitterDepthTracker
        var refill = JitterRefill()
        /// When the drain timer last fired, or was armed if it hasn't since.
        var lastTick = DispatchTime.now()
    }

    private let state: OSAllocatedUnfairLock<State>

    private let drainQueue = DispatchQueue(
        label: "com.steelbrain.LemurCam.jitterDrain", qos: .userInteractive
    )
    private let onDrain: @Sendable (CVPixelBuffer) -> Void
    private let catchUpWindowTicks: Int?

    /// - Parameters:
    ///   - videoBuffer: how much video to hold until `setVideoBuffer(_:)` says otherwise.
    ///   - catchUpWindowTicks: drain ticks per catch-up window (see
    ///     `JitterDepthTracker`) at any drain rate; tests pass a short one. Nil sizes
    ///     it from `Tuning.jitterBufferCatchUpWindow` at the drain rate.
    init(
        videoBuffer: VideoBufferSetting = .defaultValue,
        catchUpWindowTicks: Int? = nil,
        onDrain: @escaping @Sendable (CVPixelBuffer) -> Void
    ) {
        let sizing = JitterBufferSizing(
            drainFPS: Tuning.jitterBufferDefaultDrainFPS, videoBuffer: videoBuffer,
            catchUpWindowTicks: catchUpWindowTicks
        )
        self.state = OSAllocatedUnfairLock(
            initialState: State(sizing: sizing, depthTracker: Self.depthTracker(for: sizing))
        )
        self.onDrain = onDrain
        self.catchUpWindowTicks = catchUpWindowTicks
    }

    deinit {
        state.withLock {
            $0.drainTimer?.cancel()
            $0.drainTimer = nil
        }
    }

    /// Enqueue a decoded frame. Called from the VTDecompression callback thread.
    func enqueue(_ pixelBuffer: CVPixelBuffer) {
        let frame = SendablePixelBuffer(pixelBuffer)
        let passesThrough = state.withLock {
            if $0.buffer.count >= $0.sizing.capacity {
                $0.buffer.removeFirst($0.buffer.count - $0.sizing.capacity + 1)
            }
            $0.buffer.append(frame)
            if $0.sizing.passesThrough {
                $0.isPrimed = true
                return true
            }

            // Prime and arm the drain timer while still holding the lock so the timer
            // mutation is serialized with `reset()`. `enqueue` runs on the decode thread
            // and `reset()` on the main actor; both touch `drainTimer`, so the priming
            // decision and the timer start must be atomic with respect to a reset that
            // could otherwise clear `isPrimed`/`drainTimer` in between.
            primeIfReady(&$0)
            return false
        }
        // With no buffer the frame goes on now, from the drain queue like a drained
        // one. Only the newest frame is held, so a queue that falls behind sends the
        // newest frame, not an older one late.
        if passesThrough {
            drainQueue.async { [weak self] in self?.passOn() }
        }
    }

    /// Drain at `fps` from now on (held to `Tuning.jitterBufferMinDrainFPS`...
    /// `jitterBufferMaxDrainFPS`): the camera's frame rate, as measured from its
    /// frames' timestamps. The capacity, priming threshold and catch-up window scale
    /// with it (`JitterBufferSizing`). A running drain timer goes on at the new
    /// interval from its last tick, and the catch-up window goes on counting: starting
    /// both over with each change held frames up, and a camera whose rate changed often
    /// kept the delay that built up. Frames beyond the new capacity are dropped, oldest
    /// first.
    func setDrainRate(_ fps: Double) {
        state.withLock { state in
            let sizing = JitterBufferSizing(
                drainFPS: fps, videoBuffer: state.sizing.videoBuffer, catchUpWindowTicks: catchUpWindowTicks
            )
            guard sizing != state.sizing else { return }
            state.sizing = sizing
            state.depthTracker.retarget(windowTicks: sizing.catchUpWindowTicks, targetDepth: sizing.primingThreshold)
            if state.buffer.count > sizing.capacity {
                state.buffer.removeFirst(state.buffer.count - sizing.capacity)
            }
            if state.drainTimer != nil {
                state.drainTimer?.cancel()
                state.drainTimer = makeDrainTimer(interval: sizing.drainInterval, after: state.lastTick)
            } else {
                primeIfReady(&state)
            }
        }
    }

    /// Hold `setting` of video from now on: the Video Buffer setting. It applies to
    /// the frames already held. Less keeps the newest frames the new setting holds,
    /// dropping older ones, and goes on draining; more stops sending until the
    /// buffer holds the new amount. Off drops the held frames, all older than the
    /// next one, and sends each frame on as it comes from then on.
    func setVideoBuffer(_ setting: VideoBufferSetting) {
        state.withLock { state in
            guard setting != state.sizing.videoBuffer else { return }
            let sizing = JitterBufferSizing(
                drainFPS: state.sizing.drainFPS, videoBuffer: setting, catchUpWindowTicks: catchUpWindowTicks
            )
            state.sizing = sizing
            state.depthTracker = Self.depthTracker(for: sizing)
            state.drainTimer?.cancel()
            state.drainTimer = nil
            if sizing.passesThrough {
                // Still sending on if it was: `isPrimed` stays as it is.
                state.buffer.removeAll()
                return
            }
            if state.buffer.count > sizing.primingThreshold {
                state.buffer.removeFirst(state.buffer.count - sizing.primingThreshold)
            }
            state.isPrimed = false
            state.refill = JitterRefill()
            primeIfReady(&state)
        }
    }

    /// The rate the buffer drains at.
    var drainRate: Double {
        state.withLock { $0.sizing.drainFPS }
    }

    /// How much video the buffer holds.
    var videoBuffer: VideoBufferSetting {
        state.withLock { $0.sizing.videoBuffer }
    }

    /// Whether frames are being sent on: the drain timer runs, re-sending the last
    /// frame when none is queued, or, with no buffer, a frame came since the last reset.
    var isDraining: Bool {
        state.withLock { $0.drainTimer != nil || ($0.sizing.passesThrough && $0.isPrimed) }
    }

    /// Clear the buffer and stop draining. Called on stream stop/reconnect.
    func reset() {
        state.withLock {
            $0.drainTimer?.cancel()
            $0.drainTimer = nil
            $0.buffer.removeAll()
            $0.lastFrame = nil
            $0.isPrimed = false
            $0.refill = JitterRefill()
            $0.depthTracker.reset()
        }
    }

    // MARK: - Private

    private static func depthTracker(for sizing: JitterBufferSizing) -> JitterDepthTracker {
        JitterDepthTracker(windowTicks: sizing.catchUpWindowTicks, targetDepth: sizing.primingThreshold)
    }

    /// Start draining once enough frames are held. Called under the lock, so the
    /// priming decision and the timer start are atomic with respect to `reset()`.
    /// With no buffer there is no timer to start.
    private func primeIfReady(_ state: inout State) {
        guard !state.sizing.passesThrough, !state.isPrimed,
              state.buffer.count >= state.sizing.primingThreshold else { return }
        state.isPrimed = true
        state.drainTimer?.cancel()
        state.lastTick = .now()
        state.drainTimer = makeDrainTimer(interval: state.sizing.drainInterval, after: state.lastTick)
    }

    /// A timer that first fires one `interval` after `lastTick`, or now if that passed.
    private func makeDrainTimer(interval: TimeInterval, after lastTick: DispatchTime) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: drainQueue)
        timer.schedule(
            deadline: max(.now(), lastTick + interval),
            repeating: interval,
            leeway: .milliseconds(Tuning.jitterBufferTimerLeewayMs)
        )
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.resume()
        return timer
    }

    private func drain() {
        let frame: SendablePixelBuffer? = state.withLock {
            // A tick already under way when `setVideoBuffer` turned the buffer off and
            // cancelled the timer: frames now go on through `passOn`.
            guard !$0.sizing.passesThrough else { return nil }
            $0.lastTick = .now()
            let waits = $0.refill.repeatsLastFrame(held: $0.buffer.count, target: $0.sizing.primingThreshold)
            let next = waits ? nil : $0.buffer.first
            if next != nil {
                $0.buffer.removeFirst()
            }
            // Catch up: drop the oldest frames a whole window showed were never needed.
            let excess = $0.depthTracker.recordDrain(depth: $0.buffer.count)
            if excess > 0 {
                $0.buffer.removeFirst(excess)
            }
            if let next {
                $0.lastFrame = next
                return next
            }
            return $0.lastFrame
        }

        if let frame {
            frame.withValue(onDrain)
        }
    }

    /// Send on the frame `enqueue` just held, with no buffer. Sends nothing when a
    /// reset or a change of setting came first, or an earlier call already sent the
    /// newest frame.
    private func passOn() {
        let frame: SendablePixelBuffer? = state.withLock {
            guard $0.sizing.passesThrough, !$0.buffer.isEmpty else { return nil }
            let next = $0.buffer.removeFirst()
            $0.lastFrame = next
            return next
        }

        if let frame {
            frame.withValue(onDrain)
        }
    }
}

/// Fills the jitter buffer up again after it ran empty. Frames lost on the way (a lost
/// packet costs all of them up to the next keyframe), unlike late ones, don't arrive
/// after all, so the buffer stayed empty from then on and every late frame showed. It
/// can only fill while it sends fewer frames than it gets, so some drain ticks send the
/// last frame again; not a run of them, which would freeze the picture once more.
internal struct JitterRefill: Sendable {
    /// Ticks since the last one that added a frame; nil while the buffer isn't filling.
    private var ticks: Int?

    /// Whether a drain tick that finds `held` frames leaves them and sends the last one
    /// again, on the way to `target` frames held after a tick, as after the first fill.
    mutating func repeatsLastFrame(held: Int, target: Int) -> Bool {
        guard held > 0 else {
            ticks = 0
            return true
        }
        guard let sinceRepeat = ticks, held <= target else {
            ticks = nil
            return false
        }
        let repeats = sinceRepeat + 1 >= Tuning.jitterBufferRefillTicks
        ticks = repeats ? 0 : sinceRepeat + 1
        return repeats
    }
}

/// Decides when the jitter buffer can drop frames it does not need. The buffer drains
/// one frame per tick while a camera at the drain rate delivers one per tick, so after
/// a burst (a network hiccup, a long stall) it stays as deep as the burst left it and
/// the extra latency, up to the full capacity, never goes away. The tracker records
/// the lowest depth over a window of drain ticks. If that lowest depth stayed above
/// `targetDepth`, the frames above it were never needed to ride out a stall, so the
/// excess is dropped. A window in which the depth fell to the target or below (a
/// keyframe stall drained it) drops nothing.
internal struct JitterDepthTracker: Sendable {
    private(set) var windowTicks: Int
    private(set) var targetDepth: Int
    private var ticks = 0
    private var lowestDepth = Int.max

    init(windowTicks: Int, targetDepth: Int) {
        self.windowTicks = max(1, windowTicks)
        self.targetDepth = targetDepth
    }

    /// Record the depth left after one drain tick. Returns how many of the oldest
    /// frames to drop now: non-zero only at the end of a window.
    mutating func recordDrain(depth: Int) -> Int {
        lowestDepth = min(lowestDepth, depth)
        ticks += 1
        guard ticks >= windowTicks else { return 0 }
        let excess = max(0, lowestDepth - targetDepth)
        reset()
        return excess
    }

    /// Judge the window under way, and those after it, by these sizes.
    mutating func retarget(windowTicks: Int, targetDepth: Int) {
        self.windowTicks = max(1, windowTicks)
        self.targetDepth = targetDepth
    }

    mutating func reset() {
        ticks = 0
        lowestDepth = .max
    }
}
