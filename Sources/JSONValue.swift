import Foundation

/// 宽松 JSON 访问层。
///
/// 虎牙多个接口的字段类型不稳定（例如 `gid` 可能是数字、字符串或带 `value` 的对象），
/// 因此不采用 Codable，而是按运行期形态逐个收敛。
enum JSONValue {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(_ any: Any?) {
        switch any {
        case let value as [String: Any]:
            var map: [String: JSONValue] = [:]
            for (key, element) in value {
                map[key] = JSONValue(element)
            }
            self = .object(map)
        case let value as [Any]:
            self = .array(value.map { JSONValue($0) })
        case let value as String:
            self = .string(value)
        case let value as NSNumber:
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                self = .bool(value.boolValue)
            } else {
                self = .number(value.doubleValue)
            }
        case let value as Bool:
            self = .bool(value)
        case let value as Double:
            self = .number(value)
        case let value as Int:
            self = .number(Double(value))
        default:
            self = .null
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let map) = self { return map[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case .array(let list) = self, list.indices.contains(index) { return list[index] }
        return nil
    }

    var array: [JSONValue] {
        if case .array(let list) = self { return list }
        return []
    }

    var stringValue: String {
        switch self {
        case .string(let value): return value
        case .number(let value):
            if value == value.rounded(), abs(value) < 1e15 {
                return String(Int64(value))
            }
            return String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return ""
        }
    }

    var intValue: Int64 {
        switch self {
        case .number(let value): return Int64(value)
        case .string(let value): return Int64(value) ?? 0
        case .bool(let value): return value ? 1 : 0
        default: return 0
        }
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// 非空字符串，否则 nil。
    var nonEmpty: String? {
        let value = stringValue
        return value.isEmpty ? nil : value
    }

    static func parse(_ data: Data) throws -> JSONValue {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return JSONValue(object)
    }
}
