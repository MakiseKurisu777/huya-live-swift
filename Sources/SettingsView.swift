import SwiftUI
import WebKit

/// 设置页。
struct SettingsView: View {
    @EnvironmentObject private var auth: HuyaAuth
    @State private var showLogin = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if auth.isLoggedIn {
                        LabeledContent(
                            "虎牙账号",
                            value: auth.nickname.isEmpty ? "已登录" : auth.nickname
                        )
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
                    Text("登录通过虎牙官方网页完成，账号信息只保存在本机。")
                }

                Section {
                    LabeledContent("播放线路", value: "虎牙官方直播流")
                    LabeledContent("弹幕", value: "实时弹幕")
                    LabeledContent("版本", value: version)
                } header: {
                    Text("关于")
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
