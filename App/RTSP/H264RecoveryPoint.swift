import Foundation

/// Frames an H.264 decoder can start at although they are no keyframes. A camera, or
/// the server between it and the app, can send one keyframe (an IDR picture) at the
/// start and only plain I-frames after it (an "open GOP"), each marked by a recovery
/// point message (SEI payload type 6). Waiting for a keyframe after a lost packet then
/// froze the picture for good.
internal enum H264RecoveryPoint {
    static func marks(_ nal: Data) -> Bool {
        guard let header = nal.first, header & 0x1F == 6 else { return false }
        // sei_message(), repeated: payload type and size, each a run of 0xFF bytes and
        // one last byte that add up, then the payload.
        var bits = NALBits(nal.dropFirst().prefix(1024))
        while let type = extended(&bits), let size = extended(&bits) {
            if type == 6 { return true }
            guard bits.skip(size * 8) else { return false }
        }
        return false
    }

    private static func extended(_ bits: inout NALBits) -> Int? {
        var value = 0
        while let byte = bits.read(8) {
            value += byte
            if byte != 0xFF { return value }
        }
        return nil
    }
}
