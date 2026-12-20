import Foundation

/// The subset of Polo pairing and Android TV Remote v2 protobufs used by Telly.
/// Message builders return payloads. Only frame(_:) adds the stream length.
enum TVMessages {
    private enum MessageError: LocalizedError {
        case unknownKey, truncated, malformed

        var errorDescription: String? {
            switch self {
            case .unknownKey: return "Unknown remote button."
            case .truncated, .malformed: return "The TV sent an invalid message."
            }
        }
    }

    // Polo v2 uses the same version and success status on each outgoing step.
    private static func pairing(_ tag: Int, _ payload: Data) -> Data {
        integer(1, 2) + integer(2, 200) + bytes(tag, payload)
    }

    static var request: Data {
        pairing(10, text(1, "atvremote") + text(2, "Telly iPhone"))
    }

    // Both steps select six hexadecimal symbols, with the phone as input.
    private static let encoding = bytes(1, integer(1, 3) + integer(2, 6))
    static var options: Data { pairing(20, encoding + integer(3, 1)) }
    static var configuration: Data { pairing(30, encoding + integer(2, 1)) }

    static func secret(_ digest: Data) -> Data { pairing(40, bytes(1, digest)) }

    static func configure(_ features: Int) -> Data {
        let device = integer(3, 1) + text(4, "1") + text(5, "atvremote") + text(6, "1.0.0")
        return bytes(1, integer(1, features) + bytes(2, device))
    }

    static func active(_ features: Int) -> Data { bytes(2, integer(1, features)) }
    static func pong(_ value: Int) -> Data { bytes(9, integer(1, value)) }

    private static let keyCodes = [
        "Home": 3, "Return": 4, "Exit": 4, "Power": 26, "Input": 178,
        "Up": 19, "Down": 20, "Left": 21, "Right": 22, "Confirm": 23,
        "VolumeUp": 24, "VolumeDown": 25, "Mute": 164,
        "ChannelUp": 166, "ChannelDown": 167, "Display": 165,
        "Rewind": 89, "Forward": 90, "PlayPause": 85, "Play": 126, "Pause": 127,
        "Menu": 82, "Guide": 172, "Subtitle": 175, "Dot": 56,
        "Num0": 7, "Num1": 8, "Num2": 9, "Num3": 10, "Num4": 11,
        "Num5": 12, "Num6": 13, "Num7": 14, "Num8": 15, "Num9": 16
    ]

    static func key(_ name: String) throws -> Data {
        guard let code = keyCodes[name] else { throw MessageError.unknownKey }
        return bytes(10, integer(1, code) + integer(2, 3)) // SHORT press
    }

    private static func integer(_ tag: Int, _ value: Int) -> Data {
        varint(tag << 3) + varint(value)
    }

    private static func text(_ tag: Int, _ value: String) -> Data {
        bytes(tag, Data(value.utf8))
    }

    private static func bytes(_ tag: Int, _ value: Data) -> Data {
        varint((tag << 3) | 2) + frame(value)
    }

    private static func varint(_ value: Int) -> Data {
        var bits = UInt64(bitPattern: Int64(value))
        var result = Data()
        while bits >= 128 {
            result.append(UInt8(bits & 127) | 128)
            bits >>= 7
        }
        result.append(UInt8(bits))
        return result
    }

    private static func readVarint(_ data: Data, _ index: inout Int) throws -> Int {
        var bits: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard index < data.endIndex else { throw MessageError.truncated }
            let byte = data[index]
            index += 1
            guard shift != 63 || byte <= 1 else { throw MessageError.malformed }
            bits |= UInt64(byte & 127) << shift
            if byte < 128 { return Int(truncatingIfNeeded: bits) }
        }
        throw MessageError.malformed
    }

    static func number(_ field: Data?) -> Int {
        guard let field else { return 0 }
        var index = field.startIndex
        guard let value = try? readVarint(field, &index), index == field.endIndex else { return 0 }
        return value
    }

    /// Keep the last occurrence of each field, with raw varints and unwrapped submessages.
    static func fields(_ data: Data) throws -> [Int: Data] {
        var result: [Int: Data] = [:]
        var index = data.startIndex
        while index < data.endIndex {
            let tag = try readVarint(data, &index)
            guard tag >= 8, tag <= UInt32.max else { throw MessageError.malformed }
            let field = tag >> 3
            let size: Int
            switch tag & 7 {
            case 0:
                let start = index
                _ = try readVarint(data, &index)
                result[field] = data.subdata(in: start..<index)
                continue
            case 1: size = 8
            case 2: size = try readVarint(data, &index)
            case 5: size = 4
            default: throw MessageError.malformed
            }
            guard size >= 0, size <= data.endIndex - index else { throw MessageError.malformed }
            result[field] = data.subdata(in: index..<(index + size))
            index += size
        }
        return result
    }

    static func frame(_ payload: Data) -> Data { varint(payload.count) + payload }

    /// Leave incomplete prefixes and payloads untouched until the next read.
    static func takeFrame(_ buffer: inout Data) throws -> Data? {
        var index = buffer.startIndex
        let size: Int
        do { size = try readVarint(buffer, &index) }
        catch MessageError.truncated { return nil }
        guard (0...1_048_576).contains(size) else { throw MessageError.malformed }
        guard size <= buffer.endIndex - index else { return nil }
        let end = index + size
        let payload = buffer.subdata(in: index..<end)
        buffer.removeSubrange(buffer.startIndex..<end)
        return payload
    }
}
