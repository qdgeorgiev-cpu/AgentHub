import Foundation

/// 轻量 Protobuf 线协议编码器（匹配 Muse Noise Gateway 二进制帧格式）
struct SimplePbWriter {
    private var buffer = Data()

    init() {}

    private mutating func writeVarint(_ value: UInt64) {
        var v = value
        while v > 0x7F {
            buffer.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        buffer.append(UInt8(v))
    }

    private mutating func writeTag(field: UInt32, wire: UInt32) {
        let tag = (UInt64(field) << 3) | UInt64(wire & 7)
        writeVarint(tag)
    }

    func uint(_ field: UInt32, _ value: UInt64) -> SimplePbWriter {
        var copy = self
        copy.writeTag(field: field, wire: 0)
        copy.writeVarint(value)
        return copy
    }

    func bool(_ field: UInt32, _ value: Bool) -> SimplePbWriter {
        uint(field, value ? 1 : 0)
    }

    func bytes(_ field: UInt32, _ data: Data) -> SimplePbWriter {
        var copy = self
        copy.writeTag(field: field, wire: 2)
        copy.writeVarint(UInt64(data.count))
        copy.buffer.append(data)
        return copy
    }

    func string(_ field: UInt32, _ value: String) -> SimplePbWriter {
        bytes(field, Data(value.utf8))
    }

    func finish() -> Data {
        buffer
    }
}

struct SimplePbField {
    let field: UInt32
    let intValue: UInt64?
    let bytesValue: Data?
}

enum SimplePbDecoder {
    static func decode(_ data: Data) -> [SimplePbField]? {
        let bytes = [UInt8](data)
        var pos = 0
        var out: [SimplePbField] = []

        func readVarint() -> UInt64? {
            var res: UInt64 = 0
            var shift: UInt32 = 0
            while true {
                guard pos < bytes.count else { return nil }
                let b = bytes[pos]
                pos += 1
                res |= UInt64(b & 0x7F) << shift
                if (b & 0x80) == 0 {
                    return res
                }
                shift += 7
                if shift > 63 { return nil }
            }
        }

        while pos < bytes.count {
            guard let key64 = readVarint() else { return nil }
            let key = UInt32(truncatingIfNeeded: key64)
            let field = key >> 3
            let wire = key & 7
            guard field != 0 else { return nil }

            switch wire {
            case 0:
                guard let v = readVarint() else { return nil }
                out.append(SimplePbField(field: field, intValue: v, bytesValue: nil))
            case 2:
                guard let len64 = readVarint(),
                      let len = Int(exactly: len64),
                      len >= 0,
                      len <= bytes.count - pos else {
                    return nil
                }
                let slice = Data(bytes[pos..<(pos + len)])
                pos += len
                out.append(SimplePbField(field: field, intValue: nil, bytesValue: slice))
            case 1:
                guard bytes.count - pos >= 8 else { return nil }
                pos += 8
            case 5:
                guard bytes.count - pos >= 4 else { return nil }
                pos += 4
            default:
                return nil
            }
        }
        return out
    }

    static func first(_ fields: [SimplePbField], field: UInt32) -> SimplePbField? {
        fields.first { $0.field == field }
    }
}
