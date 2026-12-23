import Foundation

/// Spec-compliant, allocation-light Google Protocol Buffers binary wire reader.
public struct ProtobufWireReader {
    private let bytes: [UInt8]
    private var offset: Int

    public init(data: Data) {
        self.bytes = Array(data)
        self.offset = 0
    }

    public init(slice: ArraySlice<UInt8>) {
        self.bytes = Array(slice)
        self.offset = 0
    }

    public var isAtEnd: Bool {
        offset >= bytes.count
    }

    /// Reads the next field tag -> (fieldNumber, wireType), or `nil` at EOF.
    public mutating func nextTag() throws -> (fieldNumber: Int, wireType: Int)? {
        guard !isAtEnd else { return nil }
        let tag = try readVarint()
        let wireType = Int(tag & 0x07)
        let fieldNumber = Int(tag >> 3)
        guard fieldNumber > 0 else {
            throw KrakowTransitError.invalidProtobuf("Encountered field number 0")
        }
        return (fieldNumber, wireType)
    }

    /// Reads an unsigned 64-bit base-128 varint.
    public mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0

        while true {
            guard offset < bytes.count else {
                throw KrakowTransitError.invalidProtobuf("Truncated varint")
            }
            let byte = bytes[offset]
            offset += 1

            if shift >= 64 {
                throw KrakowTransitError.invalidProtobuf("Malformed varint (>10 bytes)")
            }
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
        }
    }

    /// Reads a signed protobuf `int32` (encoded as two's-complement 64-bit varint when negative).
    public mutating func readInt32() throws -> Int32 {
        let raw = try readVarint()
        return Int32(truncatingIfNeeded: raw)
    }

    /// Reads a signed protobuf `int64` (two's-complement 64-bit varint).
    public mutating func readInt64() throws -> Int64 {
        let raw = try readVarint()
        return Int64(bitPattern: raw)
    }

    /// Reads a protobuf `uint32` varint.
    public mutating func readUInt32() throws -> UInt32 {
        let raw = try readVarint()
        return UInt32(truncatingIfNeeded: raw)
    }

    /// Reads a protobuf `bool` varint.
    public mutating func readBool() throws -> Bool {
        try readVarint() != 0
    }

    /// Reads a length-delimited byte slice (wire type 2: strings, bytes, embedded messages).
    public mutating func readLengthDelimitedSlice() throws -> ArraySlice<UInt8> {
        let rawLen = try readVarint()
        guard rawLen <= UInt64(bytes.count - offset) else {
            throw KrakowTransitError.invalidProtobuf("Length-delimited field exceeds remaining buffer")
        }
        let length = Int(rawLen)
        let start = offset
        offset += length
        return bytes[start..<offset]
    }

    /// Reads a UTF-8 string (wire type 2).
    public mutating func readString() throws -> String {
        let slice = try readLengthDelimitedSlice()
        return String(decoding: slice, as: UTF8.self)
    }

    /// Skips any field value of the given wire type cleanly without allocating.
    public mutating func skipField(wireType: Int) throws {
        switch wireType {
        case 0: // Varint
            _ = try readVarint()
        case 1: // 64-bit
            guard offset + 8 <= bytes.count else {
                throw KrakowTransitError.invalidProtobuf("Truncated 64-bit field")
            }
            offset += 8
        case 2: // Length-delimited
            _ = try readLengthDelimitedSlice()
        case 3: // Start group (deprecated proto2) -> skip until matching end group (4)
            while let (_, nestedWireType) = try nextTag() {
                if nestedWireType == 4 { break }
                try skipField(wireType: nestedWireType)
            }
        case 4: // End group
            break
        case 5: // 32-bit
            guard offset + 4 <= bytes.count else {
                throw KrakowTransitError.invalidProtobuf("Truncated 32-bit field")
            }
            offset += 4
        default:
            throw KrakowTransitError.invalidProtobuf("Unsupported wire type \(wireType)")
        }
    }
}
