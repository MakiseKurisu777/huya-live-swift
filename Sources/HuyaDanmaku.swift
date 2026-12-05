import Combine
import Foundation

/// 虎牙弹幕客户端。
@MainActor
final class HuyaDanmaku: ObservableObject {
    @Published private(set) var messages: [HuyaDanmakuMessage] = []
    @Published private(set) var popularity: Int64?
    @Published private(set) var isConnected = false
    @Published private(set) var streamEnded = false

    private var socket: URLSessionWebSocketTask?
    private var session: URLSession?
    private var heartbeatTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var presenterUid: Int64 = 0
    private let maxMessages = 200

    /// 供 SwiftUI 属性初始化器在非隔离上下文里构造。
    nonisolated init() {}

    func start(topSid: Int64, presenterUid: Int64) {
        stop()
        guard topSid > 0 else { return }
        self.presenterUid = presenterUid
        streamEnded = false
        messages.removeAll()
        popularity = nil

        guard let url = URL(string: "wss://wsapi.huya.com/") else { return }
        var request = URLRequest(url: url)
        request.setValue("https://www.huya.com", forHTTPHeaderField: "Origin")
        request.setValue(HuyaAPI.browserUserAgent, forHTTPHeaderField: "User-Agent")

        let session = URLSession(configuration: .default)
        self.session = session
        let socket = session.webSocketTask(with: request)
        self.socket = socket
        socket.resume()

        let joinData = HuyaDanmakuPacket.join(topSid: topSid)
        let heartbeat = HuyaDanmakuPacket.heartbeat()

        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await socket.receive()
                    let payload: Data
                    switch message {
                    case .data(let data):
                        payload = data
                    case .string(let text):
                        payload = Data(text.utf8)
                    @unknown default:
                        continue
                    }
                    self?.consume(payload)
                } catch {
                    self?.isConnected = false
                    break
                }
            }
        }

        heartbeatTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            try? await socket.send(.data(joinData))
            try? await socket.send(.data(heartbeat))
            self?.isConnected = true
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { return }
                try? await socket.send(.data(heartbeat))
            }
        }
    }

    func stop() {
        heartbeatTask?.cancel()
        receiveTask?.cancel()
        heartbeatTask = nil
        receiveTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        session?.invalidateAndCancel()
        session = nil
        isConnected = false
    }

    private func consume(_ data: Data) {
        if HuyaDanmakuPacket.isStreamEnded(data, presenterUid: presenterUid) {
            streamEnded = true
            stop()
            return
        }
        for message in HuyaDanmakuPacket.decode(data) {
            switch message.kind {
            case .chat:
                messages.append(message)
                if messages.count > maxMessages {
                    messages.removeFirst(messages.count - maxMessages)
                }
            case .popularity(let value):
                popularity = value
            }
        }
    }
}