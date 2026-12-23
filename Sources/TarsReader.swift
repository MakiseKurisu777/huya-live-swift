import Foundation

/// Tars 二进制解码器。
///
/// 每次读取都从结构起点重新扫描到目标 tag，因此调用顺序不受限制，
/// 嵌套结构（弹幕消息）可以先取子结构字节再单独解码。
final class TarsReader {
    private let bytes: [UInt8]
    private var position: Int
    private let origin: Int

    struct Head {
        let type: TarsType
        let tag: Int
    }

    init(_ bytes: [UInt8], position: Int = 0) {
        self.bytes = bytes
        self.position = position
        self.origin = position
    }

    convenience init(_ data: Data) {
        self.init([UInt8](data))
    }

    // MARK: - 基础读取

    private func readHead() -> Head? {
        guard position < bytes.count else { return nil }
        let first = bytes[position]
        position += 1
        var tag = Int(first >> 4)
        let rawType = first & 0x0F
        if tag == 15 {
            guard position < bytes.count else { return nil }
            tag = Int(bytes[position])
            position += 1
        }
        guard let type = TarsType(rawValue: rawType) else { return nil }
        return Head(type: type, tag: tag)
    }

    private func readUInt8() -> UInt8? {
        guard position < bytes.count else { return nil }
        defer { position += 1 }
        return bytes[position]
    }

    private func readUInt16() -> UInt16? {
        guard position + 2 <= bytes.count else { return nil }
        let value = (UInt16(bytes[position]) << 8) | UInt16(bytes[position + 1])
        position += 2
        return value
    }

    private func readUInt32() -> UInt32? {
        guard position + 4 <= bytes.count else { return nil }
        var value: UInt32 = 0
        for index in 0..<4 {
            value = (value << 8) | UInt32(bytes[position + index])
        }
        position += 4
        return value
    }

    private func readUInt64() -> UInt64? {
        guard position + 8 <= bytes.count else { return nil }
        var value: UInt64 = 0
        for index in 0..<8 {
            value = (value << 8) | UInt64(bytes[position + index])
        }
        position += 8
        return value
    }

    private func readIntValue(_ type: TarsType) -> Int64? {
        switch type {
        case .zeroTag:
            return 0
        case .byte:
            guard let raw = readUInt8() else { return nil }
            return Int64(Int8(bitPattern: raw))
        case .short:
            guard let raw = readUInt16() else { return nil }
            return Int64(Int16(bitPattern: raw))
        case .int:
            guard let raw = readUInt32() else { return nil }
            return Int64(Int32(bitPattern: raw))
        case .long:
            guard let raw = readUInt64() else { return nil }
            return Int64(bitPattern: raw)
        default:
            return nil
        }
    }

    /// 读取一个不带指定 tag 的整数（用于 map / list 的长度字段）。
    private func readIntAny() -> Int64? {
        guard let head = readHead() else { return nil }
        return readIntValue(head.type)
    }

    @discardableResult
    private func skipField(type: TarsType) -> Bool {
        switch type {
        case .byte:
            position += 1
        case .short:
            position += 2
        case .int, .float:
            position += 4
        case .long, .double:
            position += 8
        case .string1:
            guard let length = readUInt8() else { return false }
            position += Int(length)
        case .string4:
            guard let length = readUInt32() else { return false }
            position += Int(length)
        case .map:
            guard let count = readIntAny(), count >= 0 else { return false }
            for _ in 0..<count {
                guard let keyHead = readHead(), skipField(type: keyHead.type) else { return false }
                guard let valueHead = readHead(), skipField(type: valueHead.type) else { return false }
            }
        case .list:
            guard let count = readIntAny(), count >= 0 else { return false }
            for _ in 0..<count {
                guard let itemHead = readHead(), skipField(type: itemHead.type) else { return false }
            }
        case .structBegin:
            var depth = 1
            while let head = readHead() {
                if head.type == .structBegin {
                    depth += 1
                    continue
                }
                if head.type == .structEnd {
                    depth -= 1
                    if depth == 0 { return true }
                    continue
                }
                guard skipField(type: head.type) else { return false }
            }
            return false
        case .structEnd, .zeroTag:
            break
        case .simpleList:
            guard let inner = readHead(), inner.type == .byte else { return false }
            guard let length = readIntAny(), length >= 0 else { return false }
            position += Int(length)
        }
        return position <= bytes.count
    }

    // MARK: - 按 tag 读取

    func readInt(tag: Int) -> Int64 {
        position = origin
        while let head = readHead() {
            if head.tag == tag {
                return readIntValue(head.type) ?? 0
            }
            guard skipField(type: head.type) else { break }
        }
        return 0
    }

    func readBytes(tag: Int) -> [UInt8] {
        position = origin
        while let head = readHead() {
            if head.tag == tag {
                return readPayload(head.type)
            }
            guard skipField(type: head.type) else { break }
        }
        return []
    }

    func readString(tag: Int) -> String {
        String(decoding: readBytes(tag: tag), as: UTF8.self)
    }

    private func readPayload(_ type: TarsType) -> [UInt8] {
        var length = 0
        switch type {
        case .simpleList:
            guard let inner = readHead(), inner.type == .byte else { return [] }
            guard let count = readIntAny(), count >= 0 else { return [] }
            length = Int(count)
        case .string1:
            guard let count = readUInt8() else { return [] }
            length = Int(count)
        case .string4:
            guard let count = readUInt32() else { return [] }
            length = Int(count)
        default:
            return []
        }
        guard length >= 0, position + length <= bytes.count else { return [] }
        defer { position += length }
        return Array(bytes[position..<(position + length)])
    }

    /// 取出一个嵌套 struct 的内部字节（不含头尾标记），供子 reader 解码。
    func structBytes(tag: Int) -> [UInt8]? {
        position = origin
        while let head = readHead() {
            if head.tag == tag, head.type == .structBegin {
                return consumeStructBody()
            }
            guard skipField(type: head.type) else { break }
        }
        return nil
    }

    private func consumeStructBody() -> [UInt8]? {
        let start = position
        var depth = 1
        while let head = readHead() {
            if head.type == .structBegin {
                depth += 1
                continue
            }
            if head.type == .structEnd {
                depth -= 1
                if depth == 0 {
                    return Array(bytes[start..<position])
                }
                continue
            }
            guard skipField(type: head.type) else { return nil }
        }
        return nil
    }

    /// 取出 struct 列表里每个元素的内部字节。
    func structList(tag: Int) -> [[UInt8]] {
        position = origin
        while let head = readHead() {
            if head.tag == tag, head.type == .list {
                guard let count = readIntAny(), count >= 0 else { return [] }
                var result: [[UInt8]] = []
                for _ in 0..<count {
                    guard let itemHead = readHead() else { break }
                    guard itemHead.type == .structBegin else {
                        if !skipField(type: itemHead.type) { break }
                        continue
                    }
                    if let body = consumeStructBody() {
                        result.append(body)
                    }
                }
                return result
            }
            guard skipField(type: head.type) else { break }
        }
        return []
    }

    // MARK: - Map 读取

    private func readStringValue(_ type: TarsType) -> String? {
        switch type {
        case .string1:
            guard let length = readUInt8() else { return nil }
            guard position + Int(length) <= bytes.count else { return nil }
            let value = String(decoding: bytes[position..<(position + Int(length))], as: UTF8.self)
            position += Int(length)
            return value
        case .string4:
            guard let length = readUInt32() else { return nil }
            guard position + Int(length) <= bytes.count else { return nil }
            let value = String(decoding: bytes[position..<(position + Int(length))], as: UTF8.self)
            position += Int(length)
            return value
        case .zeroTag:
            return ""
        default:
            _ = skipField(type: type)
            return nil
        }
    }

    /// 读取指定 tag 的 map<string, string>。
    func readStringMap(tag: Int) -> [String: String] {
        position = origin
        while let head = readHead() {
            if head.tag == tag {
                guard head.type == .map, let count = readIntAny(), count > 0 else { return [:] }
                var result: [String: String] = [:]
                for _ in 0..<count {
                    guard let keyHead = readHead(), let key = readStringValue(keyHead.type) else { return result }
                    guard let valueHead = readHead(), let value = readStringValue(valueHead.type) else { return result }
                    result[key] = value
                }
                return result
            }
            guard skipField(type: head.type) else { break }
        }
        return [:]
    }

    /// 读取指定 tag 的 map<string, bytes>（TUP newData）。
    func readBytesMap(tag: Int) -> [String: [UInt8]] {
        position = origin
        while let head = readHead() {
            if head.tag == tag {
                guard head.type == .map, let count = readIntAny(), count > 0 else { return [:] }
                var result: [String: [UInt8]] = [:]
                for _ in 0..<count {
                    guard let keyHead = readHead(), let key = readStringValue(keyHead.type) else { return result }
                    guard let valueHead = readHead() else { return result }
                    if valueHead.type == .simpleList {
                        guard let inner = readHead(), inner.type == .byte, let length = readIntAny(), length >= 0 else { return result }
                        let n = Int(length)
                        guard position + n <= bytes.count else { return result }
                        result[key] = Array(bytes[position..<(position + n)])
                        position += n
                    } else if let string = readStringValue(valueHead.type) {
                        result[key] = Array(string.utf8)
                    } else {
                        _ = skipField(type: valueHead.type)
                    }
                }
                return result
            }
            guard skipField(type: head.type) else { break }
        }
        return [:]
    }
}
