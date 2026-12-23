import AVKit
import SwiftUI
import UIKit

/// 强制横屏或恢复竖屏。
@MainActor
enum OrientationManager {
    private static var generation = 0

    static func force(_ mask: UIInterfaceOrientationMask) {
        AppDelegate.orientationLock = mask
        generation += 1
        let token = generation
        apply(mask)
        // fullScreenCover 刚出现时宿主控制器可能还没完成布局，短暂后补一次请求。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            guard token == generation else { return }
            apply(mask)
        }
    }

    private static func apply(_ mask: UIInterfaceOrientationMask) {
        var handled = false
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            handled = true
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                var presented = window.rootViewController?.presentedViewController
                while let controller = presented {
                    controller.setNeedsUpdateOfSupportedInterfaceOrientations()
                    presented = controller.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
        if handled {
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
}

/// 视频画面上的半透明圆形按钮。
struct PlayerGlassButton: View {
    let icon: String
    var size: CGFloat = 34
    var tint: Color = .white
    let action: () -> Void

    var body: some View {
        Button {
            Haptic.light()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(.black.opacity(0.4), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 0.8))
        }
        .buttonStyle(.pressable)
    }
}

/// 相关推荐里的紧凑卡片。
struct CompactRoomCard: View {
    let room: HuyaRoom

    private var imageURL: URL? {
        let raw = room.cover.isEmpty ? room.avatar : room.cover
        return raw.isEmpty ? nil : URL(string: raw)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteImage(
                url: imageURL,
                placeholderSymbol: room.cover.isEmpty ? "person.crop.square" : "photo",
                maxPixel: 480
            )
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(width: 160)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if !room.popularity.isEmpty {
                    Text(room.popularity)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(5)
                }
            }

            Text(room.title.isEmpty ? room.nick : room.title)
                .font(.caption.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: 160, alignment: .leading)

            Text(room.nick)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 160, alignment: .leading)
        }
        .frame(width: 160)
    }
}

/// 直播间。竖屏沉浸式播放器 + 顶部主播栏 + 弹幕信息流 + 底部发弹幕，
/// 横屏全屏覆盖支持发弹幕、锁定、弹幕设置、重新加载、画质线路与视频设置。
struct RoomView: View {
    let room: HuyaRoom
    @EnvironmentObject private var auth: HuyaAuth
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: LocalStore
    @EnvironmentObject private var toast: ToastCenter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var player = LivePlayerModel()
    @StateObject private var danmaku = HuyaDanmaku()

    @State private var detail: HuyaRoomDetail?
    @State private var qualities: [HuyaQuality] = []
    @State private var selectedQuality: HuyaQuality?
    @State private var selectedLine: HuyaLine?
    @State private var manualLineType: String?
    @State private var isLoading = true
    @State private var isSwitchingStream = false
    @State private var errorMessage: String?
    @State private var popularity = ""
    @State private var showFullscreen = false
    @State private var showQualitySheet = false
    @State private var showDanmakuSheet = false
    @State private var showVideoSheet = false
    @State private var showLogin = false
    @State private var isSending = false
    @State private var draft = ""
    @State private var exitWithPiP = false
    @State private var wasPlayingBeforeBackground = false
    @State private var pollTask: Task<Void, Never>?
    @State private var sleepTask: Task<Void, Never>?
    @State private var switchTask: Task<Void, Never>?
    @State private var qualityTask: Task<Void, Never>?
    @FocusState private var composerFocused: Bool

    var body: some View {
        GeometryReader { proxy in
            let topInset = proxy.safeAreaInsets.top > 0 ? proxy.safeAreaInsets.top : windowTopInset
            ZStack {
                Color(.systemBackground).ignoresSafeArea()
                if let detail, !detail.isLiving {
                    offlineContent(detail: detail)
                } else {
                    liveContent(size: proxy.size, topInset: topInset)
                        .environment(\.colorScheme, .light)
                }

                if isLoading && player.currentURL == nil {
                    ProgressView("正在进入直播间…")
                        .font(.footnote)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else if let errorMessage, detail == nil || (detail?.isLiving == true && player.currentURL == nil) {
                    ErrorPlaceholder(message: errorMessage) { await prepare() }
                        .padding(24)
                        .background(Color(.systemBackground).opacity(0.96))
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .preferredColorScheme(detail?.isLiving == true ? ColorScheme.dark : nil)
        .task { await prepare() }
        .onDisappear { handleDisappear() }
        .onChange(of: danmaku.popularity) { _, value in
            guard let value else { return }
            popularity = Self.formatPopularity(value)
        }
        .onChange(of: scenePhase) { _, phase in
            handleScenePhase(phase)
        }
        .onChange(of: auth.cookie) { _, _ in
            restartDanmakuIfNeeded()
        }
        .onChange(of: settings.autoRetry) { _, enabled in
            player.autoRetryEnabled = enabled
        }
        .onChange(of: settings.sleepMinutes) { _, minutes in
            scheduleSleep(minutes)
        }
        .sheet(isPresented: $showQualitySheet) { qualitySheet }
        .sheet(isPresented: $showDanmakuSheet) { danmakuSheet }
        .sheet(isPresented: $showVideoSheet) { videoSheet }
        .sheet(isPresented: $showLogin) {
            LoginView()
                .environmentObject(auth)
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(toast)
        }
        .fullScreenCover(isPresented: $showFullscreen, onDismiss: {
            OrientationManager.force(.portrait)
        }) { fullscreenCover }
    }

    /// 顶部安全区高度兜底：个别布局阶段 GeometryReader 报 0 时使用窗口真实值。
    private var windowTopInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .safeAreaInsets.top ?? 0
    }

    // MARK: - 竖屏布局

    private func liveContent(size: CGSize, topInset: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                portraitPlayer(width: size.width, topInset: topInset)
                infoSection
                if let notice = detail?.notice, !notice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    noticeCard(notice)
                }
                danmakuSection(height: danmakuHeight(for: size))
                recommendSection
            }
        }
        .ignoresSafeArea(edges: .top)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { composerBar }
        .background(Color(.systemBackground))
    }

    private func danmakuHeight(for size: CGSize) -> CGFloat {
        min(max(size.height * 0.36, 220), 340)
    }

    private func portraitPlayer(width: CGFloat, topInset: CGFloat) -> some View {
        let height = width * 9.0 / 16.0
        return ZStack {
            Color.black
            PlayerSurface(
                model: player,
                gravity: settings.videoDisplayMode.videoGravity,
                autoPiP: autoPiPEnabled,
                isActiveSurface: !showFullscreen
            )
            .frame(width: width, height: height)

            if settings.danmakuEnabled && settings.danmakuOverlayEnabled {
                DanmakuBulletOverlay(danmaku: danmaku, laneCount: 4, topOffset: topInset)
                    .frame(width: width, height: height)
            }

            // 从屏幕最顶端开始铺渐变，覆盖状态栏与顶栏，亮色画面上也能看清控件。
            LinearGradient(
                colors: [
                    Color.black.opacity(0.9),
                    Color.black.opacity(0.56),
                    Color.black.opacity(0.2),
                    Color.clear,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: topInset + 120)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)

            if player.isBuffering && player.failure == nil {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.1)
            }

            if let failure = player.failure {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Button {
                        Haptic.light()
                        player.retry()
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                }
                .padding(14)
                .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 24)
            }

            VStack(spacing: 0) {
                portraitHeader
                    .padding(.horizontal, 10)
                    .padding(.top, topInset + 6)
                Spacer(minLength: 0)
                portraitControls
                    .padding(.horizontal, 12)
                    .padding(.top, 18)
                    .padding(.bottom, 8)
                    .background(
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
        }
        .frame(width: width, height: height)
        .clipped()
    }

    private var portraitHeader: some View {
        HStack(spacing: 8) {
            PlayerGlassButton(icon: "chevron.left", size: 34) {
                handleBack()
            }

            RemoteImage(
                url: URL(string: displayAvatar),
                placeholderSymbol: "person.crop.circle.fill",
                maxPixel: 120
            )
            .frame(width: 34, height: 34)
            .clipShape(Circle())
            .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))

            VStack(alignment: .leading, spacing: 1) {
                Text(displayNick)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.2))
                    Text(headerSubtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Button {
                toggleFollow()
            } label: {
                Text(isFollowing ? "已关注" : "关注")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isFollowing ? Color.white.opacity(0.88) : Color.black.opacity(0.82))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        isFollowing
                            ? Color.white.opacity(0.22)
                            : Color(red: 1.0, green: 0.84, blue: 0.23),
                        in: Capsule()
                    )
            }
            .buttonStyle(.pressable)

            Button {
                showQualitySheet = true
                Haptic.light()
            } label: {
                HStack(spacing: 3) {
                    Text(selectedQuality?.name ?? "画质")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(.black.opacity(0.4), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.28), lineWidth: 0.8))
            }
            .buttonStyle(.pressable)

            // 必须保留的全屏标识
            PlayerGlassButton(icon: "arrow.up.left.and.arrow.down.right", size: 34) {
                openFullscreen()
            }
        }
    }

    private var portraitControls: some View {
        HStack(spacing: 10) {
            PlayerGlassButton(icon: player.isPlaying ? "pause.fill" : "play.fill", size: 34) {
                player.togglePlayPause()
            }

            PlayerGlassButton(icon: "arrow.clockwise", size: 34) {
                reloadPlayer()
            }

            PlayerGlassButton(
                icon: settings.danmakuEnabled ? "text.bubble.fill" : "text.bubble",
                size: 34,
                tint: settings.danmakuEnabled ? Theme.accent : .white.opacity(0.8)
            ) {
                settings.danmakuEnabled.toggle()
                Haptic.selection()
                toast.show(
                    settings.danmakuEnabled ? "弹幕已开启" : "弹幕已关闭",
                    icon: "text.bubble",
                    style: .info
                )
            }

            Spacer(minLength: 0)

            Button {
                showQualitySheet = true
                Haptic.light()
            } label: {
                HStack(spacing: 4) {
                    if isSwitchingStream {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    } else {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption2)
                    }
                    Text(selectedQuality?.name ?? "画质")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.black.opacity(0.44), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 0.8))
            }
            .buttonStyle(.pressable)

            if player.isPiPSupported {
                PlayerGlassButton(icon: player.isPiPActive ? "pip.exit" : "pip.enter", size: 34) {
                    togglePiP()
                }
            }

            PlayerGlassButton(icon: "gearshape.fill", size: 34) {
                showVideoSheet = true
            }
        }
    }

    private var headerSubtitle: String {
        if !popularity.isEmpty { return "热度 \(popularity)" }
        let area = liveDetailRoom.areaName
        return area.isEmpty ? "直播中" : area
    }

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(liveDetailRoom.title.isEmpty ? "直播间 \(liveDetailRoom.roomId)" : liveDetailRoom.title)
                .font(.headline)
                .lineLimit(2)

            HStack(spacing: 6) {
                if !liveDetailRoom.areaName.isEmpty {
                    tagPill(liveDetailRoom.areaName, icon: "gamecontroller")
                }
                tagPill("房间号 \(liveDetailRoom.roomId)", icon: "number")
                Spacer(minLength: 0)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    actionButton(
                        icon: isFavoriteRoom ? "star.fill" : "star",
                        title: isFavoriteRoom ? "已收藏" : "收藏",
                        highlighted: isFavoriteRoom
                    ) {
                        store.toggleFavorite(liveDetailRoom)
                        Haptic.success()
                        toast.show(
                            store.isFavorite(liveDetailRoom.roomId) ? "已收藏直播间" : "已取消收藏",
                            icon: "star.fill",
                            style: .success
                        )
                    }

                    if let shareURL = URL(string: "https://www.huya.com/\(liveDetailRoom.roomId)") {
                        ShareLink(
                            item: shareURL,
                            subject: Text(liveDetailRoom.title.isEmpty ? displayNick : liveDetailRoom.title),
                            message: Text("\(displayNick) 的虎牙直播间")
                        ) {
                            actionLabel(icon: "square.and.arrow.up", title: "分享", highlighted: false)
                        }
                        .buttonStyle(.pressable)
                    }

                    actionButton(icon: "doc.on.doc", title: "复制房间号", highlighted: false) {
                        UIPasteboard.general.string = liveDetailRoom.roomId
                        Haptic.light()
                        toast.show("房间号已复制：\(liveDetailRoom.roomId)", icon: "doc.on.doc.fill", style: .success)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemBackground))
    }

    private func tagPill(_ text: String, icon: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
            Text(text)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemFill), in: Capsule())
    }

    private func actionButton(icon: String, title: String, highlighted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            actionLabel(icon: icon, title: title, highlighted: highlighted)
        }
        .buttonStyle(.pressable)
    }

    private func actionLabel(icon: String, title: String, highlighted: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption)
            Text(title)
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(highlighted ? Theme.accent : Color(.label))
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(
            highlighted ? Theme.accent.opacity(0.12) : Color(.secondarySystemFill),
            in: Capsule()
        )
    }

    private func noticeCard(_ notice: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "megaphone.fill")
                .font(.caption)
                .foregroundStyle(Theme.accent)
            Text(notice)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func danmakuSection(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("弹幕")
                    .font(.subheadline.weight(.semibold))
                connectionBadge
                Spacer()
                Button {
                    showDanmakuSheet = true
                    Haptic.light()
                } label: {
                    Label("弹幕设置", systemImage: "textformat.size")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.pressable)
            }
            .padding(.horizontal, 14)

            if settings.danmakuEnabled {
                DanmakuFeedView(danmaku: danmaku)
                    .frame(height: height)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color(.separator).opacity(0.22), lineWidth: 0.5)
                    )
                    .padding(.horizontal, 14)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Text("弹幕已关闭")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("开启弹幕") {
                        settings.danmakuEnabled = true
                        Haptic.selection()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                }
                .frame(maxWidth: .infinity)
                .frame(height: min(height, 150))
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 14)
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 14)
    }

    private var connectionBadge: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(connectionColor)
                .frame(width: 6, height: 6)
            Text(connectionText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color(.secondarySystemFill), in: Capsule())
    }

    private var connectionColor: Color {
        switch danmaku.connectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .idle: return .gray
        }
    }

    private var connectionText: String {
        switch danmaku.connectionState {
        case .connected: return "已连接"
        case .connecting: return "连接中"
        case .reconnecting(let attempt): return "重连中(\(attempt))"
        case .idle: return "未连接"
        }
    }

    @ViewBuilder
    private var recommendSection: some View {
        if let recommends = detail?.recommends, !recommends.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("相关推荐")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(recommends) { item in
                            NavigationLink {
                                RoomView(room: item)
                            } label: {
                                CompactRoomCard(room: item)
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            .padding(.top, 2)
            .padding(.bottom, 18)
        }
    }

    private var composerBar: some View {
        Group {
            if auth.hasSendSession {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "text.bubble")
                            .font(.caption)
                            .foregroundStyle(composerFocused ? Theme.accent : .secondary)
                        TextField("聊聊天（最多 30 字）", text: $draft)
                            .font(.subheadline)
                            .focused($composerFocused)
                            .submitLabel(.send)
                            .onSubmit { sendDanmaku() }
                            .onChange(of: draft) { _, value in
                                if value.count > 30 { draft = String(value.prefix(30)) }
                            }
                        if !draft.isEmpty {
                            Text("\(draft.count)/30")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(draft.count >= 30 ? Theme.accent : Color.secondary.opacity(0.6))
                            Button {
                                draft = ""
                                Haptic.light()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(.secondarySystemBackground), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(composerFocused ? Theme.accent.opacity(0.55) : Color.clear, lineWidth: 1)
                    )

                    Button {
                        sendDanmaku()
                    } label: {
                        Group {
                            if isSending {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Text("发送")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .foregroundStyle(.white)
                        .frame(width: 58, height: 36)
                        .background(canSubmit ? Theme.accent : Color(.systemGray3), in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    .disabled(!canSubmit)
                }
            } else {
                Button {
                    Haptic.light()
                    showLogin = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: auth.isLoggedIn ? "exclamationmark.shield" : "person.crop.circle.badge.plus")
                            .font(.subheadline)
                        Text(auth.isLoggedIn ? "当前登录状态无法发弹幕，点击重新登录" : "登录虎牙账号后参与互动、发弹幕")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text("去登录")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.pressable)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider().opacity(0.4)
        }
    }

    private func offlineContent(detail: HuyaRoomDetail) -> some View {
        ScrollView {
            ProfileView(detail: detail)
                .padding(.top, 44)
        }
        .overlay(alignment: .topLeading) {
            HStack {
                PlayerGlassButton(icon: "chevron.left", size: 36) {
                    player.stop()
                    danmaku.stop()
                    dismiss()
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
    }

    // MARK: - Sheets

    private var qualitySheet: some View {
        QualityLinePanel(
            onClose: { showQualitySheet = false },
            qualities: qualities,
            selectedQuality: selectedQuality,
            availableLineTypes: availableLineTypes,
            actualLineType: selectedLine?.cdnType,
            manualLineType: manualLineType,
            isLoading: isSwitchingStream,
            onSelectQuality: { quality in
                showQualitySheet = false
                switchStream(quality: quality)
            },
            onSelectLine: { type in
                showQualitySheet = false
                switchStream(quality: nil, lineType: type, updateManualLine: true)
            }
        )
        .background(Theme.panelBackground.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .presentationDetents([.height(360), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.panelBackground)
    }

    private var danmakuSheet: some View {
        DanmakuSettingsView(onClose: { showDanmakuSheet = false })
            .background(Theme.panelBackground.ignoresSafeArea())
            .environment(\.colorScheme, .dark)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Theme.panelBackground)
    }

    private var videoSheet: some View {
        VideoSettingsView(onClose: { showVideoSheet = false })
            .background(Theme.panelBackground.ignoresSafeArea())
            .environment(\.colorScheme, .dark)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Theme.panelBackground)
    }

    private var fullscreenCover: some View {
        FullscreenRoomView(
            room: detail?.room ?? room,
            detail: detail,
            player: player,
            danmaku: danmaku,
            qualities: qualities,
            selectedQuality: selectedQuality,
            availableLineTypes: availableLineTypes,
            actualLineType: selectedLine?.cdnType,
            manualLineType: manualLineType,
            isSwitchingStream: isSwitchingStream,
            isFollowing: isFollowing,
            onSelectQuality: { quality in
                switchStream(quality: quality)
            },
            onSelectLine: { type in
                switchStream(quality: nil, lineType: type, updateManualLine: true)
            },
            onReload: { reloadPlayer() },
            onFollow: { toggleFollow() },
            draft: $draft
        )
        .environmentObject(auth)
        .environmentObject(settings)
        .environmentObject(store)
        .environmentObject(toast)
    }

    // MARK: - 数据与播放

    private var liveDetailRoom: HuyaRoom {
        detail?.room ?? room
    }

    private var displayNick: String {
        let value = detail?.profile?.nick ?? detail?.room.nick ?? room.nick
        return value.isEmpty ? "主播" : value
    }

    private var displayAvatar: String {
        detail?.profile?.avatar ?? detail?.room.avatar ?? room.avatar
    }

    private var followProfile: HuyaProfile {
        if let profile = detail?.profile { return profile }
        return HuyaProfile(
            uid: detail?.presenterUid ?? 0,
            nick: displayNick,
            avatar: displayAvatar,
            roomId: liveDetailRoom.roomId
        )
    }

    private var isFollowing: Bool {
        store.isFollowing(followProfile.uid)
    }

    private var isFavoriteRoom: Bool {
        store.isFavorite(liveDetailRoom.roomId)
    }

    private var autoPiPEnabled: Bool {
        settings.keepPlayingInBackground && settings.autoPiPInBackground
    }

    private var canSubmit: Bool {
        auth.hasSendSession && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSending
    }

    private var currentLineOrder: [String] {
        if let manual = manualLineType {
            return [manual] + settings.linePreference.order.filter { $0 != manual }
        }
        return settings.linePreference.order
    }

    private var availableLineTypes: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for line in detail?.lines ?? [] {
            let type = line.cdnType.isEmpty ? "默认" : line.cdnType
            if seen.insert(type).inserted {
                result.append(type)
            }
        }
        return result
    }

    private func prepare() async {
        qualityTask?.cancel()
        qualityTask = nil
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        await auth.ensureAnonymousIdentity()
        do {
            let loaded = try await HuyaAPI.roomDetail(roomId: room.roomId)
            detail = loaded
            popularity = loaded.room.popularity
            store.recordHistory(loaded.room)

            guard loaded.isLiving else { return }
            guard !loaded.lines.isEmpty else { throw HuyaError.noPlayback }

            let viewerUid = auth.viewerUid
            let order = currentLineOrder
            let initial = settings.pickQuality(from: loaded.qualities) ?? HuyaQuality(bitRate: 0, name: "原画")
            let resolved = try await HuyaPlayURL.resolve(
                lines: loaded.lines,
                quality: initial,
                viewerUid: viewerUid,
                lineOrder: order,
                refresh: true
            )

            selectedQuality = initial
            selectedLine = resolved.line
            qualities = [initial]
            player.autoRetryEnabled = settings.autoRetry
            startPlayback(
                resolved.url,
                detail: loaded,
                quality: initial,
                viewerUid: viewerUid,
                lineOrder: order
            )
            startDanmaku(for: loaded)
            startPolling(roomId: room.roomId)
            scheduleSleep(settings.sleepMinutes)

            // 画面已出来，其余画质后台并发校验，不阻塞首帧。
            let lines = loaded.lines
            let allQualities = loaded.qualities
            let preferred = resolved.line
            qualityTask?.cancel()
            qualityTask = Task {
                let verified = await HuyaPlayURL.verifiedQualities(
                    lines: lines,
                    qualities: allQualities,
                    viewerUid: viewerUid,
                    preferred: preferred,
                    lineOrder: order
                )
                guard !Task.isCancelled else { return }
                if !verified.isEmpty {
                    if verified.contains(where: { $0.bitRate == initial.bitRate }) {
                        qualities = verified
                    } else {
                        qualities = [initial] + verified
                    }
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func startDanmaku(for detail: HuyaRoomDetail) {
        // 订阅组必须用频道/房间 topSid（实测 presenter uid 与 topSid 相同时可收到群聊推送）。
        let topSid = detail.topSid > 0 ? detail.topSid : detail.presenterUid
        let presenterUid = detail.presenterUid > 0 ? detail.presenterUid : topSid
        danmaku.start(
            anchorUid: topSid,
            topSid: topSid,
            subSid: detail.subSid,
            presenterUid: presenterUid,
            viewer: auth.viewer
        )
    }

    private func restartDanmakuIfNeeded() {
        guard let detail, detail.isLiving else { return }
        startDanmaku(for: detail)
        if auth.hasSendSession {
            toast.show("登录成功，现在可以发弹幕了", icon: "checkmark.circle.fill", style: .success)
        }
    }

    private func startPlayback(
        _ url: URL,
        detail: HuyaRoomDetail,
        quality: HuyaQuality,
        viewerUid: Int64,
        lineOrder: [String]
    ) {
        player.autoRetryEnabled = settings.autoRetry
        player.retryHandler = {
            guard let again = try? await HuyaPlayURL.resolve(
                lines: detail.lines,
                quality: quality,
                viewerUid: viewerUid,
                lineOrder: lineOrder,
                refresh: true
            ) else {
                return nil
            }
            return again.url
        }
        player.play(url)
    }

    private func switchStream(
        quality: HuyaQuality?,
        lineType: String? = nil,
        updateManualLine: Bool = false,
        isReload: Bool = false
    ) {
        guard let detail, detail.isLiving else { return }
        guard let targetQuality = quality ?? selectedQuality else { return }
        if updateManualLine {
            manualLineType = lineType
        }
        let order = currentLineOrder
        let preferred = lineType.flatMap { type in
            detail.lines.first { $0.cdnType == type }
        }
        let viewerUid = auth.viewerUid
        let lines = detail.lines
        switchTask?.cancel()
        isSwitchingStream = true
        switchTask = Task {
            do {
                let resolved = try await HuyaPlayURL.resolve(
                    lines: lines,
                    quality: targetQuality,
                    viewerUid: viewerUid,
                    preferred: preferred,
                    lineOrder: order,
                    refresh: true
                )
                guard !Task.isCancelled else { return }
                selectedQuality = targetQuality
                selectedLine = resolved.line
                settings.lastQualityBitRate = targetQuality.bitRate
                startPlayback(
                    resolved.url,
                    detail: detail,
                    quality: targetQuality,
                    viewerUid: viewerUid,
                    lineOrder: order
                )
                if isReload {
                    toast.show("已重新加载 · \(targetQuality.name) / \(resolved.line.cdnType)", icon: "arrow.clockwise", style: .info)
                } else if updateManualLine {
                    if let wanted = lineType {
                        if resolved.line.cdnType == wanted {
                            toast.show("已切换到 \(wanted) 线路 · \(targetQuality.name)", icon: "checkmark.circle.fill", style: .success)
                        } else {
                            toast.show("\(wanted) 线路暂不可用，已回退到 \(resolved.line.cdnType) 线路", icon: "arrow.triangle.swap", style: .info)
                        }
                    } else {
                        toast.show("已恢复自动线路（当前 \(resolved.line.cdnType)）", icon: "arrow.triangle.swap", style: .info)
                    }
                } else {
                    toast.show("已切换到 \(targetQuality.name)", icon: "checkmark.circle.fill", style: .success)
                }
                Haptic.success()
            } catch {
                guard !Task.isCancelled else { return }
                toast.show("切换失败：\(error.localizedDescription)", icon: "exclamationmark.triangle.fill", style: .error)
                Haptic.error()
            }
            if !Task.isCancelled {
                isSwitchingStream = false
            }
        }
    }

    private func reloadPlayer() {
        Haptic.light()
        if let detail, detail.isLiving, !danmaku.connectionState.isConnected {
            startDanmaku(for: detail)
        }
        if selectedQuality != nil {
            switchStream(quality: selectedQuality, isReload: true)
        } else if detail != nil {
            Task { await prepare() }
        }
    }

    private func startPolling(roomId: String) {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled else { return }
                guard let refreshed = try? await HuyaAPI.roomDetail(roomId: roomId) else { continue }
                if !refreshed.isLiving {
                    detail = refreshed
                    player.stop()
                    danmaku.stop()
                    toast.show("主播已下播", icon: "moon.zzz.fill", style: .info)
                    return
                }
                popularity = refreshed.room.popularity
            }
        }
    }

    private func scheduleSleep(_ minutes: Int) {
        sleepTask?.cancel()
        sleepTask = nil
        guard minutes > 0 else { return }
        let nanoseconds = UInt64(minutes) * 60 * 1_000_000_000
        sleepTask = Task {
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            player.player?.pause()
            Haptic.success()
            toast.show("已按定时关闭播放", icon: "moon.zzz.fill", style: .info)
            if settings.sleepMinutes != 0 {
                settings.sleepMinutes = 0
            }
        }
    }

    // MARK: - 交互

    private func toggleFollow() {
        let profile = followProfile
        guard profile.uid > 0 else {
            toast.show("主播信息加载中，请稍后再试", icon: "hourglass", style: .info)
            return
        }
        store.toggleFollow(profile)
        let following = store.isFollowing(profile.uid)
        Haptic.success()
        toast.show(
            following ? "已关注 \(profile.nick)" : "已取消关注 \(profile.nick)",
            icon: following ? "heart.fill" : "heart",
            style: .success
        )
    }

    private func sendDanmaku() {
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, !isSending else { return }
        guard auth.hasSendSession else {
            toast.show("登录状态无法发弹幕，请重新登录", icon: "person.crop.circle.badge.exclamationmark", style: .error)
            showLogin = true
            return
        }
        isSending = true
        Haptic.light()
        Task {
            do {
                try await danmaku.send(content, senderName: auth.nickname)
                draft = ""
                Haptic.success()
                toast.show("弹幕已发送", icon: "paperplane.fill", style: .success)
            } catch {
                Haptic.error()
                toast.show(error.localizedDescription, icon: "exclamationmark.triangle.fill", style: .error)
            }
            isSending = false
        }
    }

    private func openFullscreen() {
        Haptic.medium()
        composerFocused = false
        showFullscreen = true
    }

    private func togglePiP() {
        if player.isPiPActive {
            player.stopPiP()
            Haptic.light()
            return
        }
        guard player.isPiPSupported else {
            toast.show("当前设备不支持画中画", icon: "pip.exit", style: .error)
            return
        }
        if player.startPiP() {
            PlaybackKeeper.shared.model = player
            PlaybackKeeper.shared.room = detail?.room ?? room
            PlaybackKeeper.shared.needsReopen = false
            Haptic.light()
            toast.show("已进入画中画，可返回桌面继续观看", icon: "pip.enter", style: .info)
        } else {
            toast.show("画面尚未准备好，请稍后再试", icon: "pip.exit", style: .error)
        }
    }

    private func handleBack() {
        composerFocused = false
        if settings.autoPiPOnLeaveRoom && !player.isPiPActive && player.isReady && player.isPiPSupported {
            if player.startPiP() {
                armExitPiP()
                exitWithPiP = true
                danmaku.stop()
                Haptic.light()
                dismiss()
                return
            }
        }
        if player.isPiPActive {
            armExitPiP()
            exitWithPiP = true
            danmaku.stop()
            Haptic.light()
            dismiss()
            return
        }
        player.stop()
        danmaku.stop()
        dismiss()
    }

    private func armExitPiP() {
        PlaybackKeeper.shared.model = player
        PlaybackKeeper.shared.room = detail?.room ?? room
        PlaybackKeeper.shared.needsReopen = true
        player.stopPlaybackWhenPiPStops = true
        player.onPiPStopped = { [weak player] in
            PlaybackKeeper.shared.clear()
            player?.stop()
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            let isActivePlayback = (player.isPlaying || player.isBuffering) && player.failure == nil
            if settings.keepPlayingInBackground && settings.autoPiPInBackground
                && isActivePlayback && player.isPiPSupported && !player.isPiPActive {
                if player.startPiP() {
                    PlaybackKeeper.shared.model = player
                    PlaybackKeeper.shared.room = detail?.room ?? room
                    PlaybackKeeper.shared.needsReopen = false
                }
            } else if !settings.keepPlayingInBackground {
                wasPlayingBeforeBackground = player.isPlaying
                player.player?.pause()
            }
        case .active:
            if wasPlayingBeforeBackground, let avPlayer = player.player, avPlayer.timeControlStatus == .paused {
                avPlayer.play()
            }
            wasPlayingBeforeBackground = false
        default:
            break
        }
    }

    private func handleDisappear() {
        // 进入横屏全屏浮层时宿主并未真正离开，轮询/定时任务需要保持运行。
        if showFullscreen { return }
        qualityTask?.cancel()
        qualityTask = nil
        pollTask?.cancel()
        pollTask = nil
        sleepTask?.cancel()
        sleepTask = nil
        switchTask?.cancel()
        switchTask = nil
        if exitWithPiP {
            danmaku.stop()
            return
        }
        if player.isPiPActive {
            PlaybackKeeper.shared.model = player
            PlaybackKeeper.shared.room = detail?.room ?? room
            PlaybackKeeper.shared.needsReopen = true
            player.stopPlaybackWhenPiPStops = true
            player.onPiPStopped = { [weak player] in
                PlaybackKeeper.shared.clear()
                player?.stop()
            }
            danmaku.stop()
            return
        }
        player.stop()
        danmaku.stop()
    }

    private static func formatPopularity(_ value: Int64) -> String {
        if value >= 100_000_000 {
            return String(format: "%.1f亿", Double(value) / 100_000_000)
        }
        if value >= 10_000 {
            return String(format: "%.1f万", Double(value) / 10_000)
        }
        return "\(value)"
    }
}

// MARK: - 横屏全屏直播间

private struct FullscreenRoomView: View {
    let room: HuyaRoom
    let detail: HuyaRoomDetail?
    @ObservedObject var player: LivePlayerModel
    @ObservedObject var danmaku: HuyaDanmaku
    let qualities: [HuyaQuality]
    let selectedQuality: HuyaQuality?
    let availableLineTypes: [String]
    let actualLineType: String?
    let manualLineType: String?
    let isSwitchingStream: Bool
    let isFollowing: Bool
    let onSelectQuality: (HuyaQuality) -> Void
    let onSelectLine: (String?) -> Void
    let onReload: () -> Void
    let onFollow: () -> Void
    @Binding var draft: String

    @EnvironmentObject private var auth: HuyaAuth
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var toast: ToastCenter
    @Environment(\.dismiss) private var dismiss

    @State private var showControls = true
    @State private var isLocked = false
    @State private var showQualityPanel = false
    @State private var showDanmakuPanel = false
    @State private var showVideoPanel = false
    @State private var showLogin = false
    @State private var isSending = false
    @State private var hideTask: Task<Void, Never>?
    @FocusState private var inputFocused: Bool

    private enum Panel {
        case quality
        case danmaku
        case video
    }

    private var displayNick: String {
        let value = detail?.profile?.nick ?? detail?.room.nick ?? room.nick
        return value.isEmpty ? "主播" : value
    }

    private var displayAvatar: String {
        detail?.profile?.avatar ?? detail?.room.avatar ?? room.avatar
    }

    private var popularity: String {
        detail?.room.popularity ?? room.popularity
    }

    private var autoPiPEnabled: Bool {
        settings.keepPlayingInBackground && settings.autoPiPInBackground
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        auth.hasSendSession
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerSurface(
                model: player,
                gravity: settings.videoDisplayMode.videoGravity,
                autoPiP: autoPiPEnabled,
                isActiveSurface: true
            )
            .ignoresSafeArea()

            if settings.danmakuEnabled && settings.danmakuOverlayEnabled {
                DanmakuBulletOverlay(danmaku: danmaku)
                    .ignoresSafeArea()
            }

            // 点击画面切换控件显隐（放在画面之上、状态浮层之下）
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    handleTapBackground()
                }

            if player.isBuffering && player.failure == nil {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.2)
                    .allowsHitTesting(false)
            }

            if let failure = player.failure {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text(failure)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Button {
                        Haptic.light()
                        player.retry()
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                }
                .padding(18)
                .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            if !isLocked && showControls {
                controlsOverlay
                    .transition(.opacity)
            }

            lockButton
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.leading, 18)
                .opacity(isLocked || showControls ? 0.94 : 0)
                .allowsHitTesting(isLocked || showControls)

            if showQualityPanel || showDanmakuPanel || showVideoPanel {
                sidePanel
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            OrientationManager.force(.landscape)
            showControls = true
            scheduleHide()
        }
        .onDisappear {
            hideTask?.cancel()
            OrientationManager.force(.portrait)
        }
        .onChange(of: inputFocused) { _, focused in
            if focused {
                showControls = true
                hideTask?.cancel()
            } else {
                scheduleHide()
            }
        }
        .onChange(of: showLogin) { _, presented in
            if !presented {
                scheduleHide()
            }
        }
        .sheet(isPresented: $showLogin) {
            LoginView()
                .environmentObject(auth)
                .environmentObject(settings)
                .environmentObject(toast)
        }
    }

    // MARK: 横屏控件

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
                .background(
                    LinearGradient(colors: [.black.opacity(0.78), .clear], startPoint: .top, endPoint: .bottom)
                )
            Spacer(minLength: 0)
            bottomBar
                .padding(.horizontal, 16)
                .padding(.top, 28)
                .padding(.bottom, 10)
                .background(
                    LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                )
        }
    }

    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            topBarContent(showLabels: true)
            topBarContent(showLabels: false)
        }
    }

    private func topBarContent(showLabels: Bool) -> some View {
        HStack(spacing: showLabels ? 10 : 6) {
            PlayerGlassButton(icon: "xmark", size: showLabels ? 38 : 34) {
                exitFullscreen()
            }

            if showLabels {
                RemoteImage(
                    url: URL(string: displayAvatar),
                    placeholderSymbol: "person.crop.circle.fill",
                    maxPixel: 120
                )
                .frame(width: 38, height: 38)
                .clipShape(Circle())
                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(displayNick)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if showLabels {
                    Text(popularity.isEmpty ? "直播中" : "热度 \(popularity)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: showLabels ? nil : 68, alignment: .leading)

            Button {
                onFollow()
            } label: {
                Text(isFollowing ? "已关注" : "关注")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isFollowing ? Color.white.opacity(0.88) : Color.black.opacity(0.82))
                    .padding(.horizontal, showLabels ? 12 : 9)
                    .padding(.vertical, showLabels ? 7 : 6)
                    .background(
                        isFollowing
                            ? Color.white.opacity(0.22)
                            : Color(red: 1.0, green: 0.84, blue: 0.23),
                        in: Capsule()
                    )
            }
            .buttonStyle(.pressable)

            Spacer(minLength: showLabels ? 10 : 4)

            topBarButton(icon: "textformat.size", title: "弹幕设置", active: showDanmakuPanel, showTitle: showLabels) {
                togglePanel(.danmaku)
            }
            topBarButton(icon: "gearshape.fill", title: "视频设置", active: showVideoPanel, showTitle: showLabels) {
                togglePanel(.video)
            }
            topBarButton(icon: "arrow.clockwise", title: "重新加载", active: false, showTitle: showLabels) {
                onReload()
                scheduleHide()
            }
            if player.isPiPSupported {
                topBarButton(
                    icon: player.isPiPActive ? "pip.exit" : "pip.enter",
                    title: "画中画",
                    active: player.isPiPActive,
                    showTitle: showLabels
                ) {
                    togglePiP()
                }
            }
        }
    }

    private func topBarButton(icon: String, title: String, active: Bool, showTitle: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptic.light()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                if showTitle {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(active ? Theme.accent : .white)
            .padding(.horizontal, showTitle ? 10 : 9)
            .padding(.vertical, showTitle ? 8 : 9)
            .background(.black.opacity(0.44), in: Capsule())
            .overlay(
                Capsule().stroke(active ? Theme.accent.opacity(0.85) : Color.white.opacity(0.22), lineWidth: 1)
            )
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(title)
    }

    private var bottomBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                PlayerGlassButton(icon: player.isPlaying ? "pause.fill" : "play.fill", size: 38) {
                    player.togglePlayPause()
                }
                danmakuToggle(showTitle: true)
                qualityToggle(showTitle: true)
                Spacer(minLength: 8)
                composer(compact: false)
            }
            HStack(spacing: 8) {
                PlayerGlassButton(icon: player.isPlaying ? "pause.fill" : "play.fill", size: 32) {
                    player.togglePlayPause()
                }
                danmakuToggle(showTitle: false)
                qualityToggle(showTitle: false)
                Spacer(minLength: 4)
                composer(compact: true)
            }
        }
    }

    private func danmakuToggle(showTitle: Bool) -> some View {
        Button {
            settings.danmakuEnabled.toggle()
            Haptic.selection()
            toast.show(
                settings.danmakuEnabled ? "弹幕已开启" : "弹幕已关闭",
                icon: "text.bubble",
                style: .info
            )
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "text.bubble.fill")
                    .font(.caption)
                if showTitle {
                    Text(settings.danmakuEnabled ? "弹幕开" : "弹幕关")
                        .font(.caption.weight(.medium))
                }
            }
            .foregroundStyle(settings.danmakuEnabled ? Theme.accent : Color.white.opacity(0.75))
            .padding(.horizontal, showTitle ? 11 : 9)
            .padding(.vertical, showTitle ? 8 : 9)
            .background(.black.opacity(0.44), in: Capsule())
            .overlay(
                Capsule().stroke(
                    settings.danmakuEnabled ? Theme.accent.opacity(0.75) : Color.white.opacity(0.2),
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(settings.danmakuEnabled ? "关闭弹幕" : "开启弹幕")
    }

    private func qualityToggle(showTitle: Bool) -> some View {
        Button {
            togglePanel(.quality)
        } label: {
            HStack(spacing: 5) {
                if isSwitchingStream {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                } else {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption)
                }
                if showTitle {
                    Text(selectedQuality?.name ?? "画质线路")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.up")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .foregroundStyle(showQualityPanel ? Theme.accent : .white)
            .padding(.horizontal, showTitle ? 12 : 9)
            .padding(.vertical, showTitle ? 8 : 9)
            .background(.black.opacity(0.44), in: Capsule())
            .overlay(
                Capsule().stroke(
                    showQualityPanel ? Theme.accent.opacity(0.85) : Color.white.opacity(0.22),
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("画质与线路")
    }

    @ViewBuilder
    private func composer(compact: Bool) -> some View {
        if canSend {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "text.bubble")
                        .font(.caption)
                        .foregroundStyle(inputFocused ? Theme.accent : Color.white.opacity(0.7))
                    TextField("发个弹幕聊聊…", text: $draft)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .focused($inputFocused)
                        .submitLabel(.send)
                        .onSubmit { sendDanmaku() }
                        .onChange(of: draft) { _, value in
                            if value.count > 30 { draft = String(value.prefix(30)) }
                        }
                    if !draft.isEmpty {
                        Text("\(draft.count)/30")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(draft.count >= 30 ? Theme.accent : Color.white.opacity(0.55))
                    }
                }
                .padding(.horizontal, compact ? 9 : 12)
                .padding(.vertical, 9)
                .frame(width: compact ? 168 : 300)
                .background(.black.opacity(0.5), in: Capsule())
                .overlay(
                    Capsule().stroke(
                        inputFocused ? Theme.accent.opacity(0.85) : Color.white.opacity(0.22),
                        lineWidth: 1
                    )
                )

                Button {
                    sendDanmaku()
                } label: {
                    Group {
                        if isSending {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else {
                            Text("发送")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: compact ? 46 : 64, height: 36)
                    .background(
                        trimmedDraft.isEmpty || isSending ? Color.white.opacity(0.22) : Theme.accent,
                        in: Capsule()
                    )
                }
                .buttonStyle(.pressable)
                .disabled(trimmedDraft.isEmpty || isSending)
            }
        } else {
            Button {
                Haptic.light()
                hideTask?.cancel()
                showLogin = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: auth.isLoggedIn ? "exclamationmark.shield" : "person.crop.circle.badge.plus")
                        .font(.subheadline)
                    Text(auth.isLoggedIn ? "登录状态无法发弹幕，点击重新登录" : "登录后发弹幕")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, compact ? 10 : 16)
                .padding(.vertical, 9)
                .frame(width: compact ? 220 : 300)
                .background(Theme.accent.opacity(0.92), in: Capsule())
            }
            .buttonStyle(.pressable)
        }
    }

    private var lockButton: some View {
        Button {
            toggleLock()
        } label: {
            Image(systemName: isLocked ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.46), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.pressable)
    }

    @ViewBuilder
    private var sidePanel: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Group {
                if showQualityPanel {
                    QualityLinePanel(
                        onClose: { dismissPanels() },
                        qualities: qualities,
                        selectedQuality: selectedQuality,
                        availableLineTypes: availableLineTypes,
                        actualLineType: actualLineType,
                        manualLineType: manualLineType,
                        isLoading: isSwitchingStream,
                        onSelectQuality: { quality in onSelectQuality(quality) },
                        onSelectLine: { type in onSelectLine(type) }
                    )
                } else if showDanmakuPanel {
                    DanmakuSettingsView(onClose: { dismissPanels() })
                } else if showVideoPanel {
                    VideoSettingsView(onClose: { dismissPanels() })
                }
            }
            .frame(width: 380)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Theme.panelBackground)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 1)
            }
            .environment(\.colorScheme, .dark)
        }
        .transition(.move(edge: .trailing))
    }

    // MARK: 横屏交互

    private func handleTapBackground() {
        if showQualityPanel || showDanmakuPanel || showVideoPanel {
            dismissPanels()
            return
        }
        guard !isLocked else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls {
            scheduleHide()
        } else {
            hideTask?.cancel()
        }
    }

    private func toggleLock() {
        Haptic.medium()
        inputFocused = false
        if isLocked {
            withAnimation(.easeInOut(duration: 0.2)) {
                isLocked = false
                showControls = true
            }
            scheduleHide()
        } else {
            hideTask?.cancel()
            withAnimation(.easeInOut(duration: 0.2)) {
                isLocked = true
                showControls = false
                closePanels()
            }
        }
    }

    private func togglePanel(_ panel: Panel) {
        Haptic.light()
        inputFocused = false
        hideTask?.cancel()
        showControls = true
        withAnimation(.easeOut(duration: 0.22)) {
            switch panel {
            case .quality:
                let wasOpen = showQualityPanel
                closePanels()
                showQualityPanel = !wasOpen
            case .danmaku:
                let wasOpen = showDanmakuPanel
                closePanels()
                showDanmakuPanel = !wasOpen
            case .video:
                let wasOpen = showVideoPanel
                closePanels()
                showVideoPanel = !wasOpen
            }
        }
    }

    private func dismissPanels() {
        withAnimation(.easeOut(duration: 0.2)) {
            closePanels()
        }
        scheduleHide()
    }

    private func closePanels() {
        showQualityPanel = false
        showDanmakuPanel = false
        showVideoPanel = false
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard !isLocked, !inputFocused, !showQualityPanel, !showDanmakuPanel, !showVideoPanel, !showLogin else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            if !isLocked && !inputFocused {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showControls = false
                }
            }
        }
    }

    private func exitFullscreen() {
        hideTask?.cancel()
        inputFocused = false
        dismiss()
    }

    private func sendDanmaku() {
        let content = trimmedDraft
        guard !content.isEmpty, !isSending else { return }
        guard auth.hasSendSession else {
            toast.show("登录状态无法发弹幕，请重新登录", icon: "person.crop.circle.badge.exclamationmark", style: .error)
            showLogin = true
            return
        }
        isSending = true
        Haptic.light()
        Task {
            do {
                try await danmaku.send(content, senderName: auth.nickname)
                draft = ""
                Haptic.success()
                toast.show("弹幕已发送", icon: "paperplane.fill", style: .success)
            } catch {
                Haptic.error()
                toast.show(error.localizedDescription, icon: "exclamationmark.triangle.fill", style: .error)
            }
            isSending = false
        }
    }

    private func togglePiP() {
        if player.isPiPActive {
            player.stopPiP()
            Haptic.light()
            return
        }
        if player.startPiP() {
            PlaybackKeeper.shared.model = player
            PlaybackKeeper.shared.room = room
            PlaybackKeeper.shared.needsReopen = false
            Haptic.light()
            toast.show("已进入画中画", icon: "pip.enter", style: .info)
        } else {
            toast.show("画面尚未准备好，请稍后再试", icon: "pip.exit", style: .error)
        }
        scheduleHide()
    }
}