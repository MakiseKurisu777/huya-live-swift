import SwiftUI

/// 直播间。播放器使用 AVKit；清晰度与弹幕设置收进播放器右上角的「画质」按钮里。
/// 主播未开播时改为展示主播主页与回放。
struct RoomView: View {
    let room: HuyaRoom
    @EnvironmentObject private var auth: HuyaAuth
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var player = PlayerModel()
    @StateObject private var danmaku = HuyaDanmaku()
    @State private var detail: HuyaRoomDetail?
    @State private var qualities: [HuyaQuality] = []
    @State private var selectedQuality: HuyaQuality?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var popularity: String = ""
    @State private var showSettings = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let detail, !detail.isLiving {
                        ProfileView(detail: detail)
                    } else {
                        playerSection(height: playerHeight(for: proxy.size))
                        infoSection
                    }
                }
            }
        }
        .navigationTitle(room.nick)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if isLoading {
                ProgressView()
            } else if let errorMessage {
                ErrorPlaceholder(message: errorMessage) { await prepare() }
            }
        }
        .task { await prepare() }
        .onDisappear {
            player.stop()
            danmaku.stop()
        }
        .onChange(of: danmaku.streamEnded) { _, ended in
            if ended { errorMessage = "直播已结束" }
        }
        .onChange(of: danmaku.popularity) { _, value in
            if let value { popularity = "\(value)" }
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
        }
    }

    private func playerHeight(for size: CGSize) -> CGFloat {
        let byWidth = size.width * 9 / 16
        return max(180, min(byWidth, size.height * 0.5))
    }

    private func playerSection(height: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            PlayerView(player: player)
                .frame(height: height)

            if settings.danmakuEnabled {
                DanmakuOverlayView(danmaku: danmaku)
            }

            Button {
                showSettings = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                    Text(selectedQuality?.name ?? "画质")
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.45), in: Capsule())
            }
            .padding(10)
        }
        .background(.black)
    }

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let detail {
                Text(detail.room.title)
                    .font(.headline)
                HStack(spacing: 8) {
                    Text(detail.room.nick)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !popularity.isEmpty {
                        Text("热度 \(popularity)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var settingsSheet: some View {
        NavigationStack {
            List {
                Section("清晰度") {
                    if qualities.isEmpty {
                        Text("正在检测可用画质…")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(qualities) { quality in
                            Button {
                                select(quality)
                            } label: {
                                HStack {
                                    Text(quality.name)
                                    Spacer()
                                    if quality.id == selectedQuality?.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }

                Section("弹幕") {
                    Toggle("显示弹幕", isOn: $settings.danmakuEnabled)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("字号 \(Int(settings.danmakuFontSize))")
                            .font(.subheadline)
                        Slider(value: $settings.danmakuFontSize, in: 12...24, step: 1)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("不透明度 \(Int(settings.danmakuOpacity * 100))%")
                            .font(.subheadline)
                        Slider(value: $settings.danmakuOpacity, in: 0.3...1, step: 0.05)
                    }
                    Stepper("最多显示 \(settings.danmakuMaxCount) 条", value: $settings.danmakuMaxCount, in: 1...20)
                }
            }
            .navigationTitle("播放设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showSettings = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func select(_ quality: HuyaQuality) {
        selectedQuality = quality
        settings.lastQualityBitRate = quality.bitRate
        showSettings = false
        Task { await applyQuality(quality) }
    }

    private func prepare() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        await auth.ensureAnonymousIdentity()
        do {
            let loaded = try await HuyaAPI.roomDetail(roomId: room.roomId)
            detail = loaded
            popularity = loaded.room.popularity

            // 未开播：交给主播主页展示资料与回放。
            guard loaded.isLiving else { return }
            guard !loaded.lines.isEmpty else { throw HuyaError.noPlayback }

            let viewerUid = auth.viewerUid
            let order = settings.linePreference.order
            let initial = settings.pickQuality(from: loaded.qualities) ?? HuyaQuality(bitRate: 0, name: "原画")
            let resolved = try await HuyaPlayURL.resolve(
                lines: loaded.lines,
                quality: initial,
                viewerUid: viewerUid,
                lineOrder: order
            )

            selectedQuality = initial
            qualities = [initial]
            startPlayback(
                resolved.url,
                detail: loaded,
                quality: initial,
                viewerUid: viewerUid,
                lineOrder: order
            )
            danmaku.start(topSid: loaded.topSid, presenterUid: loaded.presenterUid)

            // 其余档位在后台逐个实测，可用才进列表。
            let verified = await HuyaPlayURL.verifiedQualities(
                lines: loaded.lines,
                qualities: loaded.qualities,
                viewerUid: viewerUid,
                preferred: resolved.line,
                lineOrder: order
            )
            if !verified.isEmpty {
                qualities = verified
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyQuality(_ quality: HuyaQuality) async {
        guard let detail else { return }
        let viewerUid = auth.viewerUid
        let order = settings.linePreference.order
        do {
            let resolved = try await HuyaPlayURL.resolve(
                lines: detail.lines,
                quality: quality,
                viewerUid: viewerUid,
                lineOrder: order
            )
            startPlayback(
                resolved.url,
                detail: detail,
                quality: quality,
                viewerUid: viewerUid,
                lineOrder: order
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startPlayback(
        _ url: URL,
        detail: HuyaRoomDetail,
        quality: HuyaQuality,
        viewerUid: Int64,
        lineOrder: [String]
    ) {
        if settings.autoRetry {
            player.retryHandler = {
                guard let again = try? await HuyaPlayURL.resolve(
                    lines: detail.lines,
                    quality: quality,
                    viewerUid: viewerUid,
                    lineOrder: lineOrder
                ) else {
                    return nil
                }
                return again.url
            }
        } else {
            player.retryHandler = nil
        }
        player.play(url)
    }
}
