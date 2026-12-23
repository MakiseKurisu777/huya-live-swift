import CryptoKit
import Foundation

/// 当前观众身份。匿名访问时 uid 为 0、cookie 为空；登录且拿到会话令牌时才允许发言。
struct HuyaViewer: Equatable {
    let uid: Int64
    let guid: String
    let cookie: String
    let canSend: Bool
}

/// 一次 WUP 调用的回应。
struct HuyaWupReply {
    let requestId: Int
    /// TUP 状态里的结果码（缺失时为 0），或空键返回值。
    let code: Int
    /// `SendMessageRsp.iStatus`。
    let status: Int
    /// `SendMessageRsp.sToast`，虎牙给观众看的拒绝原因。
    let toast: String

    /// 这条弹幕没发出去时给观众的说明；成功返回 nil。
    var sendRefusal: String? {
        if code == 905 || status == 905 {
            return "发送失败：虎牙要求账号绑定手机，或登录状态已失效，请在虎牙确认后重新登录（错误码 905）"
        }
        if status != 0 && !toast.isEmpty { return "发送失败：\(toast)" }
        if code != 0 { return "发送失败（虎牙错误码 \(code)）" }
        return nil
    }
}

enum HuyaDanmakuFrame {
    case messages([HuyaDanmakuMessage])
    case wupReply(HuyaWupReply)
}

/// 虎牙弹幕协议包构造与解析（基于 2026 年 12 月线上协议）。
///
/// 协议要点：
/// - 连接：`wss://wsapi.huya.com/`，登录后带 `baseinfo` 查询参数（Tars 结构、Base64）；
/// - 订阅：command 16，组名按**主播 uid** 订阅 `live:<uid>` 与 `chat:<uid>`；
/// - 心跳：command 20，每 30 秒一次（完整字段 `00141d000c2c36004c`）；
/// - 推送：command 7 单条（`tag1` uri、`tag2` 负载），command 22 批量
///   （`tag0` 组名、`tag1` 为 list<struct>，每项 `tag0` uri、`tag1` 负载）；
/// - 发弹幕：command 3（WUP 请求，`liveui.sendMessage`），回应 command 4。
enum HuyaDanmakuPacket {
    static let joinCommand: Int64 = 16
    static let heartbeatCommand: Int64 = 20
    static let wupRequestCommand: Int64 = 3
    static let wupResponseCommand: Int64 = 4
    static let webUA = "webh5&2604281646&websocket"

    /// 订阅直播间广播组。虎牙网页端按主播 uid 订阅。
    static func join(anchorUid: Int64) -> Data {
        let group = TarsWriter()
        group.writeStringList(["live:\(anchorUid)", "chat:\(anchorUid)"], tag: 0)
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
        command.writeInt(0, tag: 2)
        command.writeString("", tag: 3)
        command.writeInt(0, tag: 4)
        return command.data
    }

    /// 登录态连接地址：身份放进 `baseinfo`（base64 编码的 Tars 结构）。
    static func authenticatedURL(uid: Int64, guid: String) -> URL? {
        let info = TarsWriter()
        info.writeInt(uid, tag: 0)
        info.writeString(guid, tag: 1)
        info.writeString(webUA, tag: 2)
        info.writeString("HUYA&ZH&2052", tag: 3)
        info.writeString("", tag: 4)
        info.writeString("", tag: 5)
        info.writeInt(0, tag: 6)
        info.writeString("", tag: 7)
        info.writeString("", tag: 8)
        info.writeString("", tag: 9)
        info.writeStringMap(["HUYA_NET": "0", "HUYA_VSDKUA": webUA], tag: 10)

        var components = URLComponents(string: "wss://wsapi.huya.com/")
        components?.queryItems = [URLQueryItem(name: "baseinfo", value: info.data.base64EncodedString())]
        return components?.url
    }

    /// 构造一条 `liveui.sendMessage` 的 WebSocket 帧（command 3）。
    static func sendMessageFrame(
        viewerUid: Int64,
        guid: String,
        cookie: String,
        presenterUid: Int64,
        topSid: Int64,
        subSid: Int64,
        content: String,
        requestId: Int,
        traceId: String
    ) -> Data {
        // HYSendMessageReq（tars struct）
        let req = TarsWriter()
        // tag0 HYUserId
        req.writeStructBegin(tag: 0)
        req.writeInt(viewerUid, tag: 0)
        req.writeString(guid, tag: 1)
        req.writeString("", tag: 2)
        req.writeString(webUA, tag: 3)
        req.writeString(cookie, tag: 4)
        req.writeInt(0, tag: 5)
        req.writeString("Chrome", tag: 6)
        req.writeString("", tag: 7)
        req.writeStructEnd()

        req.writeInt(topSid, tag: 1)
        req.writeInt(subSid == 0 ? topSid : subSid, tag: 2)
        req.writeString(content, tag: 3)
        req.writeInt(0, tag: 4)

        // tag5 HYContentFormat
        req.writeStructBegin(tag: 5)
        req.writeInt(-1, tag: 0)
        req.writeInt(4, tag: 1)
        req.writeInt(0, tag: 2)
        req.writeInt(-1, tag: 3)
        req.writeInt(-1, tag: 4)
        req.writeInt(-1, tag: 5)
        req.writeStructEnd()

        // tag6 HYBulletFormat
        req.writeStructBegin(tag: 6)
        req.writeInt(-1, tag: 0)
        req.writeInt(4, tag: 1)
        req.writeInt(0, tag: 2)
        req.writeInt(1, tag: 3)
        req.writeInt(0, tag: 4)
        req.writeStructBegin(tag: 5)
        req.writeInt(0, tag: 0)
        req.writeInt(0, tag: 1)
        req.writeInt(-1, tag: 2)
        req.writeInt(100, tag: 3)
        req.writeInt(-1, tag: 4)
        req.writeInt(100, tag: 5)
        req.writeString("", tag: 6)
        req.writeInt(-1, tag: 7)
        req.writeInt(-1, tag: 8)
        req.writeStructEnd()
        req.writeEmptyList(tag: 6)
        req.writeInt(0, tag: 7)
        req.writeInt(-1, tag: 8)
        req.writeStructEnd()

        req.writeEmptyList(tag: 7)
        req.writeInt(presenterUid > 0 ? presenterUid : topSid, tag: 8)
        req.writeEmptyList(tag: 9)

        // tag10 HYSendMessageFormat
        req.writeStructBegin(tag: 10)
        req.writeInt(0, tag: 0)
        req.writeInt(0, tag: 1)
        req.writeInt(0, tag: 2)
        req.writeStructEnd()

        req.writeInt(0, tag: 11)

        // TUP newData：map<"tReq", bytes>
        let payload = TarsWriter()
        payload.writeBytesMap([("tReq", req.bytes)], tag: 0)

        // RequestPacket
        let packet = TarsWriter()
        packet.writeInt(3, tag: 1)
        packet.writeInt(0, tag: 2)
        packet.writeInt(0, tag: 3)
        packet.writeInt(Int64(requestId), tag: 4)
        packet.writeString("liveui", tag: 5)
        packet.writeString("sendMessage", tag: 6)
        packet.writeBytes(payload.bytes, tag: 7)
        packet.writeInt(0, tag: 8)
        packet.writeStringMap([:], tag: 9)
        packet.writeStringMap([:], tag: 10)

        var wup: [UInt8] = []
        let total = UInt32(packet.bytes.count + 4)
        wup.append(UInt8((total >> 24) & 0xff))
        wup.append(UInt8((total >> 16) & 0xff))
        wup.append(UInt8((total >> 8) & 0xff))
        wup.append(UInt8(total & 0xff))
        wup.append(contentsOf: packet.bytes)

        let digest = Insecure.MD5.hash(data: Data(wup)).map { String(format: "%02x", $0) }.joined()

        // WebSocketCommand
        let command = TarsWriter()
        command.writeInt(wupRequestCommand, tag: 0)
        command.writeBytes(wup, tag: 1)
        command.writeInt(Int64(requestId), tag: 2)
        command.writeString(traceId, tag: 3)
        command.writeInt(0, tag: 4)
        command.writeInt(0, tag: 5)
        command.writeString(digest, tag: 6)
        return command.data
    }

    /// 解析一帧 WebSocket 数据。发弹幕的 WUP 回应与消息推送分开返回。
    static func parse(_ data: Data) -> [HuyaDanmakuFrame] {
        let outer = TarsReader(data)
        let command = outer.readInt(tag: 0)
        switch command {
        case wupResponseCommand:
            let wup = outer.readBytes(tag: 1)
            guard !wup.isEmpty else { return [] }
            return [.wupReply(parseWupReply(wup))]
        case 7:
            let body = outer.readBytes(tag: 1)
            guard !body.isEmpty else { return [] }
            let messages = decodePushReader(TarsReader(body))
            return messages.isEmpty ? [] : [.messages(messages)]
        case 22:
            let body = outer.readBytes(tag: 1)
            guard !body.isEmpty else { return [] }
            let group = TarsReader(body)
            _ = group.readString(tag: 0)
            var result: [HuyaDanmakuMessage] = []
            for item in group.structList(tag: 1) {
                let entry = TarsReader(item)
                let uri = entry.readInt(tag: 0)
                let payload = entry.readBytes(tag: 1)
                guard uri > 0, !payload.isEmpty else { continue }
                result.append(contentsOf: decodePayload(uri: uri, payload: payload))
            }
            return result.isEmpty ? [] : [.messages(result)]
        default:
            return []
        }
    }

    private static func decodePushReader(_ reader: TarsReader) -> [HuyaDanmakuMessage] {
        let uri = reader.readInt(tag: 1)
        let payload = reader.readBytes(tag: 2)
        guard uri > 0, !payload.isEmpty else { return [] }
        return decodePayload(uri: uri, payload: payload)
    }

    private static func decodePayload(uri: Int64, payload: [UInt8]) -> [HuyaDanmakuMessage] {
        let inner = TarsReader(payload)

        switch uri {
        case 1400:
            var uid: Int64 = 0
            var nick = ""
            if let senderBytes = inner.structBytes(tag: 0) {
                let sender = TarsReader(senderBytes)
                uid = sender.readInt(tag: 0)
                nick = sender.readString(tag: 2)
            }
            let content = inner.readString(tag: 3)
            guard !content.isEmpty else { return [] }
            var color: UInt32?
            if let formatBytes = inner.structBytes(tag: 6) {
                let raw = TarsReader(formatBytes).readInt(tag: 0)
                if raw > 0 { color = UInt32(truncatingIfNeeded: raw) }
            }
            return [HuyaDanmakuMessage(kind: .chat, userName: nick, content: content, colorHex: color, userUid: uid)]
        case 6501:
            let sender = inner.readString(tag: 6)
            let giftName = inner.readString(tag: 20)
            guard !giftName.isEmpty else { return [] }
            return [HuyaDanmakuMessage(kind: .gift(giftName: giftName), userName: sender, content: "")]
        case 6110:
            let nick = inner.readString(tag: 1)
            guard !nick.isEmpty else { return [] }
            return [HuyaDanmakuMessage(kind: .system, userName: nick, content: "")]
        case 8006:
            return [HuyaDanmakuMessage(kind: .popularity(inner.readInt(tag: 0)), userName: "", content: "")]
        case 8001:
            return [HuyaDanmakuMessage(kind: .notice("主播已下播或断流"), userName: "", content: "")]
        case 8000:
            return [HuyaDanmakuMessage(kind: .notice("主播开始直播"), userName: "", content: "")]
        default:
            return []
        }
    }

    /// 解析 command 4 里的 WUP 回应（含 4 字节长度头）。
    static func parseWupReply(_ wup: [UInt8]) -> HuyaWupReply {
        let reader = TarsReader(wup, position: wup.count >= 4 ? 4 : 0)
        let requestId = Int(reader.readInt(tag: 4))
        let statusMap = reader.readStringMap(tag: 10)
        var code = Int(statusMap["STATUS_RESULT_CODE"] ?? "0") ?? 0
        let buffer = reader.readBytes(tag: 7)
        var status = 0
        var toast = ""
        if !buffer.isEmpty {
            let newData = TarsReader(buffer).readBytesMap(tag: 0)
            if code == 0, let returned = newData[""] {
                code = Int(TarsReader(returned).readInt(tag: 0))
            }
            if let rsp = newData["tRsp"] {
                let rspReader = TarsReader(rsp)
                status = Int(rspReader.readInt(tag: 0))
                toast = rspReader.readString(tag: 2).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return HuyaWupReply(requestId: requestId, code: code, status: status, toast: toast)
    }
}