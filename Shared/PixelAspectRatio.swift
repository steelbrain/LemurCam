import CoreVideo

/// The shape of a frame's pixels: how wide one is shown for its height. Recorders often
/// store a wide picture in fewer columns (960x1080 for a 16:9 one) and say so in the
/// stream; VideoToolbox puts that on the decoded frame. Read by its size alone, such a
/// picture came out squeezed.
internal enum PixelAspectRatio {
    /// 1 for a frame that doesn't say, or says something unusable.
    static func width(of buffer: CVPixelBuffer) -> CGFloat {
        guard let ratio = CVBufferCopyAttachment(buffer, kCVImageBufferPixelAspectRatioKey, nil) as? [String: Any],
              let horizontal = ratio[kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String] as? Double,
              let vertical = ratio[kCVImageBufferPixelAspectRatioVerticalSpacingKey as String] as? Double,
              horizontal > 0, vertical > 0, horizontal.isFinite, vertical.isFinite else { return 1 }
        return horizontal / vertical
    }

    static func isSquare(in buffer: CVPixelBuffer) -> Bool {
        abs(width(of: buffer) - 1) < 0.001
    }
}
