import SwiftUI

/// 直播间。播放器使用 AVKit，清晰度与弹幕开关放在播放器下方。
struct RoomView: View {
    let room: HuyaRoom
    @EnvironmentObject private var auth: HuyaAuth
    @StateObject private var player = PlayerModel()
    @StateObject private var danmaku = HuyaDanmaku()
    @State private var detail: HuyaRoomDetail?
    @State private var selectedQuality: HuyaQuality?
    @State private var showDanmaku = true
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var popularity: String = ""

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack {
                        PlayerView(player: player)
                            .frame(height: playerHeight(for: proxy.size))
                        if showDanmaku {
                            DanmakuOverlayView(danmaku: danmaku)
                        }
                    }
                    .background(.black)

                    VStack(alignment: .leading, spacing: 14) {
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

                        if let detail, detail.qualities.count > 1 {
                            Picker("画质", selection: qualityBinding(detail)) {
                                ForEach(detail.qualities) { quality in
                                    Text(quality.name).tag(quality.id)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        Toggle("显示弹幕", isOn: $showDanmaku)
                    }
                    .padding(16)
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
    }

    private func playerHeight(for size: CGSize) -> CGFloat {
        let byWidth = size.width * 9 / 16
        return max(180, min(byWidth, size.height * 0.5))
    }

    private func qualityBinding(_ detail: HuyaRoomDetail) -> Binding<Int> {
        Binding(
            get: { selectedQuality?.id ?? detail.qualities[0].id },
            set: { newValue in
                guard let quality = detail.qualities.first(where: { $0.id == newValue }) else { return }
                selectedQuality = quality
                Task { await applyQuality(quality) }
            }
        )
    }

    private func prepare() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        await auth.ensureAnonymousIdentity()
        do {
            let loaded = try await HuyaAPI.roomDetail(roomId: room.roomId)
            guard loaded.isLiving else { throw HuyaError.notLiving }
            guard !loaded.lines.isEmpty else { throw HuyaError.noPlayback }
            detail = loaded
            popularity = loaded.room.popularity
            let quality = loaded.qualities.first ?? HuyaQuality(bitRate: 0, name: "原画")
            selectedQuality = quality
            try await startPlayback(line: loaded.lines[0], quality: quality)
            danmaku.start(topSid: loaded.topSid, presenterUid: loaded.presenterUid)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyQuality(_ quality: HuyaQuality) async {
        guard let detail, let line = detail.lines.first else { return }
        do {
            try await startPlayback(line: line, quality: quality)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startPlayback(line: HuyaLine, quality: HuyaQuality) async throws {
        let lease = try HuyaPlayURL.hlsURL(line: line, quality: quality, viewerUid: auth.viewerUid)
        player.play(lease.url)
        // 签名有效期约五分钟，到期前重新拉取房间详情并换新地址。
        let roomId = room.roomId
        let viewerUid = auth.viewerUid
        player.scheduleRefresh(at: lease.refreshAt) {
            guard let refreshed = try? await HuyaAPI.roomDetail(roomId: roomId),
                  let newLine = refreshed.lines.first,
                  let newLease = try? HuyaPlayURL.hlsURL(line: newLine, quality: quality, viewerUid: viewerUid)
            else {
                return nil
            }
            return newLease.url
        }
    }
}