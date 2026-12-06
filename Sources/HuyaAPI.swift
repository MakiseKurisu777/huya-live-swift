import Foundation

/// 虎牙 HTTP 接口。
///
/// 所有端点与参数均来自对虎牙网页端协议的实测，响应按运行期形态宽松解析。
enum HuyaAPI {
    static let base = "https://www.huya.com"
    /// 房间页与 WUP 请求使用的 SDK 标识。
    static let sdkUserAgent = "HYSDK(Windows,30000002)_APP(pc_exe&7100004&official)_SDK(trans&2.40.0.6448)"
    static let browserUserAgent = "Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36 Edg/117.0.0.0"
    /// 登录必须用桌面 UA：虎牙移动端页面不含任何登录入口。
    static let desktopUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    static let topCategories: [HuyaCategory] = [
        HuyaCategory(id: "1", name: "网游"),
        HuyaCategory(id: "2", name: "单机"),
        HuyaCategory(id: "8", name: "娱乐"),
        HuyaCategory(id: "3", name: "手游"),
    ]

    // MARK: - 传输

    private static func makeURL(_ base: String, _ items: [(String, String)]) -> String {
        guard var components = URLComponents(string: base) else { return base }
        components.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.string ?? base
    }

    private static func browserHeaders() -> [String: String] {
        ["User-Agent": browserUserAgent, "Origin": base, "Referer": base + "/"]
    }

    private static func get(_ urlString: String, headers: [String: String]) async throws -> Data {
        guard let url = URL(string: urlString) else { throw HuyaError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw HuyaError.badStatus
        }
        return data
    }

    /// 虎牙大量封面与播放地址仍然是 http，iOS 的 ATS 会直接拦截。
    /// 实测把同一地址换成 https 后同样返回 200，因此统一升级协议。
    static func httpsURL(_ raw: String) -> String {
        if raw.hasPrefix("http://") {
            return "https://" + raw.dropFirst("http://".count)
        }
        if raw.hasPrefix("//") {
            return "https:" + raw
        }
        return raw
    }

    // MARK: - 分区

    /// 二级分区列表。`gid` 字段历史上出现过对象、数字、字符串多种形态。
    static func areas(bussType: String) async throws -> [HuyaArea] {
        let url = makeURL("https://live.cdn.huya.com/liveconfig/game/bussLive", [("bussType", bussType)])
        let data = try await get(url, headers: ["User-Agent": browserUserAgent])
        let root = try JSONValue.parse(data)
        return root["data"]?.array.compactMap { item -> HuyaArea? in
            let gid = normalizeGid(item["gid"])
            guard !gid.isEmpty else { return nil }
            return HuyaArea(
                id: gid,
                name: item["gameFullName"]?.stringValue ?? "",
                pic: "https://huyaimg.msstatic.com/cdnimage/game/\(gid)-MS.jpg",
                parentId: bussType
            )
        } ?? []
    }

    private static func normalizeGid(_ value: JSONValue?) -> String {
        guard let value else { return "" }
        if case .object = value {
            let raw = value["value"]?.stringValue ?? ""
            return raw.split(separator: ",").first.map(String.init) ?? ""
        }
        if case .number(let double) = value {
            return String(Int64(double))
        }
        return value.stringValue
    }

    // MARK: - 房间列表

    /// 分区或推荐房间列表。`gameId` 为 nil 时返回全站推荐。
    static func rooms(gameId: String?, page: Int) async throws -> [HuyaRoom] {
        var items: [(String, String)] = [
            ("m", "LiveList"),
            ("do", "getLiveListByPage"),
            ("tagAll", "0"),
            ("page", String(page)),
        ]
        if let gameId, !gameId.isEmpty {
            items.append(("gameId", gameId))
        }
        let url = makeURL(base + "/cache.php", items)
        let data = try await get(url, headers: browserHeaders())
        let root = try JSONValue.parse(data)
        return root["data"]?["datas"]?.array.compactMap { parseListRoom($0) } ?? []
    }

    private static func parseListRoom(_ item: JSONValue) -> HuyaRoom? {
        guard let roomId = item["profileRoom"]?.nonEmpty else { return nil }
        let cover = httpsURL(item["screenshot"]?.stringValue ?? "")
        let title = item["introduction"]?.nonEmpty ?? item["roomName"]?.nonEmpty ?? ""
        return HuyaRoom(
            roomId: roomId,
            title: title,
            nick: item["nick"]?.stringValue ?? "",
            avatar: httpsURL(item["avatar180"]?.stringValue ?? ""),
            cover: cover,
            areaName: item["gameFullName"]?.stringValue ?? "",
            popularity: item["totalCount"]?.stringValue ?? "",
            isPaid: false
        )
    }

    // MARK: - 搜索

    /// 搜索当前开播的房间。虎牙搜索只返回正在直播的结果。
    ///
    /// `response.3` 是带封面的直播房间；为空时回退到 `response.1`（主播维度结果，无封面）。
    static func search(keyword: String, page: Int, pageSize: Int = 30) async throws -> [HuyaRoom] {
        let size = min(max(pageSize, 1), 50)
        let url = makeURL("https://search.cdn.huya.com/", [
            ("m", "Search"),
            ("do", "getSearchContent"),
            ("q", keyword),
            ("uid", "0"),
            ("v", "4"),
            ("typ", "-5"),
            ("livestate", "0"),
            ("rows", String(size)),
            ("start", String((page - 1) * size)),
        ])
        let data = try await get(url, headers: ["User-Agent": browserUserAgent])
        let root = try JSONValue.parse(data)
        let response = root["response"]

        var result: [HuyaRoom] = []
        var seen = Set<String>()

        for item in response?["3"]?["docs"]?.array ?? [] {
            guard let roomId = item["room_id"]?.nonEmpty, seen.insert(roomId).inserted else { continue }
            result.append(
                HuyaRoom(
                    roomId: roomId,
                    title: item["game_introduction"]?.nonEmpty ?? item["game_roomName"]?.nonEmpty ?? "",
                    nick: item["game_nick"]?.stringValue ?? "",
                    avatar: httpsURL(item["game_imgUrl"]?.stringValue ?? ""),
                    cover: httpsURL(item["game_screenshot"]?.stringValue ?? ""),
                    areaName: item["gameName"]?.stringValue ?? "",
                    popularity: item["game_total_count"]?.stringValue ?? "",
                    isPaid: parsePaid(item["isRoomPay"])
                )
            )
        }

        if result.isEmpty {
            for item in response?["1"]?["docs"]?.array ?? [] {
                guard let roomId = item["room_id"]?.nonEmpty, seen.insert(roomId).inserted else { continue }
                result.append(
                    HuyaRoom(
                        roomId: roomId,
                        title: item["live_intro"]?.nonEmpty ?? "",
                        nick: item["game_nick"]?.stringValue ?? "",
                        avatar: httpsURL(item["game_avatarUrl180"]?.stringValue ?? ""),
                        cover: "",
                        areaName: item["game_name"]?.stringValue ?? "",
                        popularity: "",
                        isPaid: false
                    )
                )
            }
        }

        return result
    }

    private static func parsePaid(_ value: JSONValue?) -> Bool {
        guard let value, !value.isNull else { return false }
        switch value {
        case .bool(let flag): return flag
        case .number(let double): return double != 0
        case .string(let text):
            if let number = Int64(text) { return number != 0 }
            return text.lowercased() == "true"
        default: return false
        }
    }

    // MARK: - 房间详情

    /// 房间详情。
    ///
    /// 虎牙房间页已改版：直播数据放在 `window.HNF_GLOBAL_INIT` 里，结构为
    /// `roomInfo.tLiveInfo`（房间信息）、`tLiveInfo.tLiveStreamInfo`（线路与画质）、
    /// `roomInfo.tProfileInfo`（主播资料）、`roomInfo.tReplayInfo`（回放）。
    /// 房间页必须用浏览器 UA 请求，SDK UA 只会拿到不含数据的空壳页。
    ///
    /// 是否在直播以 `roomInfo.eLiveStatus` 为准：实测 2 为直播中，3 为未开播，
    /// 1 为出现在列表里但没有流。用「有没有流」判断会把未开播的房间误报成解析失败。
    static func roomDetail(roomId: String) async throws -> HuyaRoomDetail {
        let data = try await get("\(base)/\(roomId)", headers: browserHeaders())
        guard let html = String(data: data, encoding: .utf8),
              let raw = globalInitJSON(in: html),
              let root = try? JSONValue.parse(Data(raw.utf8))
        else {
            throw HuyaError.parseFailed
        }

        let roomInfo = root["roomInfo"]
        let live = roomInfo?["tLiveInfo"]
        let profileInfo = roomInfo?["tProfileInfo"]
        let isLiving = (roomInfo?["eLiveStatus"]?.intValue ?? 0) == 2
        let streamInfo = live?["tLiveStreamInfo"]

        var lines: [HuyaLine] = []
        if isLiving {
            for item in streamInfo?["vStreamInfo"]?["value"]?.array ?? [] {
                guard let hlsBase = item["sHlsUrl"]?.nonEmpty else { continue }
                lines.append(
                    HuyaLine(
                        cdnBase: httpsURL(hlsBase),
                        streamName: item["sStreamName"]?.stringValue ?? "",
                        antiCode: item["sHlsAntiCode"]?.stringValue ?? "",
                        cdnType: item["sCdnType"]?.stringValue ?? "",
                        suffix: item["sHlsUrlSuffix"]?.nonEmpty ?? "m3u8",
                        channelId: item["lChannelId"]?.intValue ?? 0,
                        subChannelId: item["lSubChannelId"]?.intValue ?? 0,
                        presenterUid: item["lPresenterUid"]?.intValue ?? 0
                    )
                )
            }
        }

        var qualities: [HuyaQuality] = []
        var seenBitRates = Set<Int>()
        for item in streamInfo?["vBitRateInfo"]?["value"]?.array ?? [] {
            let name = item["sDisplayName"]?.stringValue ?? ""
            guard !name.isEmpty else { continue }
            let bitRate = Int(item["iBitRate"]?.intValue ?? 0)
            guard seenBitRates.insert(bitRate).inserted else { continue }
            qualities.append(HuyaQuality(bitRate: bitRate, name: name))
        }
        // 页面只列出部分档位；实测这些码率在 AL / TX 线路上同样可播。
        // 补充项用码率命名，不编造虎牙的档位名；每一项都会在播放前实测可用才显示。
        for bitRate in [2000, 1200, 800, 500, 0] {
            guard seenBitRates.insert(bitRate).inserted else { continue }
            qualities.append(HuyaQuality(bitRate: bitRate, name: bitRate == 0 ? "原画" : "\(bitRate)K"))
        }

        let room = HuyaRoom(
            roomId: roomId,
            title: live?["sIntroduction"]?.nonEmpty ?? live?["sRoomName"]?.nonEmpty ?? "",
            nick: live?["sNick"]?.nonEmpty ?? profileInfo?["sNick"]?.stringValue ?? "",
            avatar: httpsURL(live?["sAvatar180"]?.stringValue ?? profileInfo?["sAvatar180"]?.stringValue ?? ""),
            cover: httpsURL(live?["sScreenshot"]?.stringValue ?? ""),
            areaName: live?["sGameFullName"]?.stringValue ?? "",
            popularity: live?["lTotalCount"]?.nonEmpty ?? live?["lUserCount"]?.stringValue ?? "",
            isPaid: parsePaid(live?["iIsRoomPay"])
        )

        var profile: HuyaProfile?
        if let profileInfo, let nick = profileInfo["sNick"]?.nonEmpty {
            profile = HuyaProfile(
                uid: profileInfo["lUid"]?.intValue ?? 0,
                nick: nick,
                avatar: httpsURL(profileInfo["sAvatar180"]?.stringValue ?? ""),
                roomId: profileInfo["lProfileRoom"]?.stringValue ?? roomId
            )
        }

        var replay: HuyaReplay?
        if let url = roomInfo?["tReplayInfo"]?["tReplayVideoInfo"]?["sHlsUrl"]?.nonEmpty, !url.isEmpty {
            replay = HuyaReplay(url: httpsURL(url))
        }

        let notice = root["welcomeText"]?.stringValue ?? ""

        var recommends: [HuyaRoom] = []
        var seenRooms = Set<String>()
        for tag in root["roomRecommendLiveList"]?.array ?? [] {
            for item in tag["vList"]?["value"]?.array ?? [] {
                guard let roomId = item["profileRoom"]?.nonEmpty ?? item["roomId"]?.nonEmpty,
                      seenRooms.insert(roomId).inserted
                else {
                    continue
                }
                recommends.append(
                    HuyaRoom(
                        roomId: roomId,
                        title: item["introduction"]?.nonEmpty ?? item["roomName"]?.nonEmpty ?? "",
                        nick: item["nick"]?.stringValue ?? "",
                        avatar: httpsURL(item["avatar180"]?.stringValue ?? ""),
                        cover: httpsURL(item["screenshot"]?.stringValue ?? ""),
                        areaName: item["gameFullName"]?.stringValue ?? "",
                        popularity: item["totalCount"]?.stringValue ?? "",
                        isPaid: false
                    )
                )
            }
        }

        let primary = lines.first
        let linePresenter = primary?.presenterUid ?? 0
        let presenterUid = linePresenter > 0 ? linePresenter : (live?["lUid"]?.intValue ?? 0)

        return HuyaRoomDetail(
            room: room,
            lines: lines,
            qualities: qualities,
            topSid: primary?.channelId ?? 0,
            subSid: primary?.subChannelId ?? 0,
            presenterUid: presenterUid,
            isLiving: isLiving,
            profile: profile,
            replay: replay,
            notice: notice,
            recommends: recommends
        )
    }

    /// 从页面里取出 `HNF_GLOBAL_INIT` 后面那个完整的 JSON 对象。
    private static func globalInitJSON(in html: String) -> String? {
        guard let marker = html.range(of: "HNF_GLOBAL_INIT"),
              let start = html[marker.upperBound...].firstIndex(of: "{")
        else {
            return nil
        }

        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < html.endIndex {
            let character = html[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 {
                    return String(html[start...index])
                }
            }
            index = html.index(after: index)
        }
        return nil
    }

    // MARK: - 匿名身份

    /// 获取匿名观众 uid，用于播放地址签名与弹幕身份。
    static func anonymousUid() async throws -> Int64 {
        guard let url = URL(string: "https://udblgn.huya.com/web/anonymousLogin") else {
            throw HuyaError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(sdkUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(base, forHTTPHeaderField: "Origin")
        request.setValue(base + "/", forHTTPHeaderField: "Referer")
        let body: [String: Any] = [
            "appId": 5002,
            "byPass": 3,
            "context": "",
            "version": "2.4",
            "data": [String: Any](),
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw HuyaError.badStatus
        }
        let root = try JSONValue.parse(data)
        return root["data"]?["uid"]?.intValue ?? 0
    }
}
