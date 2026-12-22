import CoreVideo
import XCTest

/// IOSurface-backed pixel buffers like the ones the decoder makes.
internal enum TestPixelBuffer {
    /// `pixelAspectRatio` is what a camera whose pixels aren't square says about them,
    /// width to height. An NV12 buffer is filled with white.
    static func make(
        width: Int, height: Int,
        pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        pixelAspectRatio: (Int, Int)? = nil
    ) throws -> CVPixelBuffer {
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        var created: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, pixelFormat, attributes as CFDictionary, &created)
        let buffer = try XCTUnwrap(created)
        if let pixelAspectRatio {
            let ratio = [
                kCVImageBufferPixelAspectRatioHorizontalSpacingKey: pixelAspectRatio.0,
                kCVImageBufferPixelAspectRatioVerticalSpacingKey: pixelAspectRatio.1
            ]
            CVBufferSetAttachment(buffer, kCVImageBufferPixelAspectRatioKey, ratio as CFDictionary, .shouldPropagate)
        }
        guard CVPixelBufferGetPlaneCount(buffer) == 2 else { return buffer }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for (plane, value) in [(0, Int32(235)), (1, Int32(128))] {
            memset(
                try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)), value,
                CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            )
        }
        return buffer
    }

    /// The brightness of one pixel of an NV12 buffer: 16 is black, 235 is white.
    static func luma(of buffer: CVPixelBuffer, column: Int, row: Int) throws -> UInt8 {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        return base.load(
            fromByteOffset: row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) + column, as: UInt8.self
        )
    }
}
