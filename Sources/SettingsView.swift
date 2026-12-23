import SwiftUI
import WebKit

/// 设置页。
struct SettingsView: View {
    @EnvironmentObject private var auth: HuyaAuth
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: LocalStore
    @State private var showLogin = false
    @State private var cacheCleared = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if auth.isLoggedIn {
                        LabeledContent("昵称", value: auth.nickname.isEmpty ? "已登录" : auth.nickname)
                        LabeledContent("UID", value: "\(auth.uid)")
                        Button("退出登录", role: .destructive) {
                            auth.signOut()
                        }
                    } else {
                        Button {
                            showLogin = true
                        } label: {
                            HStack {
                                Text("登录虎牙账号")
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                } header: {
                    Text("账号")
                } footer: {
                    if auth.isLoggedIn && !auth.hasSendSession && !auth.cookie.isEmpty {
                        Text("当前登录状态缺少弹幕令牌（udb_biztoken），可能无法发弹幕。退出后重新登录即可恢复。")
                    } else {
                        Text("登录通过虎牙官方网页完成，账号信息只保存在本机。")
                    }
                }

                Section("播放") {
                    Picker("默认清晰度", selection: $settings.qualityStrategy) {
                        ForEach(AppSettings.QualityStrategy.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Picker("优先线路", selection: $settings.linePreference) {
                        ForEach(AppSettings.LinePreference.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Picker("画面显示", selection: $settings.videoDisplayMode) {
                        ForEach(AppSettings.VideoDisplayMode.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Toggle("播放失败自动重试", isOn: $settings.autoRetry)
                    Toggle("后台播放", isOn: $settings.keepPlayingInBackground)
                    Toggle("切后台自动画中画", isOn: $settings.autoPiPInBackground)
                    Toggle("离开直播间自动画中画", isOn: $settings.autoPiPOnLeaveRoom)
                    Picker("定时关闭播放", selection: $settings.sleepMinutes) {
                        Text("未开启").tag(0)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("60 分钟").tag(60)
                        Text("90 分钟").tag(90)
                    }
                }

                Section("弹幕") {
                    Toggle("默认显示弹幕", isOn: $settings.danmakuEnabled)
                    Toggle("滚动弹幕浮层", isOn: $settings.danmakuOverlayEnabled)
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

                Section("通用") {
                    Button("清除封面与网络缓存") {
                        URLCache.shared.removeAllCachedResponses()
                        RemoteImageCache.shared.removeAll()
                        Haptic.success()
                        cacheCleared = true
                    }
                    Button("清空观看历史") {
                        store.clearHistory()
                    }
                    Button("清空搜索历史") {
                        store.clearKeywords()
                    }
                    if cacheCleared {
                        Text("缓存已清除")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("版本", value: version)
                }
            }
            .navigationTitle("设置")
            .sheet(isPresented: $showLogin) {
                LoginView()
            }
        }
    }
}

/// 虎牙网页登录。
struct LoginView: View {
    @EnvironmentObject private var auth: HuyaAuth
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("在下方页面点击「登录」并完成验证，登录成功后会自动关闭。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground))

                HuyaLoginWebView(
                    onCookie: { cookies in auth.adopt(cookies: cookies) },
                    onFinish: { dismiss() },
                    isLoading: $isLoading
                )
            }
            .navigationTitle("登录虎牙")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .overlay {
                if isLoading {
                    ProgressView()
                }
            }
        }
    }
}

/// 承载虎牙登录页的 WebView。检测到登录态 Cookie 后回调。
struct HuyaLoginWebView: UIViewRepresentable {
    let onCookie: ([HTTPCookie]) -> Void
    let onFinish: () -> Void
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(onCookie: onCookie, onFinish: onFinish, isLoading: $isLoading)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        // 虎牙移动端页面里没有任何登录入口，必须用桌面 UA 才会渲染出「登录」按钮。
        webView.customUserAgent = HuyaAPI.desktopUserAgent
        if let url = URL(string: "https://www.huya.com/") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let onCookie: ([HTTPCookie]) -> Void
        private let onFinish: () -> Void
        private let isLoading: Binding<Bool>

        init(
            onCookie: @escaping ([HTTPCookie]) -> Void,
            onFinish: @escaping () -> Void,
            isLoading: Binding<Bool>
        ) {
            self.onCookie = onCookie
            self.onFinish = onFinish
            self.isLoading = isLoading
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading.wrappedValue = false
            readCookies()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading.wrappedValue = false
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            isLoading.wrappedValue = false
        }

        /// 登录流程如果尝试开新窗口，就在当前 WebView 里继续，避免被系统丢弃。
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        private func readCookies() {
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                let relevant = cookies.filter { $0.domain.contains("huya.com") }
                guard !relevant.isEmpty else { return }
                let hasIdentity = relevant.contains { cookie in
                    guard cookie.name == "yyuid" || cookie.name == "udb_uid" else { return false }
                    return !cookie.value.isEmpty && cookie.value != "0"
                }
                guard hasIdentity else { return }
                self?.onCookie(relevant)
                DispatchQueue.main.async {
                    self?.onFinish()
                }
            }
        }
    }
}
