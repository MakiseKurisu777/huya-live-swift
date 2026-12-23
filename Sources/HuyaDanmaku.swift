import Combine
import Foundation

/// 虎牙弹幕客户端。
///
/// 负责：WebSocket 连接（自研无压缩客户端）、断线指数退避重连、30 秒心跳、
/// 批量刷新消息（降低 UI 压力），以及通过 `liveui.sendMessage`（WUP/Tars）发送弹幕并解析服务端回应。
@MainActor
final class HuyaDanmaku: ObservableObject {
    enum ConnectionState: Equatable {
        case idle
        case connecting
        case connected
        case reconnecting(Int)

        var isConnected: Bool { self == .connected }
    }

    @Published private(set) var messages: [HuyaDanmakuMessage] = []
    @Published private(set) var popularity: Int64?
    @Published private(set) var connectionState: ConnectionState = .idle
    @Published private(set) var isSending = false
    /// 最近一次断开的原因，用于端上排查弹幕连接问题。
    @Published private(set) var lastDisconnectReason: String?
    /// 每刷新一批消息递增一次，供弹幕浮层与信息流触发滚动，避免监听整个消息数组。
    @Published private(set) var messageSeq = 0
    /// 已累计收到的消息条数（含被 200 条上限裁掉的历史），用于信息流准确统计未读数。
    @Published private(set) var messageTotal = 0

    private struct Config {
        let anchorUid: Int64
        let topSid: Int64
        let subSid: Int64
        let presenterUid: Int64
        let viewer: HuyaViewer
    }

    private final class PendingSend {
        let id: Int
        var continuation: CheckedContinuation<Void, Error>?
        var resumed = false

        init(id: Int) {
            self.id = id
        }

        func succeed() {
            guard !resumed, let continuation else { return }
            resumed = true
            continuation.resume()
        }

        func fail(_ message: String) {
            guard !resumed, let continuation else { return }
            resumed = true
            continuation.resume(throwing: HuyaSendError(message))
        }
    }

    private var config: Config?
    private var socket: HuyaSocket?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var isStopped = true
    private let maxMessages = 200
    private var pendingSends: [Int: PendingSend] = [:]
    private var lastRequestId = 0
    private var ownEchoes: [(content: String, date: Date)] = []
    private var viewerUid: Int64 = 0
    private var bufferedMessages: [HuyaDanmakuMessage] = []
    private var bufferedPopularity: Int64?

    /// 供 SwiftUI 属性初始化器在非隔离上下文里构造。
    nonisolated init() {}

    // MARK: - 连接

    func start(anchorUid: Int64, topSid: Int64, subSid: Int64, presenterUid: Int64, viewer: HuyaViewer) {
        stop()
        guard anchorUid > 0 else { return }
        config = Config(anchorUid: anchorUid, topSid: topSid, subSid: subSid, presenterUid: presenterUid, viewer: viewer)
        viewerUid = viewer.uid
        isStopped = false
        reconnectAttempt = 0
        lastDisconnectReason = nil
        messages.removeAll()
        popularity = nil
        bufferedMessages.removeAll()
        bufferedPopularity = nil
        ownEchoes.removeAll()
        messageSeq = 0
        messageTotal = 0
        connect()
    }

    func stop() {
        isStopped = true
        reconnectTask?.cancel()
        reconnectTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        flushTask?.cancel()
        flushTask = nil
        let old = socket
        socket = nil
        old?.onOpen = nil
        old?.onData = nil
        old?.onClose = nil
        old?.close()
        connectionState = .idle
        failAllPending("弹幕连接已关闭")
        bufferedMessages.removeAll()
        bufferedPopularity = nil
    }

    private func connect() {
        guard !isStopped, let config else { return }
        heartbeatTask?.cancel()
        flushTask?.cancel()
        reconnectTask?.cancel()
        connectionState = reconnectAttempt == 0 ? .connecting : .reconnecting(reconnectAttempt)

        let url: URL
        if config.viewer.uid > 0, !config.viewer.cookie.isEmpty,
           let authURL = HuyaDanmakuPacket.authenticatedURL(uid: config.viewer.uid, guid: config.viewer.guid) {
            url = authURL
        } else {
            url = URL(string: "wss://wsapi.huya.com/")!
        }

        let ws = HuyaSocket(url: url)
        socket = ws
        ws.onOpen = { [weak self, weak ws] in
            guard let self, let ws, self.socket === ws else { return }
            self.handleOpen(ws: ws, config: config)
        }
        ws.onData = { [weak self, weak ws] data in
            guard let self, let ws, self.socket === ws else { return }
            self.consume(data)
        }
        ws.onClose = { [weak self, weak ws] reason in
            guard let self, let ws, self.socket === ws else { return }
            self.socket = nil
            self.handleDisconnect(reason: reason)
        }
        ws.connect()
    }

    private func handleOpen(ws: HuyaSocket, config: Config) {
        ws.send(HuyaDanmakuPacket.join(anchorUid: config.anchorUid))
        ws.send(HuyaDanmakuPacket.heartbeat())
        connectionState = .connected
        reconnectAttempt = 0
        lastDisconnectReason = nil

        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self, weak ws] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, let self, let ws, self.socket === ws else { return }
                ws.send(HuyaDanmakuPacket.heartbeat())
            }
        }
    }

    private func handleDisconnect(reason: String) {
        guard !isStopped else { return }
        heartbeatTask?.cancel()
        heartbeatTask = nil
        failAllPending("弹幕连接已断开，请稍后重试")
        reconnectAttempt += 1
        lastDisconnectReason = reason
        connectionState = .reconnecting(reconnectAttempt)

        let delaySeconds = min(8.0, pow(2.0, Double(min(reconnectAttempt - 1, 3))))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }

    // MARK: - 消息接收

    private func consume(_ data: Data) {
        for frame in HuyaDanmakuPacket.parse(data) {
            switch frame {
            case .wupReply(let reply):
                resolve(reply)
            case .messages(let incoming):
                buffer(incoming)
            }
        }
    }

    /// 大房间弹幕频率很高：先缓存 140ms 合并成一次 UI 更新。
    private func buffer(_ incoming: [HuyaDanmakuMessage]) {
        for message in incoming {
            switch message.kind {
            case .chat:
                if isEchoOfOwn(message) { continue }
                bufferedMessages.append(message)
            case .popularity(let value):
                bufferedPopularity = value
            case .gift, .system, .notice:
                bufferedMessages.append(message)
            }
        }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            self?.flushBuffered()
        }
    }

    private func flushBuffered() {
        flushTask = nil
        let hasMessages = !bufferedMessages.isEmpty
        guard hasMessages || bufferedPopularity != nil else { return }
        if hasMessages {
            let newMessages = bufferedMessages
            bufferedMessages.removeAll(keepingCapacity: true)
            messages.append(contentsOf: newMessages)
            messageTotal &+= newMessages.count
            if messages.count > maxMessages {
                messages.removeFirst(messages.count - maxMessages)
            }
        }
        if let value = bufferedPopularity {
            popularity = value
            bufferedPopularity = nil
        }
        if hasMessages {
            messageSeq &+= 1
        }
    }

    private func isEchoOfOwn(_ message: HuyaDanmakuMessage) -> Bool {
        guard viewerUid > 0, message.userUid == viewerUid else { return false }
        let now = Date()
        let content = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = ownEchoes.firstIndex(where: { $0.content == content && now.timeIntervalSince($0.date) < 30 }) {
            ownEchoes.remove(at: index)
            return true
        }
        return false
    }

    private func purgeOwnEchoes() {
        let now = Date()
        ownEchoes.removeAll { now.timeIntervalSince($0.date) > 30 }
    }

    // MARK: - 发弹幕

    /// 发送一条弹幕。成功时本地立即上屏（服务端回推的同一条会被去重）；失败抛出可展示的错误。
    func send(_ text: String, senderName: String) async throws {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { throw HuyaSendError("弹幕内容不能为空") }
        guard content.count <= 30 else { throw HuyaSendError("弹幕最多 30 个字") }
        guard let config else { throw HuyaSendError("弹幕通道未就绪，请稍后再试") }
        guard config.viewer.uid > 0, config.viewer.canSend else { throw HuyaSendError("请先登录虎牙账号后再发弹幕") }
        guard connectionState == .connected, let sock = socket else { throw HuyaSendError("弹幕连接已断开，正在重连") }
        guard !isSending else { throw HuyaSendError("正在发送，请稍候") }

        isSending = true
        defer { isSending = false }

        let requestId = nextRequestId()
        let trace = Self.randomHex(8)
        let frame = HuyaDanmakuPacket.sendMessageFrame(
            viewerUid: config.viewer.uid,
            guid: config.viewer.guid,
            cookie: config.viewer.cookie,
            presenterUid: config.presenterUid,
            topSid: config.topSid,
            subSid: config.subSid,
            content: content,
            requestId: requestId,
            traceId: "\(trace):\(trace):0:0"
        )

        purgeOwnEchoes()
        ownEchoes.append((content: content, date: Date()))

        // 服务端不会把自己的弹幕推回来，先本地回显；若收到明确的 905/拒绝回包再撤回。
        let own = HuyaDanmakuMessage(
            kind: .chat,
            userName: senderName.isEmpty ? "我" : senderName,
            content: content,
            colorHex: nil,
            userUid: config.viewer.uid,
            isOwn: true
        )
        appendOwnMessage(own)

        let pending = PendingSend(id: requestId)
        do {
            let _: Void = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                pending.continuation = continuation
                pendingSends[requestId] = pending
                sock.send(frame)
                Task { [weak self] in
                    // 虎牙不一定对每条 sendMessage 都回包：短时间内没有明确错误就算已发出。
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled else { return }
                    guard let self, let stillPending = self.pendingSends.removeValue(forKey: requestId) else { return }
                    stillPending.succeed()
                }
            }
        } catch {
            messages.removeAll { $0.id == own.id }
            if let index = ownEchoes.lastIndex(where: { $0.content == content }) {
                ownEchoes.remove(at: index)
            }
            throw error
        }
    }

    private func appendOwnMessage(_ message: HuyaDanmakuMessage) {
        if !bufferedMessages.isEmpty {
            messages.append(contentsOf: bufferedMessages)
            bufferedMessages.removeAll(keepingCapacity: true)
        }
        messages.append(message)
        messageTotal &+= 1
        if messages.count > maxMessages {
            messages.removeFirst(messages.count - maxMessages)
        }
        messageSeq &+= 1
    }

    private func resolve(_ reply: HuyaWupReply) {
        guard let pending = pendingSends.removeValue(forKey: reply.requestId) else { return }
        if let refusal = reply.sendRefusal {
            pending.fail(refusal)
        } else {
            pending.succeed()
        }
    }

    private func failAllPending(_ message: String) {
        let all = pendingSends.values
        pendingSends.removeAll()
        for pending in all {
            pending.fail(message)
        }
    }

    private func nextRequestId() -> Int {
        let now = Int(Date().timeIntervalSince1970 * 1000) & 0x7fffffff
        lastRequestId = now > lastRequestId ? now : (lastRequestId + 1) & 0x7fffffff
        return lastRequestId
    }

    private static func randomHex(_ byteCount: Int) -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return String(hex.prefix(byteCount * 2))
    }
}