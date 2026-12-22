import Foundation

/// Puts decoded frames back in display order. A stream with B-frames sends a frame
/// after the later one it is predicted from, and VideoToolbox hands frames back in the
/// order they were sent, so sending them straight on played such a stream back and
/// forth. Each frame is held until as many later ones came as the stream has been seen
/// to send ahead of a frame. A stream without B-frames holds nothing.
///
/// Only a stream that can reorder (`mayReorder`, see `FrameReordering`) is put in order
/// of its timestamps: a camera without B-frames can also stamp a frame later than the
/// next one, and its frames are already in order.
internal struct FrameDisplayOrder<Frame> {
    /// Most frames held: the most either codec can send ahead of one.
    static var maxDepth: Int { 16 }

    /// Frames waiting for an earlier one, in display order.
    private var held: [(time: Double, frame: Frame)] = []
    /// The display times of the last `maxDepth` frames, in the order they were sent.
    private var recentTimes: [Double] = []
    private var lastReleasedTime = -Double.infinity
    /// How many frames the stream sends ahead of an earlier one, as seen over the last
    /// `Tuning.frameReorderMemoryFrames`. Not over the whole stream: a camera that sets
    /// its clock back by less than a second sends frames earlier than up to `maxDepth`
    /// others once, and holding that many from then on kept the picture late.
    private(set) var depth = 0
    /// For each depth, how many frames ago the stream last needed it.
    private var framesSinceDepth = [Int](repeating: Tuning.frameReorderMemoryFrames, count: Self.maxDepth + 1)

    /// Take the next decoded frame, shown at `time` (seconds). Returns the frames to
    /// send on now, in display order. A frame earlier than one already sent on is
    /// dropped: the first few B-frames, before `depth` is known.
    mutating func add(_ frame: Frame, at time: Double, mayReorder: Bool) -> [Frame] {
        if isClockChange(time) {
            // What is held belongs before this frame.
            let earlier = held.map(\.frame)
            self = Self()
            return earlier + add(frame, at: time, mayReorder: mayReorder)
        }
        if mayReorder {
            noteDepth(recentTimes.filter { $0 > time }.count)
        }
        recentTimes.append(time)
        if recentTimes.count > Self.maxDepth { recentTimes.removeFirst() }

        guard depth > 0 else {
            lastReleasedTime = time
            return [frame]
        }
        guard time >= lastReleasedTime else { return [] }
        held.insert((time, frame), at: held.firstIndex { $0.time > time } ?? held.endIndex)
        guard held.count > depth else { return [] }
        let released = held.prefix(held.count - depth)
        held.removeFirst(released.count)
        lastReleasedTime = released.last?.time ?? lastReleasedTime
        return released.map(\.frame)
    }

    private mutating func noteDepth(_ needed: Int) {
        for index in framesSinceDepth.indices { framesSinceDepth[index] += 1 }
        framesSinceDepth[needed] = 0
        depth = framesSinceDepth.lastIndex { $0 < Tuning.frameReorderMemoryFrames } ?? 0
    }

    /// Whether the camera set its clock: a frame far from the last one, or earlier than
    /// more frames than can be sent ahead of it.
    private func isClockChange(_ time: Double) -> Bool {
        guard let last = recentTimes.last else { return false }
        return abs(time - last) > Tuning.frameRateDiscontinuity
            || (recentTimes.count == Self.maxDepth && recentTimes.allSatisfy { $0 > time })
    }
}

extension FrameDisplayOrder: Sendable where Frame: Sendable {}

/// Whether a stream can send frames out of display order, from its own bits.
internal enum FrameReordering {
    /// Whether an H.264 NAL unit is a slice of a B-frame, the only kind H.264 sends
    /// after a frame shown later.
    static func isH264BSlice(_ nal: Data) -> Bool {
        guard let header = nal.first, header & 0x1F == 1 else { return false }
        // slice_header(): first_mb_in_slice, slice_type (5...9 repeat 0...4).
        var bits = NALBits(nal.dropFirst().prefix(12))
        guard bits.expGolomb() != nil, let sliceType = bits.expGolomb() else { return false }
        return sliceType % 5 == 1
    }

    /// How many frames an H.265 stream may send ahead of one shown earlier:
    /// `sps_max_num_reorder_pics` of its highest sub-layer. Nil when the SPS can't be
    /// read. Its slice types don't tell: cameras also use B slices that refer only to
    /// earlier frames.
    static func maxH265ReorderedFrames(sps: Data) -> Int? {
        var bits = NALBits(sps.dropFirst(2))
        guard bits.skip(4), let maxSubLayer = bits.read(3), maxSubLayer < 7, bits.skip(1),
              skipProfileTierLevel(&bits, maxSubLayer: maxSubLayer),
              bits.expGolomb() != nil, // sps_seq_parameter_set_id
              let chromaFormat = bits.expGolomb(),
              chromaFormat != 3 || bits.skip(1), // separate_colour_plane_flag
              bits.expGolomb() != nil, bits.expGolomb() != nil, // width, height
              let hasConformanceWindow = bits.read(1) else { return nil }
        if hasConformanceWindow == 1 {
            for _ in 0..<4 { guard bits.expGolomb() != nil else { return nil } }
        }
        // Luma and chroma bit depth, log2_max_pic_order_cnt_lsb_minus4.
        guard bits.expGolomb() != nil, bits.expGolomb() != nil, bits.expGolomb() != nil,
              let listsEverySubLayer = bits.read(1) else { return nil }
        var reordered: Int?
        for _ in (listsEverySubLayer == 1 ? 0 : maxSubLayer)...maxSubLayer {
            guard bits.expGolomb() != nil, // sps_max_dec_pic_buffering_minus1
                  let frames = bits.expGolomb(),
                  bits.expGolomb() != nil else { return nil } // sps_max_latency_increase_plus1
            reordered = frames
        }
        return reordered
    }

    /// profile_tier_level(1, maxSubLayer).
    private static func skipProfileTierLevel(_ bits: inout NALBits, maxSubLayer: Int) -> Bool {
        let profileBits = 88, levelBits = 8
        guard bits.skip(profileBits + levelBits) else { return false }
        guard maxSubLayer > 0 else { return true }
        var subLayerBits = 0
        for _ in 0..<maxSubLayer {
            guard let hasProfile = bits.read(1), let hasLevel = bits.read(1) else { return false }
            subLayerBits += hasProfile * profileBits + hasLevel * levelBits
        }
        return bits.skip((8 - maxSubLayer) * 2 + subLayerBits)
    }
}
