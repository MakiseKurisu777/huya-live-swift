import Combine
import SwiftUI
import UIKit
import ImageIO

enum Theme {
    /// 唯一的强调色，与应用图标一致。
    static let accent = Color(red: 1.0, green: 0.42, blue: 0.17)
    /// 视频区域的深色背景。
    static let playerBackground = Color.black
    /// 侧边面板的深色底。
    static let panelBackground = Color(red: 0.07, green: 0.07, blue: 0.085)
}

/// 轻量触感反馈。所有点击类操作统一走这里，避免各页面反馈不一致。
enum Haptic {
    @MainActor static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @MainActor static func medium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    @MainActor static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    @MainActor static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    @MainActor static func error() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}

/// 按压弹簧反馈：所有可点击卡片与按钮统一使用。
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    var opacity: CGFloat = 0.86

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? opacity : 1)
            .animation(.spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
}

/// 统一的 Toast 提示中心。
@MainActor
final class ToastCenter: ObservableObject {
    enum Style {
        case info
        case success
        case error

        var iconColor: Color {
            switch self {
            case .info: return .white
            case .success: return Color(red: 0.35, green: 0.95, blue: 0.55)
            case .error: return Color(red: 1.0, green: 0.45, blue: 0.4)
            }
        }
    }

    struct Item: Identifiable {
        let id = UUID()
        let text: String
        let icon: String
        let style: Style
    }

    @Published private(set) var current: Item?
    private var dismissTask: Task<Void, Never>?

    /// 供 SwiftUI 属性初始化器在非隔离上下文里构造。
    nonisolated init() {}

    func show(_ text: String, icon: String = "info.circle.fill", style: Style = .info) {
        let item = Item(text: text, icon: icon, style: style)
        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
            current = item
        }
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            if self?.current?.id == item.id {
                withAnimation(.easeOut(duration: 0.25)) {
                    self?.current = nil
                }
            }
        }
    }
}

/// 全局 Toast 浮层：挂在根视图上，位于导航栏/标签栏之上。
struct ToastOverlay: View {
    @EnvironmentObject private var toast: ToastCenter

    var body: some View {
        VStack {
            if let item = toast.current {
                HStack(spacing: 8) {
                    Image(systemName: item.icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(item.style.iconColor)
                    Text(item.text)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.black.opacity(0.86), in: Capsule())
                .shadow(color: .black.opacity(0.25), radius: 10, x: 0, y: 4)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(item.id)
            }
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 远程图片（缓存 + 下采样）

/// 内存图片缓存。避免列表滚动、卡片复用、弹幕/推荐切换时反复下载解码。
final class RemoteImageCache: @unchecked Sendable {
    static let shared = RemoteImageCache()

    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 320
        cache.totalCostLimit = 80 * 1024 * 1024
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, for key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}

enum RemoteImageLoader {
    static func load(url: URL, maxPixel: CGFloat) async -> UIImage? {
        let key = "\(url.absoluteString)|\(Int(maxPixel))"
        if let hit = RemoteImageCache.shared.image(for: key) {
            return hit
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(HuyaAPI.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.huya.com/", forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty
        else {
            return nil
        }
        let target = maxPixel
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            RemoteImageLoader.downsample(data: data, maxPixel: target)
        }.value
        if let image {
            RemoteImageCache.shared.insert(image, for: key)
        }
        return image
    }

    /// 用 ImageIO 直接解码到目标尺寸，避免整张大图驻留内存。
    nonisolated static func downsample(data: Data, maxPixel: CGFloat) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            return UIImage(data: data)
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        return UIImage(data: data)
    }
}

/// 带内存缓存与下采样的远程图片视图。
struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var placeholderSymbol: String = "photo"
    var maxPixel: CGFloat = 900

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(Color(.tertiarySystemFill))
                        .overlay {
                            Image(systemName: failed ? "photo" : placeholderSymbol)
                                .font(.title3)
                                .foregroundStyle(.tertiary)
                        }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .task(id: url) {
            await load()
        }
    }

    private func load() async {
        guard let url else {
            failed = true
            return
        }
        if let cached = RemoteImageCache.shared.image(for: "\(url.absoluteString)|\(Int(maxPixel))") {
            image = cached
            failed = false
            return
        }
        let loaded = await RemoteImageLoader.load(url: url, maxPixel: maxPixel)
        guard !Task.isCancelled else { return }
        image = loaded
        failed = loaded == nil
    }
}

// MARK: - 骨架屏

struct SkeletonBlock: View {
    var cornerRadius: CGFloat = 8

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(.tertiarySystemFill))
            .modifier(SkeletonPulse())
    }
}

private struct SkeletonPulse: ViewModifier {
    @State private var pulsing = false

    func body(content: Content) -> some View {
        content
            .opacity(pulsing ? 0.45 : 0.9)
            .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: pulsing)
            .onAppear { pulsing = true }
    }
}

/// 房间网格的骨架占位。
struct SkeletonRoomGrid: View {
    var count = 6
    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBlock(cornerRadius: 12)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    SkeletonBlock(cornerRadius: 4)
                        .frame(height: 14)
                    SkeletonBlock(cornerRadius: 4)
                        .frame(width: 90, height: 10)
                }
            }
        }
        .padding(.horizontal, 12)
    }
}

// MARK: - 通用小组件

/// 选择胶囊按钮：清晰度、线路、定时等面板里的可选项统一用它。
struct ChoiceChip: View {
    let title: String
    let selected: Bool
    var accent: Color = Theme.accent
    let action: () -> Void

    var body: some View {
        Button {
            Haptic.selection()
            action()
        } label: {
            Text(title)
                .font(.footnote.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.82))
                .lineLimit(1)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(
                    selected ? accent.opacity(0.9) : Color.white.opacity(0.09),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(selected ? accent : Color.white.opacity(0.12), lineWidth: 1)
                )
        }
        .buttonStyle(.pressable)
    }
}

/// 面板标题栏：标题 + 关闭按钮。
struct PanelHeader: View {
    let title: String
    var onClose: (() -> Void)?

    var body: some View {
        HStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
            Spacer()
            if let onClose {
                Button {
                    Haptic.light()
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.1), in: Circle())
                }
                .buttonStyle(.pressable)
            }
        }
    }
}

/// 深色面板里的一行开关。
struct PanelToggleRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(Theme.accent)
                .onChange(of: isOn) { _, _ in Haptic.selection() }
        }
    }
}