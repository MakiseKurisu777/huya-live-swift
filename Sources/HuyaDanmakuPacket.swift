import Foundation

/// 虎牙弹幕协议包构造与解析。
///
/// 协议要点：
/// - 加入房间用 command 16，负载是订阅组列表
/// - 心跳用 command 20
/// - 推送的外层 command 为 7（单条）或 22（批量）
/// - uri 1400 是聊天弹幕，8006 是热度，8001 是直播结束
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

    /// 解析一条推送里的全部弹幕与热度消息。
    static func decode(_ data: Data) -> [HuyaDanmakuMessage] {
        var result: [HuyaDanmakuMessage] = []
        for reader in pushReaders(data) {
            let uri = reader.readInt(tag: 0)
            let payload = reader.readBytes(tag: 1)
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

    /// 判断推送是否表示直播已结束。
    static func isStreamEnded(_ data: Data, presenterUid: Int64) -> Bool {
        for reader in pushReaders(data) {
            guard reader.readInt(tag: 0) == 8001 else { continue }
            let payload = reader.readBytes(tag: 1)
            guard !payload.isEmpty else { continue }
            let uid = TarsReader(payload).readInt(tag: 0)
            if uid == 0 || uid == presenterUid { return true }
        }
        return false
    }
}