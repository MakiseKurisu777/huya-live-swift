import SwiftUI
import UIKit

/// 直播间。播放器使用 AVKit 系统控件；清晰度与弹幕开关在播放器右上角。
/// 主播未开播时改为展示主播主页与回放。
struct RoomView: View {
    let room: HuyaRoom
    @EnvironmentObject private var auth: HuyaAuth
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: LocalStore
    @StateObject private var player = PlayerModel()
    @StateObject private var danmaku = HuyaDanmaku()
    @State private var detail: HuyaRoomDetail?
    @State private var qualities: [HuyaQuality] = []
    @State private var selectedQuality: HuyaQuality?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var popularity: String = ""
    @State private var showSettings = false
    @State private var copied = false
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let detail, !detail.isLiving {
                        ProfileView(detail: detail)
                    } else {
                        playerSection(height: playerHeight(for: proxy.size))
                        anchorSection
                        danmakuSection
                        recommendSection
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
            pollTask?.cancel()
            player.stop()
            danmaku.stop()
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

            HStack(spacing: 8) {
                Button {
                    settings.danmakuEnabled.toggle()
                } label: {
                    Label(
                        settings.danmakuEnabled ? "弹幕开" : "弹幕关",
                        systemImage: "text.bubble"
                    )
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.45), in: Capsule())
                }

                Button {
                    showSettings = true
                } label: {
                    Label(selectedQuality?.name ?? "画质", systemImage: "slider.horizontal.3")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.45), in: Capsule())
                }
            }
            .padding(10)
        }
        .background(.black)
    }

    private var anchorSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let detail {
                Text(detail.room.title)
                    .font(.headline)

                HStack(spacing: 12) {
                    AsyncImage(url: URL(string: detail.profile?.avatar ?? detail.room.avatar)) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        default:
                            Image(systemName: "person.crop.circle.fill")
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(detail.profile?.nick ?? detail.room.nick)
                            .font(.subheadline.weight(.medium))
                        HStack(spacing: 6) {
                            Text("房间号 \(detail.room.roomId)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !popularity.isEmpty {
                                Text("热度 \(popularity)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Spacer(minLength: 0)

                    followButton(detail)
                }

                HStack(spacing: 16) {
                    Button {
                        store.toggleFavorite(detail.room)
                    } label: {
                        Label(
                            store.isFavorite(detail.room.roomId) ? "已收藏" : "收藏",
                            systemImage: store.isFavorite(detail.room.roomId) ? "star.fill" : "star"
                        )
                    }

                    if let shareURL = URL(string: "https://www.huya.com/\(detail.room.roomId)") {
                        ShareLink(item: shareURL) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    }

                    Button {
                        UIPasteboard.general.string = detail.room.roomId
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : "复制房间号", systemImage: "doc.on.doc")
                    }
                }
                .font(.footnote)
                .foregroundStyle(Theme.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private func followButton(_ detail: HuyaRoomDetail) -> some View {
        let profile = detail.profile ?? HuyaProfile(
            uid: detail.presenterUid,
            nick: detail.room.nick,
            avatar: detail.room.avatar,
            roomId: detail.room.roomId
        )
        let following = store.isFollowing(profile.uid)
        return Button {
            store.toggleFollow(profile)
        } label: {
            Text(following ? "已关注" : "关注")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    following ? Color(.systemGray5) : Theme.accent,
                    in: Capsule()
                )
                .foregroundStyle(following ? Color.primary : Color.white)
        }
    }

    private var filteredMessages: [HuyaDanmakuMessage] {
        let keywords = settings.danmakuKeywords
        guard !keywords.isEmpty else { return danmaku.messages }
        return danmaku.messages.filter { message in
            guard case .chat = message.kind else { return true }
            return !keywords.contains { message.content.localizedCaseInsensitiveContains($0) }
        }
    }

    private var danmakuSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("弹幕")
                    .font(.headline)
                Spacer()
                Text("\(filteredMessages.count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if filteredMessages.isEmpty {
                Text("暂无弹幕")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filteredMessages.suffix(60)) { message in
                    danmakuRow(message)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private func danmakuRow(_ message: HuyaDanmakuMessage) -> some View {
        switch message.kind {
        case .chat:
            HStack(alignment: .top, spacing: 6) {
                Text(message.userName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(message.content)
                    .font(.footnote)
            }
        case .gift(let giftName):
            Text("\(message.userName) 送出 \(giftName)")
                .font(.footnote)
                .foregroundStyle(Theme.accent)
        case .system:
            Text("系统：\(message.userName)")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .popularity:
            EmptyView()
        }
    }

    private var recommendSection: some View {
        Group {
            if let detail, !detail.recommends.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("相关推荐")
                        .font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 14) {
                        ForEach(detail.recommends) { item in
                            NavigationLink {
                                RoomView(room: item)
                            } label: {
                                RoomCardView(room: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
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
                    VStack(alignment: .leading, spacing: 4) {
                        Text("屏蔽词（逗号分隔）")
                            .font(.subheadline)
                        TextField("例如：加群,广告", text: $settings.danmakuKeywordsText)
                            .textFieldStyle(.roundedBorder)
                    }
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
            store.recordHistory(loaded.room)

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
            startPolling(roomId: room.roomId)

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

    /// 每 30 秒重拉一次房间详情：刷新热度，并在下播时切到主播主页。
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
                    return
                }
                popularity = refreshed.room.popularity
            }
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
