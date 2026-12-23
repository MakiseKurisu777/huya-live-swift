import Foundation

/// 虎牙 HLS 播放地址构造与线路选择。
///
/// 实测结论（4 个房间、每条线路重复请求）：
/// - 房间页自带的 antiCode 基本不可用，AL / TX 线路恒 403，HS 线路时好时坏；
/// - 用本文件自己的签名（ctype=tars_mobile、t=103、带 uid / uuid）重新签名后，
///   AL 与 TX 线路稳定返回合法 m3u8，HS 仍不稳定；
/// - 签名有效期约 24 小时，不需要频繁刷新。
/// 因此按线路优先级生成候选，逐个校验后取第一个真正可播放的地址。
enum HuyaPlayURL {
    struct Resolved: @unchecked Sendable {
        let url: URL
        let line: HuyaLine
    }

    /// 播放地址解析缓存：同一房间/画质/身份在 6 小时内复用已验证地址，切画质、切线路、重进直播间都直接命中。
    private actor URLCacheStore {
        private struct Entry {
            let resolved: Resolved
            let storedAt: Date
        }

        private var entries: [String: Entry] = [:]
        private let ttl: TimeInterval = 6 * 3600

        func get(_ key: String) -> Resolved? {
            guard let entry = entries[key], Date().timeIntervalSince(entry.storedAt) < ttl else { return nil }
            return entry.resolved
        }

        func set(_ key: String, _ resolved: Resolved) {
            entries[key] = Entry(resolved: resolved, storedAt: Date())
            if entries.count > 64 {
                let sorted = entries.sorted { $0.value.storedAt < $1.value.storedAt }
                for (key, _) in sorted.prefix(sorted.count / 2) {
                    entries.removeValue(forKey: key)
                }
            }
        }
    }

    private static let cache = URLCacheStore()

    private static func cacheKey(
        lines: [HuyaLine],
        quality: HuyaQuality,
        viewerUid: Int64,
        preferred: HuyaLine?,
        lineOrder: [String]
    ) -> String {
        let linePart = lines.map { "\($0.cdnType):\($0.streamName):\($0.channelId):\($0.subChannelId)" }.joined(separator: ",")
        return "\(linePart)|\(quality.bitRate)|\(viewerUid)|\(preferred?.cdnType ?? "-")|\(lineOrder.joined(separator: ","))"
    }

    /// 按虎牙网页播放器的规则对 AntiCode 模板签名。
    static func sign(
        stream: String,
        viewerUid: Int64,
        antiCode: String,
        now: Date = Date()
    ) throws -> (query: String, expiresAt: Date) {
        let original = HuyaAntiCode.parseQuery(antiCode)
        guard let encodedFm = HuyaAntiCode.value(for: "fm", in: original), !encodedFm.isEmpty else {
            // 没有模板说明服务端已给出可直接使用的令牌。
            return (antiCode, now.addingTimeInterval(300))
        }

        let ctype = HuyaAntiCode.value(for: "ctype", in: original).flatMap { $0.isEmpty ? nil : $0 } ?? "huya_webh5"
        let platformId = HuyaAntiCode.value(for: "t", in: original).flatMap { $0.isEmpty ? nil : $0 } ?? "100"
        let isWap = platformId == "103"

        let currentMillis = Int64(now.timeIntervalSince1970 * 1000)
        let uid = viewerUid > 0 ? viewerUid : HuyaAntiCode.fallbackViewerUid

        guard let wsTimeRaw = HuyaAntiCode.value(for: "wsTime", in: original),
              let wsTimeSeconds = Int64(wsTimeRaw, radix: 16) else {
            throw HuyaError.parseFailed
        }
        let expiresAt = Date(timeIntervalSince1970: TimeInterval(wsTimeSeconds + 300))
        if now > expiresAt {
            throw HuyaError.parseFailed
        }
        let wsTime = wsTimeRaw.lowercased()

        let seqId = uid + currentMillis
        let secretHash = HuyaAntiCode.md5Hex("\(seqId)|\(ctype)|\(platformId)")

        let convertUid = HuyaAntiCode.rotateViewerUid(uid)
        let calcUid = isWap ? uid : convertUid

        guard let templateData = Data(base64Encoded: encodedFm),
              let template = String(data: templateData, encoding: .utf8) else {
            throw HuyaError.parseFailed
        }
        // 模板里的四个占位符是美元符号加序号，这里用转义避免与字符串插值混淆。
        let placeholders = (0...3).map { index in "\u{24}\(index)" }
        guard placeholders.allSatisfy({ template.contains($0) }) else {
            throw HuyaError.parseFailed
        }

        var secret = template
        secret = HuyaAntiCode.replaceFirst(in: secret, placeholders[0], "\(calcUid)")
        secret = HuyaAntiCode.replaceFirst(in: secret, placeholders[1], stream)
        secret = HuyaAntiCode.replaceFirst(in: secret, placeholders[2], secretHash)
        secret = HuyaAntiCode.replaceFirst(in: secret, placeholders[3], wsTime)
        let wsSecret = HuyaAntiCode.md5Hex(secret)

        let removed: Set<String> = ["wsSecret", "seqid", "u", "uid", "uuid", "fm"]
        var result = original.filter { !removed.contains($0.0) }
        result.append(("wsSecret", wsSecret))
        result.append(("wsTime", wsTime))
        result.append(("seqid", "\(seqId)"))
        result.append(("ctype", ctype))
        result.append(("ver", "1"))
        result.append(("fs", HuyaAntiCode.value(for: "fs", in: original) ?? "bgct"))
        result.append(("t", platformId))

        if isWap {
            let ct = Int64((Double(wsTimeSeconds) + Double.random(in: 0..<1)) * 1000)
            let uuid = Int64((Double(ct % 10_000_000_000) + Double.random(in: 0..<1)) * 1000) % 4_294_967_295
            result.append(("uid", "\(uid)"))
            result.append(("uuid", "\(uuid)"))
        } else {
            result.append(("u", "\(convertUid)"))
        }

        return (HuyaAntiCode.encode(result), expiresAt)
    }

    /// 生成一条线路的播放地址。`includeRatio` 为 false 时不带 ratio 参数。
    static func buildURL(
        line: HuyaLine,
        quality: HuyaQuality,
        viewerUid: Int64,
        includeRatio: Bool = true
    ) throws -> URL {
        let signed = try sign(stream: line.streamName, viewerUid: viewerUid, antiCode: line.antiCode)
        var query = signed.query
        if !query.contains("codec=") {
            query += "&codec=264"
        }
        query = HuyaAntiCode.replaceQueryParameter(
            query,
            key: "ratio",
            value: includeRatio ? "\(quality.bitRate)" : nil
        )

        var base = line.cdnBase
        while base.hasSuffix("/") {
            base.removeLast()
        }

        let urlString = "\(base)/\(line.streamName).\(line.suffix)?\(query)"
        guard let url = URL(string: urlString) else { throw HuyaError.invalidURL }
        return url
    }

    /// 请求播放列表，确认它真的是可用的 m3u8。
    static func isPlayable(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(HuyaAPI.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(HuyaAPI.base + "/", forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8)
        else {
            return false
        }
        return text.hasPrefix("#EXTM3U")
    }

    private static func ordered(_ lines: [HuyaLine], lineOrder: [String]) -> [HuyaLine] {
        var rank: [String: Int] = [:]
        for (index, name) in lineOrder.enumerated() {
            rank[name] = index
        }
        return lines.sorted { (rank[$0.cdnType] ?? lineOrder.count) < (rank[$1.cdnType] ?? lineOrder.count) }
    }

    /// 选出第一个真正能播放的地址。
    static func resolve(
        lines: [HuyaLine],
        quality: HuyaQuality,
        viewerUid: Int64,
        preferred: HuyaLine? = nil,
        lineOrder: [String] = ["AL", "TX", "HS"],
        refresh: Bool = false
    ) async throws -> Resolved {
        let key = cacheKey(lines: lines, quality: quality, viewerUid: viewerUid, preferred: preferred, lineOrder: lineOrder)
        if !refresh, let cached = await cache.get(key) {
            return cached
        }

        var candidates = ordered(lines, lineOrder: lineOrder)
        if let preferred, let index = candidates.firstIndex(of: preferred) {
            candidates.remove(at: index)
            candidates.insert(preferred, at: 0)
        }

        // 码率为 0 表示原画，ratio=0 与不带 ratio 两种写法都试。
        let variants: [Bool] = quality.bitRate > 0 ? [true] : [true, false]

        for line in candidates {
            for includeRatio in variants {
                guard let url = try? buildURL(
                    line: line,
                    quality: quality,
                    viewerUid: viewerUid,
                    includeRatio: includeRatio
                ) else {
                    continue
                }
                if await isPlayable(url) {
                    let resolved = Resolved(url: url, line: line)
                    await cache.set(key, resolved)
                    return resolved
                }
            }
        }
        throw HuyaError.noPlayback
    }

    /// 并发校验画质，只保留真正可用的项，避免界面上出现点了就播不了的选项。
    static func verifiedQualities(
        lines: [HuyaLine],
        qualities: [HuyaQuality],
        viewerUid: Int64,
        preferred: HuyaLine?,
        lineOrder: [String] = ["AL", "TX", "HS"]
    ) async -> [HuyaQuality] {
        let targets = Array(qualities.prefix(12))
        let workLine = preferred ?? ordered(lines, lineOrder: lineOrder).first
        let available: Set<Int> = await withTaskGroup(of: (Int, Bool).self) { group in
            for quality in targets {
                group.addTask {
                    let resolved = try? await resolve(
                        lines: lines,
                        quality: quality,
                        viewerUid: viewerUid,
                        preferred: workLine,
                        lineOrder: lineOrder
                    )
                    return (quality.bitRate, resolved != nil)
                }
            }
            var set = Set<Int>()
            for await (bitRate, ok) in group where ok {
                set.insert(bitRate)
            }
            return set
        }
        return targets.filter { available.contains($0.bitRate) }
    }
}
