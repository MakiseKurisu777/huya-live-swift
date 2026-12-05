import Foundation

/// 虎牙 HLS 播放地址构造。
enum HuyaPlayURL {
    /// 播放地址及其签名租约。
    struct Lease {
        let url: URL
        let invalidAt: Date
        let refreshAt: Date

        func needsRefresh(now: Date = Date()) -> Bool { now >= refreshAt }
        func isExpired(now: Date = Date()) -> Bool { now >= invalidAt }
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

    /// 构造 HLS 播放地址。原画（bitRate 为 0）不带 ratio 参数。
    static func hlsURL(
        line: HuyaLine,
        quality: HuyaQuality,
        viewerUid: Int64,
        now: Date = Date()
    ) throws -> Lease {
        let signed = try sign(stream: line.streamName, viewerUid: viewerUid, antiCode: line.antiCode, now: now)
        var query = signed.query
        if !query.contains("codec=") {
            query += "&codec=264"
        }
        query = HuyaAntiCode.replaceQueryParameter(
            query,
            key: "ratio",
            value: quality.bitRate > 0 ? "\(quality.bitRate)" : nil
        )

        var base = line.cdnBase
        if base.hasPrefix("http://") {
            base = "https://" + base.dropFirst("http://".count)
        }
        while base.hasSuffix("/") {
            base.removeLast()
        }

        let urlString = "\(base)/\(line.streamName).m3u8?\(query)"
        guard let url = URL(string: urlString) else {
            throw HuyaError.invalidURL
        }
        return Lease(
            url: url,
            invalidAt: signed.expiresAt,
            refreshAt: signed.expiresAt.addingTimeInterval(-30)
        )
    }
}