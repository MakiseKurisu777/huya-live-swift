import Foundation

/// 虎牙弹幕协议包构造与解析。
///
/// 协议要点（均在真实链路上实测）：
/// - 加入房间用 command 16，负载是订阅组列表；心跳用 command 20；
/// - 外层结构：`tag0` 是 command，`tag1` 是 body；
/// - 推送结构：**`tag1` 是 uri，`tag2` 是负载**；
/// - 外层 command 7 是单条推送，command 22 是批量推送（body 的 `tag1` 是推送结构列表）；
/// - uri 1400 是聊天弹幕，6501 是礼物，6110 是系统类消息，8006 是热度。
enum HuyaDanmakuPacket {
    static let joinCommand: Int64 = 16
    static let heartbeatCommand: Int64 = 20

    /// 订阅房间组。虎牙按主播频道 ID 订阅 live 与 chat 两个组。
    static func join(topSid: Int64) -> Data {
        let group = TarsWriter()
        group.writeStringList(["live:\(topSid)", "chat:\(topSid)"], tag: 0)
        group.writeString("", tag: 1)

        let command = TarsWriter()
        command.writeInt(joinCommand, tag: 0)
        command.writeBytes(group.bytes, tag: 1)
        return command.data
    }

    static func heartbeat() -> Data {
        let command = TarsWriter()
        command.writeInt(heartbeatCommand, tag: 0)
        command.writeBytes([], tag: 1)
        return command.data
    }

    private static func pushReaders(_ data: Data) -> [TarsReader] {
        let outer = TarsReader(data)
        let command = outer.readInt(tag: 0)
        let body = outer.readBytes(tag: 1)
        guard !body.isEmpty else { return [] }

        if command == 7 {
            return [TarsReader(body)]
        }
        if command == 22 {
            return TarsReader(body).structList(tag: 1).map { TarsReader($0) }
        }
        return []
    }

    /// 解析一条推送里的全部消息。
    static func decode(_ data: Data) -> [HuyaDanmakuMessage] {
        var result: [HuyaDanmakuMessage] = []
        for reader in pushReaders(data) {
            let uri = reader.readInt(tag: 1)
            let payload = reader.readBytes(tag: 2)
            guard !payload.isEmpty else { continue }
            let inner = TarsReader(payload)

            switch uri {
            case 1400:
                var nick = ""
                if let senderBytes = inner.structBytes(tag: 0) {
                    nick = TarsReader(senderBytes).readString(tag: 2)
                }
                let content = inner.readString(tag: 3)
                guard !content.isEmpty else { continue }
                var color: UInt32?
                if let formatBytes = inner.structBytes(tag: 6) {
                    let raw = TarsReader(formatBytes).readInt(tag: 0)
                    if raw > 0 { color = UInt32(truncatingIfNeeded: raw) }
                }
                result.append(
                    HuyaDanmakuMessage(kind: .chat, userName: nick, content: content, colorHex: color)
                )
            case 6501:
                let sender = inner.readString(tag: 6)
                let giftName = inner.readString(tag: 20)
                guard !giftName.isEmpty else { continue }
                result.append(
                    HuyaDanmakuMessage(kind: .gift(giftName: giftName), userName: sender, content: "")
                )
            case 6110:
                let nick = inner.readString(tag: 1)
                guard !nick.isEmpty else { continue }
                result.append(HuyaDanmakuMessage(kind: .system, userName: nick, content: ""))
            case 8006:
                result.append(
                    HuyaDanmakuMessage(kind: .popularity(inner.readInt(tag: 0)), userName: "", content: "")
                )
            default:
                continue
            }
        }
        return result
    }
}
