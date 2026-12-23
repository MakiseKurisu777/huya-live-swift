import SwiftUI

// MARK: - 弹幕信息流

/// 竖屏直播间的弹幕信息流。自动跟随最新弹幕；用户上滑查看历史时暂停跟随并提示新弹幕数量。
struct DanmakuFeedView: View {
    @ObservedObject var danmaku: HuyaDanmaku
    @EnvironmentObject private var settings: AppSettings

    @State private var autoScroll = true
    @State private var userInteracting = false
    @State private var unseenCount = 0
    @State private var lastSeenTotal = 0

    private var visibleMessages: [HuyaDanmakuMessage] {
        let keywords = settings.danmakuKeywords
        let filtered = danmaku.messages.filter { message in
            guard case .chat = message.kind else { return true }
            guard !keywords.isEmpty else { return true }
            return !keywords.contains { message.content.localizedCaseInsensitiveContains($0) }
        }
        return Array(filtered.suffix(120))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        if visibleMessages.isEmpty {
                            emptyState
                                .frame(maxWidth: .infinity)
                                .padding(.top, 28)
                        }
                        ForEach(visibleMessages) { message in
                            DanmakuFeedRow(message: message)
                                .id(message.id)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("danmaku-feed-bottom")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { _ in
                            userInteracting = true
                        }
                        .onEnded { _ in
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                                userInteracting = false
                            }
                        }
                )
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentSize.height - geometry.containerSize.height - geometry.contentOffset.y
                } action: { _, distance in
                    if distance < 42 {
                        autoScroll = true
                        unseenCount = 0
                        lastSeenTotal = danmaku.messageTotal
                    } else if userInteracting && distance > 60 {
                        autoScroll = false
                    }
                }
                .onChange(of: danmaku.messageSeq) { _, _ in
                    if autoScroll {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("danmaku-feed-bottom", anchor: .bottom)
                        }
                        lastSeenTotal = danmaku.messageTotal
                        unseenCount = 0
                    } else {
                        unseenCount = min(max(danmaku.messageTotal - lastSeenTotal, 1), 99)
                    }
                }

                if !autoScroll && unseenCount > 0 {
                    Button {
                        Haptic.light()
                        autoScroll = true
                        unseenCount = 0
                        lastSeenTotal = danmaku.messageTotal
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo("danmaku-feed-bottom", anchor: .bottom)
                        }
                    } label: {
                        Label("\(unseenCount) 条新弹幕", systemImage: "arrow.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Theme.accent, in: Capsule())
                            .shadow(color: .black.opacity(0.18), radius: 6, x: 0, y: 3)
                    }
                    .buttonStyle(.pressable)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: unseenCount == 0)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 8) {
            switch danmaku.connectionState {
            case .connected:
                Image(systemName: "text.bubble")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
                Text("暂无弹幕，来抢沙发")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .connecting:
                ProgressView()
                Text("弹幕连接中…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .reconnecting(let attempt):
                Image(systemName: "wifi.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(.orange)
                Text("弹幕连接断开，正在第 \(attempt) 次重连…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let reason = danmaku.lastDisconnectReason, !reason.isEmpty {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            case .idle:
                Text("弹幕未连接")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 信息流里的一条弹幕。
struct DanmakuFeedRow: View {
    let message: HuyaDanmakuMessage

    var body: some View {
        switch message.kind {
        case .chat:
            HStack(alignment: .top, spacing: 4) {
                Text("\(displayName(message.userName))：")
                    .font(.system(size: 14, weight: message.isOwn ? .semibold : .regular))
                    .foregroundStyle(message.isOwn ? Theme.accent : Color(.secondaryLabel))
                Text(message.content)
                    .font(.system(size: 14))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, message.isOwn ? 8 : 0)
            .padding(.vertical, message.isOwn ? 4 : 0)
            .background(
                message.isOwn ? Theme.accent.opacity(0.09) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        case .gift(let giftName):
            HStack(spacing: 4) {
                Image(systemName: "gift.fill")
                    .font(.caption2)
                    .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.2))
                Text("\(displayName(message.userName)) 送出 \(giftName)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(red: 0.95, green: 0.62, blue: 0.12))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .system:
            Text("\(message.userName) 进入直播间")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        case .notice(let text):
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Theme.accent.opacity(0.1), in: Capsule())
        case .popularity:
            EmptyView()
        }
    }

    private func displayName(_ raw: String) -> String {
        if message.isOwn { return "我" }
        return raw.isEmpty ? "观众" : raw
    }
}

// MARK: - 横向滚动弹幕浮层

/// 视频画面上的滚动弹幕。按轨道轮转、限制并发数量，不拦截手势。
struct DanmakuBulletOverlay: View {
    @ObservedObject var danmaku: HuyaDanmaku
    @EnvironmentObject private var settings: AppSettings
    var laneCount: Int = 5
    var topOffset: CGFloat = 0

    @State private var bullets: [Bullet] = []
    @State private var laneFreeAt: [Date] = []
    @State private var lastSpawnedId: UUID?
    @State private var hasSpawnedOnce = false

    private let maxBullets = 24

    struct Bullet: Identifiable {
        let id = UUID()
        let text: String
        let color: Color
        let lane: Int
        let fontSize: CGFloat
        let opacity: Double
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(bullets) { bullet in
                    BulletText(bullet: bullet, containerWidth: geometry.size.width, topOffset: topOffset) {
                        bullets.removeAll { $0.id == bullet.id }
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .clipped()
        .allowsHitTesting(false)
        .onAppear {
            lastSpawnedId = danmaku.messages.last?.id
            hasSpawnedOnce = true
            laneFreeAt = Array(repeating: .distantPast, count: max(1, laneCount))
        }
        .onChange(of: danmaku.messageSeq) { _, _ in
            spawn()
        }
    }

    private func spawn() {
        guard settings.danmakuEnabled, settings.danmakuOverlayEnabled else { return }
        let all = danmaku.messages
        var fresh: [HuyaDanmakuMessage] = []
        if let last = lastSpawnedId, let index = all.firstIndex(where: { $0.id == last }) {
            fresh = Array(all[(index + 1)...])
        } else if hasSpawnedOnce {
            fresh = all.last.map { [$0] } ?? []
        } else {
            fresh = Array(all.suffix(4))
        }
        lastSpawnedId = all.last?.id
        hasSpawnedOnce = true
        guard !fresh.isEmpty else { return }
        let lanes = max(1, laneCount)
        if laneFreeAt.count != lanes {
            laneFreeAt = Array(repeating: .distantPast, count: lanes)
        }

        let keywords = settings.danmakuKeywords
        for message in fresh.prefix(6) {
            let text: String
            let color: Color
            switch message.kind {
            case .chat:
                if !keywords.isEmpty && keywords.contains(where: { message.content.localizedCaseInsensitiveContains($0) }) {
                    continue
                }
                text = message.isOwn ? "我：\(message.content)" : message.content
                color = message.isOwn ? Theme.accent : .white
            case .gift(let giftName):
                text = "\(message.userName) 送出 \(giftName)"
                color = Color(red: 1.0, green: 0.84, blue: 0.35)
            default:
                continue
            }
            let now = Date()
            let lane: Int
            if let free = laneFreeAt.firstIndex(where: { $0 <= now }) {
                lane = free
            } else if let earliest = laneFreeAt.indices.min(by: { laneFreeAt[$0] < laneFreeAt[$1] }) {
                lane = earliest
            } else {
                lane = 0
            }
            let fontSize = CGFloat(settings.danmakuFontSize)
            laneFreeAt[lane] = now.addingTimeInterval(max(2.8, Double(text.count) * 0.14 + 1.2))
            bullets.append(
                Bullet(
                    text: text,
                    color: color,
                    lane: lane,
                    fontSize: fontSize,
                    opacity: settings.danmakuOpacity
                )
            )
        }
        let cap = min(maxBullets, max(1, settings.danmakuMaxCount))
        if bullets.count > cap {
            bullets.removeFirst(bullets.count - cap)
        }
    }
}

private struct BulletText: View {
    let bullet: DanmakuBulletOverlay.Bullet
    let containerWidth: CGFloat
    let topOffset: CGFloat
    let onFinish: () -> Void

    @State private var offsetX: CGFloat

    init(bullet: DanmakuBulletOverlay.Bullet, containerWidth: CGFloat, topOffset: CGFloat, onFinish: @escaping () -> Void) {
        self.bullet = bullet
        self.containerWidth = containerWidth
        self.topOffset = topOffset
        self.onFinish = onFinish
        _offsetX = State(initialValue: containerWidth + 24)
    }

    var body: some View {
        Text(bullet.text)
            .font(.system(size: bullet.fontSize, weight: .medium))
            .foregroundStyle(bullet.color)
            .shadow(color: .black.opacity(0.7), radius: 1.5, x: 0, y: 1)
            .lineLimit(1)
            .fixedSize()
            .opacity(bullet.opacity)
            .offset(x: offsetX, y: 54 + topOffset + CGFloat(bullet.lane) * (bullet.fontSize + 8))
            .onAppear {
                let distance = containerWidth + 440
                let duration = max(4.6, Double(distance) / 105.0)
                withAnimation(.linear(duration: duration)) {
                    offsetX = -420
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                    onFinish()
                }
            }
    }
}

// MARK: - 弹幕设置面板

/// 弹幕设置。用于横屏侧边面板，也可在竖屏以 sheet 弹出。
struct DanmakuSettingsView: View {
    var onClose: (() -> Void)?
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PanelHeader(title: "弹幕设置", onClose: onClose)

                PanelToggleRow(
                    title: "显示弹幕",
                    subtitle: "关闭后隐藏弹幕信息流与滚动弹幕",
                    isOn: $settings.danmakuEnabled
                )

                PanelToggleRow(
                    title: "滚动弹幕",
                    subtitle: "视频画面上从右向左飘过的弹幕",
                    isOn: $settings.danmakuOverlayEnabled
                )

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("字号")
                            .font(.subheadline)
                            .foregroundStyle(.white)
                        Spacer()
                        Text("\(Int(settings.danmakuFontSize)) pt")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    Slider(value: $settings.danmakuFontSize, in: 12...24, step: 1)
                        .tint(Theme.accent)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("不透明度")
                            .font(.subheadline)
                            .foregroundStyle(.white)
                        Spacer()
                        Text("\(Int(settings.danmakuOpacity * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    Slider(value: $settings.danmakuOpacity, in: 0.3...1, step: 0.05)
                        .tint(Theme.accent)
                }

                HStack {
                    Text("同屏最多显示")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    Spacer()
                    HStack(spacing: 12) {
                        Button {
                            if settings.danmakuMaxCount > 1 {
                                settings.danmakuMaxCount -= 1
                                Haptic.selection()
                            }
                        } label: {
                            Image(systemName: "minus")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.1), in: Circle())
                        }
                        .buttonStyle(.pressable)
                        Text("\(settings.danmakuMaxCount) 条")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(minWidth: 42)
                        Button {
                            if settings.danmakuMaxCount < 20 {
                                settings.danmakuMaxCount += 1
                                Haptic.selection()
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.1), in: Circle())
                        }
                        .buttonStyle(.pressable)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("屏蔽词（逗号分隔）")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    TextField("例如：加群, 广告", text: $settings.danmakuKeywordsText)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                Button {
                    resetDefaults()
                } label: {
                    Text("恢复默认")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.pressable)
            }
            .padding(18)
        }
        .scrollIndicators(.hidden)
    }

    private func resetDefaults() {
        settings.danmakuEnabled = true
        settings.danmakuOverlayEnabled = true
        settings.danmakuFontSize = 14
        settings.danmakuOpacity = 0.85
        settings.danmakuMaxCount = 6
        settings.danmakuKeywordsText = ""
        Haptic.success()
    }
}

// MARK: - 视频设置面板

/// 视频设置：画面显示、后台播放、自动画中画、自动重试、定时关闭。
struct VideoSettingsView: View {
    var onClose: (() -> Void)?
    @EnvironmentObject private var settings: AppSettings

    private let displayModes: [AppSettings.VideoDisplayMode] = [.fit, .stretch, .fill]
    private let sleepOptions: [(value: Int, title: String)] = [
        (0, "未开启"), (15, "15 分钟"), (30, "30 分钟"), (60, "60 分钟"), (90, "90 分钟"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PanelHeader(title: "视频设置", onClose: onClose)

                VStack(alignment: .leading, spacing: 8) {
                    Text("画面显示")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    HStack(spacing: 8) {
                        ForEach(displayModes) { mode in
                            ChoiceChip(title: mode.title, selected: settings.videoDisplayMode == mode) {
                                settings.videoDisplayMode = mode
                            }
                        }
                    }
                    Text("默认保持比例，拉伸铺满不裁切，放大裁切铺满")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                }

                Divider().overlay(Color.white.opacity(0.12))

                PanelToggleRow(
                    title: "后台播放",
                    subtitle: "退到后台继续播放声音",
                    isOn: $settings.keepPlayingInBackground
                )
                PanelToggleRow(
                    title: "切后台自动画中画",
                    subtitle: "退到后台或锁屏时自动进入画中画",
                    isOn: $settings.autoPiPInBackground
                )
                PanelToggleRow(
                    title: "离开直播间自动画中画",
                    subtitle: "返回时自动缩成悬浮小窗继续播放",
                    isOn: $settings.autoPiPOnLeaveRoom
                )
                PanelToggleRow(
                    title: "播放失败自动重试",
                    subtitle: "失败时自动重新解析可用地址",
                    isOn: $settings.autoRetry
                )

                Divider().overlay(Color.white.opacity(0.12))

                VStack(alignment: .leading, spacing: 8) {
                    Text("定时关闭播放")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 8)], spacing: 8) {
                        ForEach(sleepOptions, id: \.value) { option in
                            ChoiceChip(title: option.title, selected: settings.sleepMinutes == option.value) {
                                settings.sleepMinutes = option.value
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - 清晰度 / 线路面板

/// 清晰度与线路选择面板。线上面板与竖屏 sheet 复用。
struct QualityLinePanel: View {
    var onClose: (() -> Void)?
    let qualities: [HuyaQuality]
    let selectedQuality: HuyaQuality?
    let availableLineTypes: [String]
    let actualLineType: String?
    let manualLineType: String?
    let isLoading: Bool
    let onSelectQuality: (HuyaQuality) -> Void
    let onSelectLine: (String?) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PanelHeader(title: "清晰度与线路", onClose: onClose)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("清晰度")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        if isLoading {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        }
                        Spacer()
                    }
                    if qualities.isEmpty {
                        Text("正在检测可用画质…")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                            .padding(.vertical, 6)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 8)], spacing: 8) {
                            ForEach(qualities) { quality in
                                ChoiceChip(
                                    title: quality.name,
                                    selected: quality.bitRate == selectedQuality?.bitRate
                                ) {
                                    onSelectQuality(quality)
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("线路")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 8)], spacing: 8) {
                        ChoiceChip(title: "自动", selected: manualLineType == nil) {
                            onSelectLine(nil)
                        }
                        ForEach(availableLineTypes, id: \.self) { type in
                            ChoiceChip(title: "\(type) 线路", selected: manualLineType == type) {
                                onSelectLine(type)
                            }
                        }
                    }
                    if let actualLineType, !actualLineType.isEmpty {
                        Text(manualLineType == nil ? "当前自动选择：\(actualLineType) 线路" : "当前线路：\(actualLineType)")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    Text("切换后会重新验证播放地址，线路不可用时自动回退到其他线路")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            .padding(18)
        }
        .scrollIndicators(.hidden)
    }
}