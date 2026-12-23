import Foundation

enum HuyaError: LocalizedError {
    case invalidURL
    case badStatus
    case parseFailed
    case notLiving
    case noPlayback

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "请求地址无效"
        case .badStatus: return "虎牙接口返回异常状态"
        case .parseFailed: return "虎牙页面结构已变化，解析失败"
        case .notLiving: return "该主播当前未开播"
        case .noPlayback: return "未获取到可用的播放线路"
        }
    }
}

/// 顶级分区（虎牙固定四个业务线）。
struct HuyaCategory: Identifiable, Hashable {
    let id: String
    let name: String
    var areas: [HuyaArea] = []
}

/// 二级分区（游戏）。
struct HuyaArea: Identifiable, Hashable, Codable {
    let id: String
    let name: String
    let pic: String
    let parentId: String
}

struct HuyaRoom: Identifiable, Hashable, Codable {
    let roomId: String
    let title: String
    let nick: String
    let avatar: String
    let cover: String
    let areaName: String
    /// 虎牙返回的是热度，不是真实在线人数。
    let popularity: String
    let isPaid: Bool

    var id: String { roomId }
}

struct HuyaQuality: Identifiable, Hashable {
    let bitRate: Int
    let name: String

    var id: Int { bitRate }
}

/// 一条 HLS 播放线路。
struct HuyaLine: Hashable {
    let cdnBase: String
    let streamName: String
    let antiCode: String
    let cdnType: String
    /// 播放列表后缀，虎牙当前固定为 m3u8。
    let suffix: String
    let channelId: Int64
    let subChannelId: Int64
    let presenterUid: Int64
}

/// 主播资料，来自房间页 `roomInfo.tProfileInfo`。
struct HuyaProfile: Hashable, Codable {
    let uid: Int64
    let nick: String
    let avatar: String
    let roomId: String
}

/// 直播回放，来自房间页 `roomInfo.tReplayInfo.tReplayVideoInfo`。
struct HuyaReplay: Hashable {
    let url: String
}

struct HuyaRoomDetail {
    let room: HuyaRoom
    let lines: [HuyaLine]
    let qualities: [HuyaQuality]
    /// 弹幕订阅用的频道 ID。
    let topSid: Int64
    let subSid: Int64
    /// 主播 uid，用于识别直播结束推送。
    let presenterUid: Int64
    /// 房间页 `eLiveStatus`：实测 2 为直播中，3 为未开播，1 为在列表中但没有流。
    let isLiving: Bool
    let profile: HuyaProfile?
    let replay: HuyaReplay?
    /// 主播公告，房间页 `welcomeText`。
    let notice: String
    /// 相关推荐直播，房间页 `roomRecommendLiveList`。
    let recommends: [HuyaRoom]
}

/// 弹幕消息。
struct HuyaDanmakuMessage: Identifiable, Equatable {
    enum Kind: Equatable {
        case chat
        case popularity(Int64)
        /// 礼物消息，携带礼物名。
        case gift(giftName: String)
        /// 系统类消息（贵族进场等）。
        case system
        /// 开播 / 下播类通知。
        case notice(String)
    }

    let id: UUID
    let kind: Kind
    let userName: String
    let content: String
    let colorHex: UInt32?
    let userUid: Int64
    let isOwn: Bool

    init(
        kind: Kind,
        userName: String,
        content: String,
        colorHex: UInt32? = nil,
        userUid: Int64 = 0,
        isOwn: Bool = false
    ) {
        self.id = UUID()
        self.kind = kind
        self.userName = userName
        self.content = content
        self.colorHex = colorHex
        self.userUid = userUid
        self.isOwn = isOwn
    }
}

/// 发送弹幕失败的原因，直接展示给用户。
struct HuyaSendError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}
