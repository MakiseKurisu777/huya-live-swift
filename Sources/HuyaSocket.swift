import CryptoKit
import Foundation
import Network

/// 轻量 WebSocket 客户端（Network.framework 实现）。
///
/// 不协商 `permessage-deflate`：实测虎牙会启用压缩并发送 RSV1 帧，而
/// `URLSessionWebSocketTask` 在 iOS 上遇到压缩帧会断开连接，这是弹幕一直
/// “重连中”的根因。这里自行完成握手、帧编解码、掩码与 ping/pong。
final class HuyaSocket {
    var onOpen: (() -> Void)?
    var onData: ((Data) -> Void)?
    var onClose: ((String) -> Void)?

    private let queue = DispatchQueue(label: "local.huyalive.huya-socket")
    private let host: String
    private let port: UInt16
    private let path: String
    private let origin = "https://www.huya.com"
    private let userAgent = HuyaAPI.browserUserAgent

    private var connection: NWConnection?
    private var buffer: [UInt8] = []
    private var handshakeKey = ""
    private var upgraded = false
    private var closed = false
    private var closeNotified = false
    private var timeoutWorkItem: DispatchWorkItem?
    private var fragmentOpcode: UInt8 = 0
    private var fragments: [UInt8] = []

    init(url: URL) {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        host = components?.host ?? "wsapi.huya.com"
        port = UInt16(components?.port ?? (url.scheme == "ws" ? 80 : 443))
        var target = components?.percentEncodedPath ?? "/"
        if target.isEmpty { target = "/" }
        if let query = components?.percentEncodedQuery, !query.isEmpty {
            target += "?" + query
        }
        path = target
    }

    deinit {
        timeoutWorkItem?.cancel()
        connection?.cancel()
    }

    func connect() {
        queue.async { [weak self] in
            guard let self, self.connection == nil else { return }
            self.closed = false
            self.closeNotified = false
            self.upgraded = false
            self.buffer.removeAll(keepingCapacity: true)
            self.fragments.removeAll(keepingCapacity: true)
            self.fragmentOpcode = 0

            let parameters = NWParameters.tls
            let conn = NWConnection(
                host: NWEndpoint.Host(self.host),
                port: NWEndpoint.Port(rawValue: self.port) ?? NWEndpoint.Port(rawValue: 443)!,
                using: parameters
            )
            self.connection = conn
            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.startHandshake()
                case .failed(let error):
                    self.fail("连接失败：\(error.localizedDescription)")
                case .cancelled:
                    self.finish("连接已关闭")
                default:
                    break
                }
            }
            conn.start(queue: self.queue)

            let timeout = DispatchWorkItem { [weak self] in
                guard let self, !self.upgraded, !self.closed else { return }
                self.fail("连接超时")
            }
            self.timeoutWorkItem = timeout
            self.queue.asyncAfter(deadline: .now() + 12, execute: timeout)
        }
    }

    func send(_ data: Data) {
        queue.async { [weak self] in
            guard let self, self.upgraded, !self.closed else { return }
            self.sendFrame(opcode: 0x2, payload: [UInt8](data))
        }
    }

    func close() {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.closed = true
            self.timeoutWorkItem?.cancel()
            self.timeoutWorkItem = nil
            if self.upgraded {
                self.sendFrame(opcode: 0x8, payload: [0x03, 0xE8])
            }
            self.connection?.cancel()
            self.connection = nil
            self.notifyClose("连接已关闭")
        }
    }

    // MARK: - 握手

    private func startHandshake() {
        var keyBytes = [UInt8](repeating: 0, count: 16)
        for index in keyBytes.indices {
            keyBytes[index] = UInt8.random(in: 0...255)
        }
        handshakeKey = Data(keyBytes).base64EncodedString()
        let lines = [
            "GET \(path) HTTP/1.1",
            "Host: \(host)",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: \(handshakeKey)",
            "Sec-WebSocket-Version: 13",
            "Origin: \(origin)",
            "User-Agent: \(userAgent)",
            "",
            "",
        ]
        let request = Data(lines.joined(separator: "\r\n").utf8)
        connection?.send(content: request, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let error {
                self.fail("握手发送失败：\(error.localizedDescription)")
            } else {
                self.receiveLoop()
            }
        })
    }

    private func receiveLoop() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.buffer.append(contentsOf: data)
                self.processBuffer()
            }
            guard !self.closed else { return }
            if let error {
                self.fail("网络中断：\(error.localizedDescription)")
                return
            }
            if isComplete {
                self.finish("服务器已关闭连接")
                return
            }
            self.receiveLoop()
        }
    }

    private func processBuffer() {
        if !upgraded {
            guard let headerEnd = findHeaderEnd() else {
                if buffer.count > 32 * 1024 { fail("握手响应异常") }
                return
            }
            let headerBytes = Array(buffer[0..<headerEnd])
            buffer.removeFirst(headerEnd + 4)
            let header = String(decoding: headerBytes, as: UTF8.self)
            let lines = header.components(separatedBy: "\r\n")
            guard let statusLine = lines.first, statusLine.contains(" 101") else {
                fail("握手失败：\(lines.first ?? "无响应")")
                return
            }
            let expected = Data(
                Insecure.SHA1.hash(data: Data((handshakeKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
            ).base64EncodedString()
            if let acceptLine = lines.first(where: { $0.lowercased().hasPrefix("sec-websocket-accept:") }) {
                let value = acceptLine
                    .split(separator: ":", maxSplits: 1)
                    .last
                    .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                if !value.isEmpty && value != expected {
                    fail("握手校验失败")
                    return
                }
            }
            upgraded = true
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            let open = onOpen
            DispatchQueue.main.async { open?() }
        }
        parseFrames()
    }

    private func findHeaderEnd() -> Int? {
        guard buffer.count >= 4 else { return nil }
        for index in 0...(buffer.count - 4) {
            if buffer[index] == 13, buffer[index + 1] == 10, buffer[index + 2] == 13, buffer[index + 3] == 10 {
                return index
            }
        }
        return nil
    }

    // MARK: - 帧

    private func parseFrames() {
        while buffer.count >= 2 {
            let first = buffer[0]
            let second = buffer[1]
            let fin = (first & 0x80) != 0
            let rsv = first & 0x70
            let opcode = first & 0x0F
            let masked = (second & 0x80) != 0
            var length = Int(second & 0x7F)
            var offset = 2
            if length == 126 {
                guard buffer.count >= 4 else { return }
                length = (Int(buffer[2]) << 8) | Int(buffer[3])
                offset = 4
            } else if length == 127 {
                guard buffer.count >= 10 else { return }
                var value: UInt64 = 0
                for index in 2..<10 {
                    value = (value << 8) | UInt64(buffer[index])
                }
                guard value <= UInt64(16 * 1024 * 1024) else {
                    fail("WebSocket 帧过大")
                    return
                }
                length = Int(value)
                offset = 10
            }
            if rsv != 0 {
                fail("收到不支持的压缩帧")
                return
            }
            var maskKey: [UInt8] = []
            if masked {
                guard buffer.count >= offset + 4 else { return }
                maskKey = Array(buffer[offset..<(offset + 4)])
                offset += 4
            }
            guard length <= 16 * 1024 * 1024 else {
                fail("WebSocket 帧过大")
                return
            }
            guard buffer.count >= offset + length else { return }
            var payload = Array(buffer[offset..<(offset + length)])
            buffer.removeFirst(offset + length)
            if masked {
                for index in payload.indices {
                    payload[index] ^= maskKey[index % 4]
                }
            }
            handleFrame(fin: fin, opcode: opcode, payload: payload)
            if closed { return }
        }
    }

    private func handleFrame(fin: Bool, opcode: UInt8, payload: [UInt8]) {
        switch opcode {
        case 0x0:
            guard fragmentOpcode != 0 else { return }
            fragments.append(contentsOf: payload)
            if fin {
                let original = fragmentOpcode
                let full = fragments
                fragmentOpcode = 0
                fragments.removeAll(keepingCapacity: true)
                handleCompleteFrame(opcode: original, payload: full)
            }
        case 0x1, 0x2:
            if fin {
                handleCompleteFrame(opcode: opcode, payload: payload)
            } else {
                fragmentOpcode = opcode
                fragments = payload
            }
        case 0x8:
            let code: Int
            if payload.count >= 2 {
                code = (Int(payload[0]) << 8) | Int(payload[1])
            } else {
                code = 0
            }
            if upgraded && !closed {
                sendFrame(opcode: 0x8, payload: [0x03, 0xE8])
            }
            finish("服务器关闭连接（\(code)）")
        case 0x9:
            sendFrame(opcode: 0xA, payload: payload)
        case 0xA:
            break
        default:
            break
        }
    }

    private func handleCompleteFrame(opcode: UInt8, payload: [UInt8]) {
        switch opcode {
        case 0x2:
            let callback = onData
            let data = Data(payload)
            DispatchQueue.main.async { callback?(data) }
        case 0x1:
            let callback = onData
            let data = Data(payload)
            DispatchQueue.main.async { callback?(data) }
        default:
            break
        }
    }

    private func sendFrame(opcode: UInt8, payload: [UInt8]) {
        guard let connection else { return }
        var frame: [UInt8] = []
        frame.reserveCapacity(payload.count + 14)
        frame.append(0x80 | opcode)
        let count = payload.count
        if count < 126 {
            frame.append(0x80 | UInt8(count))
        } else if count <= 0xFFFF {
            frame.append(0x80 | 126)
            frame.append(UInt8((count >> 8) & 0xFF))
            frame.append(UInt8(count & 0xFF))
        } else {
            frame.append(0x80 | 127)
            var value = UInt64(count)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((value >> UInt64(shift)) & 0xFF))
            }
        }
        let mask: [UInt8] = (0..<4).map { _ in UInt8.random(in: 0...255) }
        frame.append(contentsOf: mask)
        for (index, byte) in payload.enumerated() {
            frame.append(byte ^ mask[index % 4])
        }
        connection.send(content: Data(frame), completion: .contentProcessed { _ in })
    }

    // MARK: - 状态

    private func fail(_ reason: String) {
        guard !closed else { return }
        closed = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        connection?.cancel()
        connection = nil
        notifyClose(reason)
    }

    private func finish(_ reason: String) {
        guard !closed else { return }
        closed = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        connection?.cancel()
        connection = nil
        notifyClose(reason)
    }

    private func notifyClose(_ reason: String) {
        guard !closeNotified else { return }
        closeNotified = true
        let callback = onClose
        DispatchQueue.main.async { callback?(reason) }
    }
}