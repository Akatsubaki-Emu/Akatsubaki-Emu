import Foundation

@main
struct VNCPixelFormatTests {
    static func main() {
        var pixels = Data([
            0x10, 0x20, 0x30, 0x00,
            0x40, 0x50, 0x60, 0x7F,
            0x70, 0x80, 0x90, 0x01
        ])
        precondition(VNCPixelFormat.normalizeBGRXToBGRA(&pixels))
        precondition(pixels == Data([
            0x10, 0x20, 0x30, 0xFF,
            0x40, 0x50, 0x60, 0xFF,
            0x70, 0x80, 0x90, 0xFF
        ]))

        var invalid = Data([0x01, 0x02, 0x03])
        let original = invalid
        precondition(!VNCPixelFormat.normalizeBGRXToBGRA(&invalid))
        precondition(invalid == original)

        var empty = Data()
        precondition(VNCPixelFormat.normalizeBGRXToBGRA(&empty))
        precondition(empty.isEmpty)
    }
}
