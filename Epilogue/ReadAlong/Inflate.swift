import Compression
import Foundation

enum Inflate {
    /// Unpacks "deflate" data as found in zip files, whose unpacked `size` is known.
    static func raw(_ packed: [UInt8], size: Int) -> Data? {
        guard size > 0 else { return Data() }
        var output = [UInt8](repeating: 0, count: size)
        let written = compression_decode_buffer(&output, size, packed, packed.count, nil, COMPRESSION_ZLIB)
        return written == size ? Data(output) : nil
    }
}
