/// Measures a camera's frame rate from its video frames' timestamps, which IPCamKit
/// derives from the RTP timestamp the camera gives each frame. The jitter buffer
/// drains at this rate. Arrival times would not do: a camera stalls while it encodes
/// a keyframe and then sends a burst, and the network adds its own jitter.
///
/// Over the last `Tuning.frameRateWindowFrames` frames, in time order (so frames
/// sent out of order, B-frames, don't matter), the rate is the number of frame
/// intervals divided by the time they span. A gap counts as as many intervals as
/// typical gaps fit in it, so a lost frame (a double gap) doesn't lower the rate, and
/// one stamped late (a long gap, then a very short one) doesn't raise it; the
/// typical gap is the mean of the middle half of the gaps, so neither lost frames nor
/// a camera that stamps frames a little early and late skews it. Pure, for one
/// connection; the pipeline keeps one per stream.
internal struct VideoFrameRateEstimator: Sendable {
    /// Timestamps (seconds) of the frames in the window, in arrival order.
    private var timestamps: [Double] = []
    /// The rate last reported; nil until there is one.
    private(set) var reportedRate: Double?
    /// What was measured when `reportedRate` was reported, before rounding. Changes
    /// are judged against this: near the edge where the rounding goes to the next
    /// whole number, a rate that barely moves rounds to one, then the other.
    private var measuredAtReport = 0.0
    /// Frames in a row that measured a rate to report.
    private var changedFrames = 0

    /// Record a video frame's timestamp, in seconds. Returns the camera's frame rate
    /// when it is first known (after `Tuning.frameRateMinimumFrames` frames), and
    /// again whenever it moves by more than `Tuning.frameRateChangeThreshold`, or by
    /// more than `Tuning.frameRateSettledChangeThreshold` once a whole window of
    /// frames refines it, for `Tuning.frameRateConfirmationFrames` frames in a row;
    /// nil otherwise.
    mutating func record(timestamp: Double) -> Double? {
        guard timestamp.isFinite else { return nil }
        if let last = timestamps.last, abs(timestamp - last) > Tuning.frameRateDiscontinuity {
            timestamps.removeAll(keepingCapacity: true)
        }
        timestamps.append(timestamp)
        if timestamps.count > Tuning.frameRateWindowFrames {
            timestamps.removeFirst(timestamps.count - Tuning.frameRateWindowFrames)
        }
        guard timestamps.count >= Tuning.frameRateMinimumFrames,
              let measured = Self.measuredRate(of: timestamps) else { return nil }
        let rate = Self.rounded(measured)
        let isSettled = timestamps.count >= Tuning.frameRateWindowFrames
        if let reportedRate {
            let threshold = isSettled ? Tuning.frameRateSettledChangeThreshold : Tuning.frameRateChangeThreshold
            guard rate != reportedRate, abs(measured - measuredAtReport) > measuredAtReport * threshold else {
                changedFrames = 0
                return nil
            }
            changedFrames += 1
            guard !isSettled || changedFrames >= Tuning.frameRateConfirmationFrames else { return nil }
        }
        changedFrames = 0
        measuredAtReport = measured
        reportedRate = rate
        return rate
    }

    /// The frame rate of frames taken at `timestamps` (seconds, any order), rounded
    /// to a whole number when within 2% of one (29.97 is reported as 30). Nil without
    /// two distinct timestamps.
    static func rate(of timestamps: [Double]) -> Double? {
        measuredRate(of: timestamps).map(rounded)
    }

    private static func measuredRate(of timestamps: [Double]) -> Double? {
        let sorted = timestamps.sorted()
        let gaps = zip(sorted.dropFirst(), sorted).map { $0 - $1 }.filter { $0 > 0 }
        guard let first = sorted.first, let last = sorted.last, last > first, !gaps.isEmpty else { return nil }
        let ordered = gaps.sorted()
        let quarter = ordered.count / 4
        let middle = ordered[quarter..<(ordered.count - quarter)]
        let typicalGap = middle.reduce(0, +) / Double(middle.count)
        let intervals = gaps.reduce(0) { $0 + ($1 / typicalGap).rounded() }
        let rate = intervals / (last - first)
        return rate.isFinite && rate > 0 ? rate : nil
    }

    private static func rounded(_ rate: Double) -> Double {
        let whole = rate.rounded()
        return whole > 0 && abs(rate - whole) <= whole * 0.02 ? whole : rate
    }
}
