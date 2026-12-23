import AVFoundation
import Combine
import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// 全局方向锁：首页/竖屏直播间只允许竖屏，进入全屏播放器时切到横屏。
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }
}

@main
struct HuyaLiveApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var auth = HuyaAuth()
    @StateObject private var settings = AppSettings()
    @StateObject private var store = LocalStore()
    @StateObject private var toast = ToastCenter()

    init() {
        // 加大 URL 缓存：封面、接口与播放列表统一缓存，减少重复网络请求。
        URLCache.shared = URLCache(
            memoryCapacity: 64 * 1024 * 1024,
            diskCapacity: 256 * 1024 * 1024,
            directory: nil
        )
        // 允许后台继续播放（配合画中画）。
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // 音频会话失败不影响前台播放。
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(auth)
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(toast)
                .tint(Theme.accent)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var auth: HuyaAuth
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: LocalStore
    @EnvironmentObject private var toast: ToastCenter
    @State private var selection = 0
    @State private var pipRoom: HuyaRoom?
    @State private var didBootstrap = false

    var body: some View {
        TabView(selection: $selection) {
            HomeView()
                .tabItem { Label("首页", systemImage: "house.fill") }
                .tag(0)

            CategoryListView()
                .tabItem { Label("分区", systemImage: "square.grid.2x2") }
                .tag(1)

            MineView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(2)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .overlay(alignment: .top) {
            ToastOverlay()
        }
        .onAppear {
            guard !didBootstrap else { return }
            didBootstrap = true
            auth.restore()
            settings.restore()
            store.restore()
        }
        // 设置变化节流落盘，避免拖动滑块时频繁写 UserDefaults。
        .onReceive(settings.objectWillChange.debounce(for: .milliseconds(350), scheduler: RunLoop.main)) { _ in
            settings.save()
        }
        // 从画中画回到播放页：重新打开退出的直播间。
        .onReceive(NotificationCenter.default.publisher(for: .openRoomFromPiP)) { _ in
            guard PlaybackKeeper.shared.needsReopen, let room = PlaybackKeeper.shared.room else { return }
            PlaybackKeeper.shared.needsReopen = false
            // 旧的画中画播放器先彻底停止，避免与新打开直播间的播放器同时出声。
            let keeper = PlaybackKeeper.shared
            let old = keeper.model
            old?.stopPlaybackWhenPiPStops = false
            old?.stopPiP()
            old?.stop()
            keeper.clear()
            pipRoom = room
        }
        .fullScreenCover(item: $pipRoom) { room in
            RoomView(room: room)
                .environmentObject(auth)
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(toast)
        }
    }
}

/// 房间卡片。封面 16:9，底部渐变叠加主播名与热度，标题两行，分区胶囊。
struct RoomCardView: View {
    let room: HuyaRoom

    private var imageURL: URL? {
        let raw = room.cover.isEmpty ? room.avatar : room.cover
        return raw.isEmpty ? nil : URL(string: raw)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            RemoteImage(
                url: imageURL,
                placeholderSymbol: room.cover.isEmpty ? "person.crop.square" : "photo",
                maxPixel: 720
            )
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .bottom) {
                HStack(spacing: 4) {
                    if !room.nick.isEmpty {
                        Text(room.nick)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if !room.popularity.isEmpty {
                        HStack(spacing: 2) {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Color(red: 1.0, green: 0.68, blue: 0.2))
                            Text(room.popularity)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
                .padding(.top, 24)
                .background(
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.64)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Text(room.title.isEmpty ? room.nick : room.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)

            HStack(spacing: 3) {
                Text(room.areaName.isEmpty ? "直播" : room.areaName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                Image(systemName: "ellipsis")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(90))
            }
        }
    }
}

/// 通用加载失败占位。
struct ErrorPlaceholder: View {
    let message: String
    let retry: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label("加载失败", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("重试") {
                Haptic.light()
                Task { await retry() }
            }
            .buttonStyle(.borderedProminent)
        }
    }
}