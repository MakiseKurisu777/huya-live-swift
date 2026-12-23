import Foundation

/// 全局设置，持久化在 UserDefaults，并由播放器、弹幕与分区页真实读取。
@MainActor
final class AppSettings: ObservableObject {
    enum QualityStrategy: String, CaseIterable, Identifiable {
        case highest
        case second
        case last

        var id: String { rawValue }

        var title: String {
            switch self {
            case .highest: return "最高画质"
            case .second: return "次高画质"
            case .last: return "上次选择"
            }
        }
    }

    enum LinePreference: String, CaseIterable, Identifiable {
        case auto
        case AL
        case TX
        case HS

        var id: String { rawValue }

        var title: String {
            switch self {
            case .auto: return "自动"
            case .AL: return "阿里线路"
            case .TX: return "腾讯线路"
            case .HS: return "虎牙线路"
            }
        }

        /// 线路尝试顺序。实测 AL 与 TX 最稳定，HS 时好时坏。
        var order: [String] {
            switch self {
            case .auto, .AL: return ["AL", "TX", "HS"]
            case .TX: return ["TX", "AL", "HS"]
            case .HS: return ["HS", "AL", "TX"]
            }
        }
    }

    enum VideoDisplayMode: String, CaseIterable, Identifiable {
        case fit
        case fill
        case stretch

        var id: String { rawValue }

        var title: String {
            switch self {
            case .fit: return "默认"
            case .fill: return "放大"
            case .stretch: return "拉伸"
            }
        }
    }

    @Published var qualityStrategy: QualityStrategy = .highest
    @Published var linePreference: LinePreference = .auto
    @Published var autoRetry = true
    @Published var danmakuEnabled = true
    @Published var danmakuFontSize: Double = 14
    @Published var danmakuOpacity: Double = 0.85
    @Published var danmakuMaxCount: Int = 6
    /// 弹幕屏蔽词，逗号分隔。
    @Published var danmakuKeywordsText: String = ""
    @Published var lastQualityBitRate: Int = -1
    @Published var pinnedAreas: [HuyaArea] = []
    /// 是否已经初始化过「我的分区」，避免用户清空后又被默认填充。
    @Published var pinnedInitialized = false
    /// 画中画 / 后台播放相关。
    @Published var autoPiPInBackground = true
    @Published var autoPiPOnLeaveRoom = false
    @Published var keepPlayingInBackground = true
    @Published var videoDisplayMode: VideoDisplayMode = .fit
    /// 横向滚动弹幕浮层（与弹幕信息流分开的开关）。
    @Published var danmakuOverlayEnabled = true
    /// 定时关闭播放，0 表示未开启。
    @Published var sleepMinutes = 0

    private let store = UserDefaults.standard

    private enum Keys {
        static let qualityStrategy = "settings.qualityStrategy"
        static let linePreference = "settings.linePreference"
        static let autoRetry = "settings.autoRetry"
        static let danmakuEnabled = "settings.danmakuEnabled"
        static let danmakuFontSize = "settings.danmakuFontSize"
        static let danmakuOpacity = "settings.danmakuOpacity"
        static let danmakuMaxCount = "settings.danmakuMaxCount"
        static let danmakuKeywordsText = "settings.danmakuKeywordsText"
        static let lastQualityBitRate = "settings.lastQualityBitRate"
        static let pinnedAreas = "settings.pinnedAreas"
        static let pinnedInitialized = "settings.pinnedInitialized"
        static let autoPiPInBackground = "settings.autoPiPInBackground"
        static let autoPiPOnLeaveRoom = "settings.autoPiPOnLeaveRoom"
        static let keepPlayingInBackground = "settings.keepPlayingInBackground"
        static let videoDisplayMode = "settings.videoDisplayMode"
        static let danmakuOverlayEnabled = "settings.danmakuOverlayEnabled"
        static let sleepMinutes = "settings.sleepMinutes"
    }

    /// 供 SwiftUI 属性初始化器在非隔离上下文里构造，值由 restore 读取。
    nonisolated init() {}

    func restore() {
        if let raw = store.string(forKey: Keys.qualityStrategy),
           let value = QualityStrategy(rawValue: raw) {
            qualityStrategy = value
        }
        if let raw = store.string(forKey: Keys.linePreference),
           let value = LinePreference(rawValue: raw) {
            linePreference = value
        }
        if store.object(forKey: Keys.autoRetry) != nil {
            autoRetry = store.bool(forKey: Keys.autoRetry)
        }
        if store.object(forKey: Keys.danmakuEnabled) != nil {
            danmakuEnabled = store.bool(forKey: Keys.danmakuEnabled)
        }
        if store.object(forKey: Keys.danmakuFontSize) != nil {
            danmakuFontSize = store.double(forKey: Keys.danmakuFontSize)
        }
        if store.object(forKey: Keys.danmakuOpacity) != nil {
            danmakuOpacity = store.double(forKey: Keys.danmakuOpacity)
        }
        if store.object(forKey: Keys.danmakuMaxCount) != nil {
            danmakuMaxCount = store.integer(forKey: Keys.danmakuMaxCount)
        }
        lastQualityBitRate = store.integer(forKey: Keys.lastQualityBitRate)
        danmakuKeywordsText = store.string(forKey: Keys.danmakuKeywordsText) ?? ""
        if let data = store.data(forKey: Keys.pinnedAreas),
           let areas = try? JSONDecoder().decode([HuyaArea].self, from: data) {
            pinnedAreas = areas
        }
        pinnedInitialized = store.bool(forKey: Keys.pinnedInitialized)
        if store.object(forKey: Keys.autoPiPInBackground) != nil {
            autoPiPInBackground = store.bool(forKey: Keys.autoPiPInBackground)
        }
        if store.object(forKey: Keys.autoPiPOnLeaveRoom) != nil {
            autoPiPOnLeaveRoom = store.bool(forKey: Keys.autoPiPOnLeaveRoom)
        }
        if store.object(forKey: Keys.keepPlayingInBackground) != nil {
            keepPlayingInBackground = store.bool(forKey: Keys.keepPlayingInBackground)
        }
        if let raw = store.string(forKey: Keys.videoDisplayMode),
           let value = VideoDisplayMode(rawValue: raw) {
            videoDisplayMode = value
        }
        if store.object(forKey: Keys.danmakuOverlayEnabled) != nil {
            danmakuOverlayEnabled = store.bool(forKey: Keys.danmakuOverlayEnabled)
        }
        sleepMinutes = store.integer(forKey: Keys.sleepMinutes)
    }

    func save() {
        store.set(qualityStrategy.rawValue, forKey: Keys.qualityStrategy)
        store.set(linePreference.rawValue, forKey: Keys.linePreference)
        store.set(autoRetry, forKey: Keys.autoRetry)
        store.set(danmakuEnabled, forKey: Keys.danmakuEnabled)
        store.set(danmakuFontSize, forKey: Keys.danmakuFontSize)
        store.set(danmakuOpacity, forKey: Keys.danmakuOpacity)
        store.set(danmakuMaxCount, forKey: Keys.danmakuMaxCount)
        store.set(danmakuKeywordsText, forKey: Keys.danmakuKeywordsText)
        store.set(lastQualityBitRate, forKey: Keys.lastQualityBitRate)
        if let data = try? JSONEncoder().encode(pinnedAreas) {
            store.set(data, forKey: Keys.pinnedAreas)
        }
        store.set(pinnedInitialized, forKey: Keys.pinnedInitialized)
        store.set(autoPiPInBackground, forKey: Keys.autoPiPInBackground)
        store.set(autoPiPOnLeaveRoom, forKey: Keys.autoPiPOnLeaveRoom)
        store.set(keepPlayingInBackground, forKey: Keys.keepPlayingInBackground)
        store.set(videoDisplayMode.rawValue, forKey: Keys.videoDisplayMode)
        store.set(danmakuOverlayEnabled, forKey: Keys.danmakuOverlayEnabled)
        store.set(sleepMinutes, forKey: Keys.sleepMinutes)
    }

    /// 解析后的弹幕屏蔽词。
    var danmakuKeywords: [String] {
        danmakuKeywordsText
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// 按默认清晰度策略挑一个档位。
    func pickQuality(from qualities: [HuyaQuality]) -> HuyaQuality? {
        guard !qualities.isEmpty else { return nil }
        switch qualityStrategy {
        case .highest:
            return qualities.first
        case .second:
            return qualities.count > 1 ? qualities[1] : qualities[0]
        case .last:
            if let match = qualities.first(where: { $0.bitRate == lastQualityBitRate }) {
                return match
            }
            return qualities.first
        }
    }
}
