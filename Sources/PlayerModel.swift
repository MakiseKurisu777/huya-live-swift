import AVKit
import SwiftUI

/// 播放器状态。负责播放 HLS，并在签名租约到期前重新获取播放地址。
@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var isReady = false
    @Published private(set) var failure: String?

    private(set) var player: AVPlayer?
    private var refreshTask: Task<Void, Never>?

    /// 供 SwiftUI 属性初始化器在非隔离上下文里构造。
    nonisolated init() {}

    func play(_ url: URL) {
        failure = nil
        let item = AVPlayerItem(url: url)
        if let player {
            player.replaceCurrentItem(with: item)
        } else {
            let created = AVPlayer(playerItem: item)
            created.automaticallyWaitsToMinimizeStalling = true
            player = created
        }
        player?.play()
        isReady = true
    }

    /// 到期前重新获取播放地址并切换，保持播放不中断。
    func scheduleRefresh(at date: Date, action: @escaping () async -> URL?) {
        refreshTask?.cancel()
        let delay = max(date.timeIntervalSinceNow, 5)
        refreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let url = await action() else { return }
            self?.play(url)
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isReady = false
    }

    func report(_ message: String) {
        failure = message
    }
}

/// 使用 AVKit 的标准播放控件：进度拖动、全屏与系统旋转都由系统提供。
struct PlayerView: View {
    @ObservedObject var player: PlayerModel

    var body: some View {
        if let avPlayer = player.player {
            VideoPlayer(player: avPlayer)
        } else {
            Rectangle()
                .fill(.black)
                .overlay {
                    ProgressView().tint(.white)
                }
        }
    }
}

/// 弹幕浮层。显示最近若干条聊天弹幕，不拦截手势。
struct DanmakuOverlayView: View {
    @ObservedObject var danmaku: HuyaDanmaku

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            ForEach(danmaku.messages.suffix(6)) { message in
                if case .chat = message.kind {
                    Text(message.content)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.4), in: Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .allowsHitTesting(false)
    }
}