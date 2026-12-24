/// The scalar fields of one protobuf message, for the few messages the strap sends. Unknown fields are skipped.
/// A nested message is only read when asked for, so nesting in bad data costs nothing.
struct ProtobufMessage {
    private var integers: [UInt64: UInt64] = [:]
    private var floats: [UInt64: Float] = [:]
    private var nested: [UInt64: [UInt8]] = [:]

    /// Throws when the bytes are cut off or are not protobuf.
    init(_ bytes: [UInt8]) throws(WorkoutParseError) {
        var reader = ByteReader(bytes)
        do {
            while reader.remaining > 0 {
                let key = try Self.varint(&reader)
                let field = key >> 3
                guard field > 0 else { throw WorkoutParseError.malformed }
                switch key & 7 {
                case 0: integers[field] = try Self.varint(&reader)
                case 1: _ = try reader.bytes(8)
                case 2:
                    guard let count = Int(exactly: try Self.varint(&reader)) else { throw WorkoutParseError.malformed }
                    nested[field] = try reader.bytes(count)
                case 5: floats[field] = Float(bitPattern: try reader.u32())
                default: throw WorkoutParseError.malformed
                }
            }
        } catch let error as WorkoutParseError {
            throw error
        } catch {
            throw .truncated
        }
    }

    /// Nil also for a value that does not fit the `u32` every field we read is declared as.
    func integer(_ field: UInt64) -> Int? { integers[field].flatMap(UInt32.init(exactly:)).map(Int.init) }

    /// Nil also for infinity and NaN.
    func float(_ field: UInt64) -> Double? { floats[field].flatMap { $0.isFinite ? Double($0) : nil } }

    /// Nil also when the bytes of the field are not a message.
    func message(_ field: UInt64) -> ProtobufMessage? { nested[field].flatMap { try? ProtobufMessage($0) } }

    private static func varint(_ reader: inout ByteReader) throws -> UInt64 {
        var result: UInt64 = 0
        for shift in stride(from: UInt64(0), to: 64, by: 7) {
            let byte = try reader.u8()
            result |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { return result }
        }
        throw WorkoutParseError.malformed
    }
}
