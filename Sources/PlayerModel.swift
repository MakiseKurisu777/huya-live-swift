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
            created.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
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

/// AVKit 的系统播放器容器：播放/暂停、全屏横屏、画中画都由系统控件提供。
struct PlayerContainer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = true
        controller.requiresLinearPlayback = false
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
        }
    }
}

/// 播放器视图。
struct PlayerView: View {
    @ObservedObject var player: PlayerModel

    var body: some View {
        if let avPlayer = player.player {
            PlayerContainer(player: avPlayer)
        } else {
            Rectangle()
                .fill(.black)
                .overlay {
                    ProgressView().tint(.white)
                }
        }
    }
}

/// 弹幕浮层。显示最近若干条消息，不拦截手势；字号、透明度、条数与屏蔽词来自全局设置。
struct DanmakuOverlayView: View {
    @ObservedObject var danmaku: HuyaDanmaku
    @EnvironmentObject private var settings: AppSettings

    private var visible: [HuyaDanmakuMessage] {
        let keywords = settings.danmakuKeywords
        guard !keywords.isEmpty else { return Array(danmaku.messages.suffix(settings.danmakuMaxCount)) }
        let filtered = danmaku.messages.filter { message in
            guard case .chat = message.kind else { return true }
            return !keywords.contains { message.content.localizedCaseInsensitiveContains($0) }
        }
        return Array(filtered.suffix(settings.danmakuMaxCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            ForEach(visible) { message in
                switch message.kind {
                case .chat:
                    Text(message.content)
                        .font(.system(size: settings.danmakuFontSize))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.4), in: Capsule())
                        .opacity(settings.danmakuOpacity)
                case .gift(let giftName):
                    Text("\(message.userName) 送出 \(giftName)")
                        .font(.system(size: settings.danmakuFontSize))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.4), in: Capsule())
                        .opacity(settings.danmakuOpacity)
                case .system:
                    Text("系统：\(message.userName)")
                        .font(.system(size: max(settings.danmakuFontSize - 2, 10)))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.3), in: Capsule())
                        .opacity(settings.danmakuOpacity)
                case .popularity:
                    EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .allowsHitTesting(false)
    }
}
