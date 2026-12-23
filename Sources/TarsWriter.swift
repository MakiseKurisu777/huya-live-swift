import Foundation

/// Tars 字段类型。取值与 Tars 官方 `TarsStructType` 一致。
enum TarsType: UInt8 {
    case byte = 0
    case short = 1
    case int = 2
    case long = 3
    case float = 4
    case double = 5
    case string1 = 6
    case string4 = 7
    case map = 8
    case list = 9
    case structBegin = 10
    case structEnd = 11
    case zeroTag = 12
    case simpleList = 13
}

/// Tars 二进制编码器。
///
/// 字段头为 `(tag << 4) | type`；tag 大于等于 15 时先写 `(15 << 4) | type`，
/// 再写一个字节的 tag。所有整数使用大端序。
final class TarsWriter {
    private(set) var bytes: [UInt8] = []

    func writeHead(type: TarsType, tag: Int) {
        if tag < 15 {
            bytes.append(UInt8((tag << 4) | Int(type.rawValue)))
        } else if tag < 256 {
            bytes.append(UInt8((15 << 4) | Int(type.rawValue)))
            bytes.append(UInt8(tag))
        } else {
            preconditionFailure("Tars tag is too large: \(tag)")
        }
    }

    /// 逐字节写出大端表示，避免依赖主机字节序。
    private func appendBigEndian(_ value: UInt64, width: Int) {
        var shift = (width - 1) * 8
        while shift >= 0 {
            bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
            shift -= 8
        }
    }

    func writeInt(_ value: Int64, tag: Int) {
        if value == 0 {
            writeHead(type: .zeroTag, tag: tag)
        } else if value >= -128 && value <= 127 {
            writeHead(type: .byte, tag: tag)
            bytes.append(UInt8(bitPattern: Int8(truncatingIfNeeded: value)))
        } else if value >= -32768 && value <= 32767 {
            writeHead(type: .short, tag: tag)
            appendBigEndian(UInt64(bitPattern: Int64(Int16(truncatingIfNeeded: value))), width: 2)
        } else if value >= Int64(Int32.min) && value <= Int64(Int32.max) {
            writeHead(type: .int, tag: tag)
            appendBigEndian(UInt64(bitPattern: Int64(Int32(truncatingIfNeeded: value))), width: 4)
        } else {
            writeHead(type: .long, tag: tag)
            appendBigEndian(UInt64(bitPattern: value), width: 8)
        }
    }

    func writeString(_ value: String, tag: Int) {
        let utf8 = Array(value.utf8)
        if utf8.count > 255 {
            writeHead(type: .string4, tag: tag)
            appendBigEndian(UInt64(utf8.count), width: 4)
        } else {
            writeHead(type: .string1, tag: tag)
            bytes.append(UInt8(utf8.count))
        }
        bytes.append(contentsOf: utf8)
    }

    func writeBytes(_ value: [UInt8], tag: Int) {
        writeHead(type: .simpleList, tag: tag)
        writeHead(type: .byte, tag: 0)
        writeInt(Int64(value.count), tag: 0)
        bytes.append(contentsOf: value)
    }

    func writeStringList(_ values: [String], tag: Int) {
        writeHead(type: .list, tag: tag)
        writeInt(Int64(values.count), tag: 0)
        for value in values {
            writeString(value, tag: 0)
        }
    }


    /// 写空列表（只写类型头与长度 0）。
    func writeEmptyList(tag: Int) {
        writeHead(type: .list, tag: tag)
        writeInt(0, tag: 0)
    }

    /// 写 map<string, string>。
    func writeStringMap(_ value: [String: String], tag: Int) {
        writeHead(type: .map, tag: tag)
        writeInt(Int64(value.count), tag: 0)
        for (key, item) in value {
            writeString(key, tag: 0)
            writeString(item, tag: 1)
        }
    }

    /// 写 map<string, bytes>，用于 WUP 请求体。
    func writeBytesMap(_ entries: [(String, [UInt8])], tag: Int) {
        writeHead(type: .map, tag: tag)
        writeInt(Int64(entries.count), tag: 0)
        for (key, value) in entries {
            writeString(key, tag: 0)
            writeBytes(value, tag: 1)
        }
    }

    func writeStructBegin(tag: Int) {
        writeHead(type: .structBegin, tag: tag)
    }

    func writeStructEnd() {
        writeHead(type: .structEnd, tag: 0)
    }

    var data: Data { Data(bytes) }
}
