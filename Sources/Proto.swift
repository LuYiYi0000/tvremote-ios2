import Foundation

struct ProtoWriter {
    private(set) var data = Data()

    mutating func writeVarint(_ value: UInt64) {
        var v = value
        while true {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 {
                byte |= 0x80
                data.append(byte)
            } else {
                data.append(byte)
                return
            }
        }
    }

    mutating func tag(_ field: Int, _ wire: Int) {
        writeVarint(UInt64((field << 3) | wire))
    }

    mutating func uint(_ field: Int, _ value: Int) {
        tag(field, 0)
        writeVarint(UInt64(value))
    }

    mutating func boolean(_ field: Int, _ value: Bool) {
        tag(field, 0)
        writeVarint(value ? 1 : 0)
    }

    mutating func raw(_ field: Int, _ bytes: Data) {
        tag(field, 2)
        writeVarint(UInt64(bytes.count))
        data.append(bytes)
    }

    mutating func string(_ field: Int, _ value: String) {
        raw(field, Data(value.utf8))
    }
}

struct ProtoField {
    let number: Int
    let wire: Int
    let varintValue: UInt64
    let bytes: Data
}

enum ProtoReader {
    static func readVarint(_ bytes: [UInt8], _ index: inout Int) -> UInt64? {
        var shift: UInt64 = 0
        var value: UInt64 = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
            if shift > 63 { return nil }
        }
        return nil
    }

    static func parse(_ data: Data) -> [ProtoField] {
        let bytes = [UInt8](data)
        var fields: [ProtoField] = []
        var index = 0
        while index < bytes.count {
            guard let key = readVarint(bytes, &index) else { return fields }
            let number = Int(key >> 3)
            let wire = Int(key & 0x07)
            switch wire {
            case 0:
                guard let value = readVarint(bytes, &index) else { return fields }
                fields.append(ProtoField(number: number, wire: wire, varintValue: value, bytes: Data()))
            case 1:
                index += 8
            case 2:
                guard let length = readVarint(bytes, &index) else { return fields }
                let end = index + Int(length)
                if end > bytes.count { return fields }
                fields.append(ProtoField(number: number, wire: wire, varintValue: 0, bytes: Data(bytes[index..<end])))
                index = end
            case 5:
                index += 4
            default:
                return fields
            }
        }
        return fields
    }

    static func first(_ fields: [ProtoField], _ number: Int) -> ProtoField? {
        fields.first { $0.number == number }
    }

    static func intValue(_ fields: [ProtoField], _ number: Int) -> Int? {
        guard let f = first(fields, number), f.wire == 0 else { return nil }
        return Int(f.varintValue)
    }

    static func stringValue(_ fields: [ProtoField], _ number: Int) -> String? {
        guard let f = first(fields, number), f.wire == 2 else { return nil }
        return String(data: f.bytes, encoding: .utf8)
    }

    /// Protobuf 的 varint 分帧前缀：长度 + 消息体
    static func frame(_ payload: Data) -> Data {
        var writer = ProtoWriter()
        writer.writeVarint(UInt64(payload.count))
        var out = writer.data
        out.append(payload)
        return out
    }

    /// 从缓冲区里切出一帧完整消息，返回 (消息, 已消耗字节数)
    static func takeFrame(_ buffer: Data) -> (Data, Int)? {
        let bytes = [UInt8](buffer)
        var index = 0
        guard let length = readVarint(bytes, &index) else { return nil }
        let end = index + Int(length)
        if end > bytes.count { return nil }
        return (Data(bytes[index..<end]), end)
    }
}
