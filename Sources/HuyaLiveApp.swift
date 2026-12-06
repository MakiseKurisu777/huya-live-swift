import AVFoundation
import SwiftUI

enum Theme {
    /// 唯一的强调色，与应用图标一致。
    static let accent = Color(red: 1.0, green: 0.42, blue: 0.17)
}

@main
struct HuyaLiveApp: App {
    @StateObject private var auth = HuyaAuth()
    @StateObject private var settings = AppSettings()
    @StateObject private var store = LocalStore()

    init() {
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
                .tint(Theme.accent)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var auth: HuyaAuth
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: LocalStore
    @State private var selection = 0

    var body: some View {
        TabView(selection: $selection) {
            HomeView()
                .tabItem { Label("推荐", systemImage: "flame") }
                .tag(0)

            CategoryListView()
                .tabItem { Label("分区", systemImage: "square.grid.2x2") }
                .tag(1)

            SearchView()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(2)

            MineView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(3)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(4)
        }
        .onAppear {
            auth.restore()
            settings.restore()
            store.restore()
        }
        // 任何设置变化都立即落盘。
        .onChange(of: settings.qualityStrategy) { _, _ in settings.save() }
        .onChange(of: settings.linePreference) { _, _ in settings.save() }
        .onChange(of: settings.autoRetry) { _, _ in settings.save() }
        .onChange(of: settings.danmakuEnabled) { _, _ in settings.save() }
        .onChange(of: settings.danmakuFontSize) { _, _ in settings.save() }
        .onChange(of: settings.danmakuOpacity) { _, _ in settings.save() }
        .onChange(of: settings.danmakuMaxCount) { _, _ in settings.save() }
        .onChange(of: settings.danmakuKeywordsText) { _, _ in settings.save() }
        .onChange(of: settings.lastQualityBitRate) { _, _ in settings.save() }
        .onChange(of: settings.pinnedAreas) { _, _ in settings.save() }
        .onChange(of: settings.pinnedInitialized) { _, _ in settings.save() }
    }
}

/// 房间卡片。封面固定 16:9，标题与主播名各占一行。
/// 没有封面的结果（例如未开播的主播）改用头像占位。
struct RoomCardView: View {
    let room: HuyaRoom

    private var imageURL: URL? {
        let raw = room.cover.isEmpty ? room.avatar : room.cover
        return raw.isEmpty ? nil : URL(string: raw)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: imageURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    Rectangle()
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: room.cover.isEmpty ? "person.crop.square" : "photo")
                                .font(.title3)
                                .foregroundStyle(.tertiary)
                        }
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(room.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)

            HStack(spacing: 6) {
                Text(room.nick)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !room.popularity.isEmpty {
                    Text(room.popularity)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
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
                Task { await retry() }
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
