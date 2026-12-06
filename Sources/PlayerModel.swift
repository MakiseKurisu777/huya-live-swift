import AVKit
import SwiftUI

/// 播放器状态。负责播放 HLS，并在播放失败时向外部要一个新的可用地址。
@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var isReady = false
    @Published private(set) var failure: String?

    private(set) var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?

    /// 播放失败时由外部重新解析可用地址。
    var retryHandler: (() async -> URL?)?

    /// 供 SwiftUI 属性初始化器在非隔离上下文里构造。
    nonisolated init() {}

    func play(_ url: URL) {
        failure = nil
        let item = AVPlayerItem(url: url)

        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            Task { @MainActor in
                guard let self else { return }
                guard let handler = self.retryHandler, let next = await handler() else {
                    self.failure = "播放失败，请重试"
                    return
                }
                self.play(next)
            }
        }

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

    func stop() {
        statusObservation?.invalidate()
        statusObservation = nil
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

/// 弹幕浮层。显示最近若干条聊天弹幕，不拦截手势；字号、透明度与条数来自全局设置。
struct DanmakuOverlayView: View {
    @ObservedObject var danmaku: HuyaDanmaku
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            ForEach(danmaku.messages.suffix(settings.danmakuMaxCount)) { message in
                if case .chat = message.kind {
                    Text(message.content)
                        .font(.system(size: settings.danmakuFontSize))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.4), in: Capsule())
                        .opacity(settings.danmakuOpacity)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .allowsHitTesting(false)
    }
}
