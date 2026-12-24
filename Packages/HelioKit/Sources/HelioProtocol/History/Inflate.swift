import zlib

/// Decompression of zlib streams. The size limit protects against a small input that grows without end.
enum Inflate {
    static func decompress(_ input: [UInt8], maximumSize: Int) throws(HistoryError) -> [UInt8] {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw .decompressionFailed
        }
        defer { inflateEnd(&stream) }

        var input = input
        var output: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let status = input.withUnsafeMutableBufferPointer { source in
            buffer.withUnsafeMutableBufferPointer { target in
                stream.next_in = source.baseAddress
                stream.avail_in = UInt32(source.count)
                var status = Z_OK
                // With all input at hand, no progress is Z_BUF_ERROR: the stream is cut off.
                while status == Z_OK, output.count <= maximumSize {
                    stream.next_out = target.baseAddress
                    stream.avail_out = UInt32(target.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    output += target.prefix(target.count - Int(stream.avail_out))
                }
                return status
            }
        }
        guard output.count <= maximumSize else { throw .tooLarge }
        guard status == Z_STREAM_END else { throw .decompressionFailed }
        return output
    }
}
