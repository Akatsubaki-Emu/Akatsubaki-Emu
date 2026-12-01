import Foundation

/// Converts the unused fourth byte in an RFB 32bpp/24-bit BGRX pixel into
/// opaque alpha for the BGRA8 Metal texture used by the guest display.
enum VNCPixelFormat {
    @discardableResult
    static func normalizeBGRXToBGRA(_ pixels: inout Data) -> Bool {
        guard pixels.count.isMultiple(of: 4) else { return false }
        let byteCount = pixels.count
        pixels.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for offset in stride(from: 3, to: byteCount, by: 4) {
                base[offset] = 0xFF
            }
        }
        return true
    }
}
