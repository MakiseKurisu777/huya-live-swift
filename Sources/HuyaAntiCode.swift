import CryptoKit
import Foundation

/// 虎牙防盗链签名基础工具。
enum HuyaAntiCode {
    /// 未取得匿名身份时使用的兜底观众 uid。
    static let fallbackViewerUid: Int64 = 1_400_000_000_000 + Int64.random(in: 0..<100_000_000_000)

    /// 观众 uid 的低 32 位循环左移 8 位，高 32 位保持不变。
    ///
    /// 虎牙网页播放器把这个操作叫 rotl64。只旋转低 32 位是关键：
    /// 对整个 64 位值旋转会让 u 与 WUP 身份不一致，CDN 直接返回 403。
    static func rotateViewerUid(_ value: Int64) -> Int64 {
        let raw = UInt64(bitPattern: value)
        let low = raw & 0xFFFF_FFFF
        let high = raw & ~UInt64(0xFFFF_FFFF)
        let rotated = ((low << 8) | (low >> 24)) & 0xFFFF_FFFF
        return Int64(bitPattern: high | rotated)
    }

    static func md5Hex(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func replaceFirst(in text: String, _ target: String, _ replacement: String) -> String {
        guard let range = text.range(of: target) else { return text }
        return text.replacingCharacters(in: range, with: replacement)
    }

    static func parseQuery(_ query: String) -> [(String, String)] {
        query.split(separator: "&", omittingEmptySubsequences: true).compactMap { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard !parts.isEmpty else { return nil }
            let name = String(parts[0])
            let raw = parts.count > 1 ? String(parts[1]) : ""
            return (name, raw.removingPercentEncoding ?? raw)
        }
    }

    static func value(for key: String, in pairs: [(String, String)]) -> String? {
        pairs.first(where: { $0.0 == key })?.1
    }

    /// 替换或删除一个 query 参数。value 为 nil 时删除。
    static func replaceQueryParameter(_ query: String, key: String, value: String?) -> String {
        var output: [String] = []
        var replaced = false
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            if name == key {
                if !replaced, let value {
                    output.append("\(key)=\(value)")
                }
                replaced = true
                continue
            }
            output.append(String(pair))
        }
        if !replaced, let value {
            output.append("\(key)=\(value)")
        }
        return output.joined(separator: "&")
    }

    static func encode(_ pairs: [(String, String)]) -> String {
        var components = URLComponents()
        components.queryItems = pairs.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.percentEncodedQuery ?? ""
    }
}