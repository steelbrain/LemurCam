import Foundation

/// Reads the bits of an H.264 or H.265 NAL unit's payload, leaving out the
/// emulation-prevention bytes (the 3 in 0, 0, 3). Every read past the end is nil.
internal struct NALBits {
    private let bytes: [UInt8]
    private var position = 0

    init(_ payload: Data) {
        var kept: [UInt8] = []
        kept.reserveCapacity(payload.count)
        var zeros = 0
        for byte in payload {
            if zeros >= 2, byte == 3 {
                zeros = 0
                continue
            }
            zeros = byte == 0 ? zeros + 1 : 0
            kept.append(byte)
        }
        bytes = kept
    }

    private var remaining: Int { bytes.count * 8 - position }

    mutating func skip(_ count: Int) -> Bool {
        guard count <= remaining else { return false }
        position += count
        return true
    }

    mutating func read(_ count: Int) -> Int? {
        guard count <= remaining else { return nil }
        var value = 0
        for _ in 0..<count {
            value = value << 1 | Int(bytes[position / 8] >> (7 - position % 8) & 1)
            position += 1
        }
        return value
    }

    /// An unsigned Exp-Golomb value, `ue(v)`.
    mutating func expGolomb() -> Int? {
        var zeros = 0
        while true {
            guard let bit = read(1) else { return nil }
            if bit == 1 { break }
            zeros += 1
            guard zeros <= 32 else { return nil }
        }
        return read(zeros).map { (1 << zeros) - 1 + $0 }
    }
}
