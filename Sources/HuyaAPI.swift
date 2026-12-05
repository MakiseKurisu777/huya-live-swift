import Foundation

/// 虎牙 HTTP 接口。
///
/// 所有端点与参数均来自对虎牙网页端协议的实测，响应按运行期形态宽松解析。
enum HuyaAPI {
    static let base = "https://www.huya.com"
    /// 房间页与 WUP 请求使用的 SDK 标识。
    static let sdkUserAgent = "HYSDK(Windows,30000002)_APP(pc_exe&7100004&official)_SDK(trans&2.40.0.6448)"
    static let browserUserAgent = "Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36 Edg/117.0.0.0"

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

    private static func sdkHeaders() -> [String: String] {
        ["User-Agent": sdkUserAgent, "Origin": base, "Referer": base]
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
        var cover = item["screenshot"]?.stringValue ?? ""
        if !cover.contains("?") {
            cover += "?x-oss-process=style/w338_h190&"
        }
        let title = item["introduction"]?.nonEmpty ?? item["roomName"]?.nonEmpty ?? ""
        return HuyaRoom(
            roomId: roomId,
            title: title,
            nick: item["nick"]?.stringValue ?? "",
            avatar: item["avatar180"]?.stringValue ?? "",
            cover: cover,
            areaName: item["gameFullName"]?.stringValue ?? "",
            popularity: item["totalCount"]?.stringValue ?? "",
            isPaid: false
        )
    }

    // MARK: - 搜索

    /// 搜索当前开播的房间。虎牙搜索只返回正在直播的结果。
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
        return root["response"]?["3"]?["docs"]?.array.compactMap { item -> HuyaRoom? in
            guard let roomId = item["room_id"]?.nonEmpty else { return nil }
            var cover = item["game_screenshot"]?.stringValue ?? ""
            if !cover.contains("?") {
                cover += "?x-oss-process=style/w338_h190&"
            }
            let title = item["game_introduction"]?.nonEmpty ?? item["game_roomName"]?.nonEmpty ?? ""
            return HuyaRoom(
                roomId: roomId,
                title: title,
                nick: item["game_nick"]?.stringValue ?? "",
                avatar: item["game_imgUrl"]?.stringValue ?? "",
                cover: cover,
                areaName: item["gameName"]?.stringValue ?? "",
                popularity: item["game_total_count"]?.stringValue ?? "",
                isPaid: parsePaid(item["isRoomPay"])
            )
        } ?? []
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

    private static func firstCapture(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range), match.numberOfRanges > 1 else {
            return nil
        }
        guard let captured = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[captured])
    }

    /// 房间详情。播放线路与画质来自页面内嵌的 `stream` 对象。
    static func roomDetail(roomId: String) async throws -> HuyaRoomDetail {
        let data = try await get("\(base)/\(roomId)", headers: sdkHeaders())
        guard let html = String(data: data, encoding: .utf8) else { throw HuyaError.parseFailed }

        guard let roomRaw = firstCapture(html, pattern: #"var\s+TT_ROOM_DATA\s*=\s*(\{[^\n]*\})"#),
              let streamRaw = firstCapture(html, pattern: #"stream:\s*(\{[\s\S]*?\n\s*\})"#),
              let roomData = try? JSONValue.parse(Data(roomRaw.utf8)),
              let stream = try? JSONValue.parse(Data(streamRaw.utf8))
        else {
            throw HuyaError.parseFailed
        }

        let streamData = stream["data"]?[0]
        let liveInfo = streamData?["gameLiveInfo"]
        let streamInfoList = streamData?["gameStreamInfoList"]?.array ?? []
        let multiStream = stream["vMultiStreamInfo"]?.array ?? []

        let state = roomData["state"]?.stringValue ?? ""
        let isReplay = parsePaid(roomData["isReplay"])
        let isLiving = state == "ON" && !isReplay

        var topSid: Int64 = 0
        var subSid: Int64 = 0
        var lines: [HuyaLine] = []

        if isLiving, let first = streamInfoList.first {
            topSid = first["lChannelId"]?.intValue ?? 0
            subSid = first["lSubChannelId"]?.intValue ?? 0
            for item in streamInfoList {
                guard let hlsBase = item["sHlsUrl"]?.nonEmpty else { continue }
                lines.append(
                    HuyaLine(
                        cdnBase: hlsBase,
                        streamName: item["sStreamName"]?.stringValue ?? "",
                        antiCode: item["sHlsAntiCode"]?.stringValue ?? "",
                        cdnType: item["sCdnType"]?.stringValue ?? ""
                    )
                )
            }
        }

        var qualities: [HuyaQuality] = multiStream.compactMap { item in
            let name = item["sDisplayName"]?.stringValue ?? ""
            if name.contains("HDR") { return nil }
            return HuyaQuality(bitRate: Int(item["iBitRate"]?.intValue ?? 0), name: name)
        }
        if qualities.isEmpty {
            qualities = [HuyaQuality(bitRate: 0, name: "原画")]
        }

        let room = HuyaRoom(
            roomId: roomId,
            title: liveInfo?["introduction"]?.stringValue ?? "",
            nick: liveInfo?["nick"]?.stringValue ?? "",
            avatar: liveInfo?["avatar180"]?.stringValue ?? "",
            cover: liveInfo?["screenshot"]?.stringValue ?? "",
            areaName: liveInfo?["gameFullName"]?.stringValue ?? "",
            popularity: liveInfo?["totalCount"]?.nonEmpty ?? liveInfo?["userCount"]?.stringValue ?? "",
            isPaid: parsePaid(roomData["isPayRoom"])
        )

        return HuyaRoomDetail(
            room: room,
            lines: lines,
            qualities: qualities,
            topSid: topSid,
            subSid: subSid,
            presenterUid: liveInfo?["uid"]?.intValue ?? 0,
            isLiving: isLiving
        )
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
