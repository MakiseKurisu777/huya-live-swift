import AVKit
import Combine
import SwiftUI
import UIKit

extension Notification.Name {
    /// 用户点击画中画「回到播放页」时发出。
    static let openRoomFromPiP = Notification.Name("huya.openRoomFromPiP")
}

extension AppSettings.VideoDisplayMode {
    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }
}

/// 画中画播放期间保活播放器与房间信息，使直播间退到后台/被关闭后仍能播，并支持点击 PiP 回到直播间。
@MainActor
final class PlaybackKeeper {
    static let shared = PlaybackKeeper()

    /// 强持有播放器模型：离开直播间后直播间视图会被释放，弱引用会让画中画立即消失。
    var model: LivePlayerModel?
    var room: HuyaRoom?
    /// 用户离开直播间后由画中画接管，点击画中画「回到播放页」时需要重新打开直播间。
    var needsReopen = false

    private init() {}

    func clear() {
        model = nil
        room = nil
        needsReopen = false
    }
}

/// 播放器状态。负责 HLS 播放、失败自动重试、画中画（含后台自动进入）与播放状态发布。
@MainActor
final class LivePlayerModel: ObservableObject {
    @Published private(set) var isReady = false
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var isPiPActive = false
    @Published private(set) var failure: String?
    @Published private(set) var currentURL: URL?

    private(set) var player: AVPlayer?
    /// 播放失败时由外部重新解析可用地址。
    var retryHandler: (() async -> URL?)?
    /// 自动重试开关，由直播间按设置同步。
    var autoRetryEnabled = true
    /// 画中画结束后若需停止播放（离开直播间后由 PiP 接管播放的场景）。
    var stopPlaybackWhenPiPStops = false
    var onPiPStopped: (() -> Void)?

    private let pipProxy = PiPDelegate()
    private var pipController: AVPictureInPictureController?
    private var activeLayer: AVPlayerLayer?
    private var autoPiPEnabled = true
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var retryCount = 0

    /// 供 SwiftUI 属性初始化器在非隔离上下文里构造。
    nonisolated init() {}

    // MARK: - 播放

    /// 外部（切画质 / 重进直播间 / 手动重试）开始播放：重置重试计数。
    func play(_ url: URL) {
        retryCount = 0
        failure = nil
        load(url)
    }

    private func load(_ url: URL) {
        failure = nil
        let item = AVPlayerItem(url: url)
        currentURL = url
        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            Task { @MainActor [weak self] in
                await self?.handleFailure()
            }
        }

        if let player {
            player.replaceCurrentItem(with: item)
        } else {
            let created = AVPlayer(playerItem: item)
            created.automaticallyWaitsToMinimizeStalling = true
            created.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            player = created
            observeTimeControl(for: created)
        }
        activeLayer?.player = player
        player?.play()
        isReady = true
        isPlaying = true
        isBuffering = false
    }

    private func observeTimeControl(for player: AVPlayer) {
        timeControlObservation?.invalidate()
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
            let status = observed.timeControlStatus
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch status {
                case .playing:
                    self.isPlaying = true
                    self.isBuffering = false
                case .waitingToPlayAtSpecifiedRate:
                    self.isBuffering = true
                case .paused:
                    self.isPlaying = false
                    self.isBuffering = false
                @unknown default:
                    break
                }
            }
        }
    }

    private func handleFailure() async {
        isBuffering = false
        guard autoRetryEnabled, retryCount < 2, let handler = retryHandler else {
            failure = "播放失败，请点击重试或切换线路"
            return
        }
        retryCount += 1
        isBuffering = true
        guard let next = await handler() else {
            failure = "播放失败，请切换线路或稍后重试"
            isBuffering = false
            return
        }
        load(next)
    }

    func togglePlayPause() {
        guard let player else { return }
        if player.timeControlStatus == .paused {
            player.play()
        } else {
            player.pause()
        }
    }

    /// 重新加载当前播放地址。
    func reload() {
        guard let url = currentURL else { return }
        play(url)
    }

    func retry() {
        failure = nil
        if let url = currentURL {
            play(url)
            return
        }
        Task { [weak self] in
            guard let self, let next = await self.retryHandler?() else { return }
            self.play(next)
        }
    }

    func stop() {
        if isPiPActive {
            pipController?.stopPictureInPicture()
        }
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        activeLayer?.player = nil
        isReady = false
        isPlaying = false
        isBuffering = false
        failure = nil
        currentURL = nil
        retryCount = 0
    }

    // MARK: - 画中画

    var isPiPSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    var isPiPPossible: Bool { pipController?.isPictureInPicturePossible ?? false }

    /// 播放画面（内嵌或全屏）挂载到播放器，并建立对应的画中画控制器。
    func attach(layer: AVPlayerLayer, autoPiP: Bool) {
        pipProxy.model = self
        let layerChanged = activeLayer !== layer
        activeLayer = layer
        layer.player = player
        autoPiPEnabled = autoPiP
        if layerChanged || pipController == nil {
            recreatePiPController(for: layer)
        } else {
            pipController?.canStartPictureInPictureAutomaticallyFromInline = autoPiP
        }
    }

    private func recreatePiPController(for layer: AVPlayerLayer) {
        pipController?.delegate = nil
        guard let controller = AVPictureInPictureController(playerLayer: layer) else {
            pipController = nil
            return
        }
        controller.delegate = pipProxy
        controller.canStartPictureInPictureAutomaticallyFromInline = autoPiPEnabled
        pipController = controller
    }

    func updateAutoPiP(_ enabled: Bool) {
        guard autoPiPEnabled != enabled else { return }
        autoPiPEnabled = enabled
        pipController?.canStartPictureInPictureAutomaticallyFromInline = enabled
    }

    /// 尝试进入画中画，成功发起时返回 true。
    @discardableResult
    func startPiP() -> Bool {
        guard let controller = pipController, controller.isPictureInPicturePossible else { return false }
        controller.startPictureInPicture()
        return true
    }

    func stopPiP() {
        pipController?.stopPictureInPicture()
    }

    fileprivate func handlePiPWillStart() {
        isPiPActive = true
    }

    fileprivate func handlePiPDidStart() {
        isPiPActive = true
    }

    fileprivate func handlePiPDidStop() {
        isPiPActive = false
        finishPiPStop()
    }

    fileprivate func handlePiPFailed() {
        isPiPActive = false
        finishPiPStop()
    }

    private func finishPiPStop() {
        let shouldStop = stopPlaybackWhenPiPStops
        stopPlaybackWhenPiPStops = false
        let callback = onPiPStopped
        onPiPStopped = nil
        if shouldStop, let callback {
            callback()
        } else {
            PlaybackKeeper.shared.clear()
        }
    }

    fileprivate func handlePiPRestore() {
        NotificationCenter.default.post(name: .openRoomFromPiP, object: nil)
    }
}

/// AVKit 画中画代理转发。把回调切回主线程再交给 `LivePlayerModel`。
private final class PiPDelegate: NSObject, AVPictureInPictureControllerDelegate {
    weak var model: LivePlayerModel?

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in self?.model?.handlePiPWillStart() }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in self?.model?.handlePiPDidStart() }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in self?.model?.handlePiPDidStop() }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor [weak self] in self?.model?.handlePiPFailed() }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor [weak self] in
            self?.model?.handlePiPRestore()
            completionHandler(true)
        }
    }
}

/// 只承载 AVPlayerLayer 的轻量视图，便于精确控制视频重力与画中画。
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }
}

/// SwiftUI 里的视频画面。`gravity` 控制默认 / 放大 / 拉伸。
/// `isActiveSurface` 为 true 的画面才是当前画中画控制器的宿主画面（竖屏/横屏切换时由父视图切换）。
struct PlayerSurface: UIViewRepresentable {
    @ObservedObject var model: LivePlayerModel
    var gravity: AVLayerVideoGravity = .resizeAspect
    var autoPiP: Bool = true
    var isActiveSurface: Bool = true

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = gravity
        view.playerLayer.player = model.player
        if isActiveSurface {
            model.attach(layer: view.playerLayer, autoPiP: autoPiP)
        }
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.videoGravity != gravity {
            uiView.playerLayer.videoGravity = gravity
        }
        if uiView.playerLayer.player !== model.player {
            uiView.playerLayer.player = model.player
        }
        if isActiveSurface {
            model.attach(layer: uiView.playerLayer, autoPiP: autoPiP)
        }
    }
}

/// AVKit 系统播放器容器：用于主播主页回放等非直播场景。
struct PlayerContainer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
        }
    }
}

/// 旧引用兼容：全屏浮层别名。
typealias LivePlayerSurface = PlayerSurface