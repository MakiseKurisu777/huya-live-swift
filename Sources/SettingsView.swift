import SwiftUI
import WebKit

/// 设置页。
struct SettingsView: View {
    @EnvironmentObject private var auth: HuyaAuth
    @State private var showLogin = false

    var body: some View {
        NavigationStack {
            List {
                Section("账号") {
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
                }

                Section("关于") {
                    LabeledContent("播放协议", value: "HLS")
                    LabeledContent("弹幕", value: "WebSocket")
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
            HuyaLoginWebView(
                onCookie: { cookies in auth.adopt(cookies: cookies) },
                onFinish: { dismiss() },
                isLoading: $isLoading
            )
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
        webView.allowsBackForwardNavigationGestures = true
        if let url = URL(string: "https://www.huya.com/") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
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

        private func readCookies() {
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                let relevant = cookies.filter { $0.domain.contains("huya.com") }
                guard !relevant.isEmpty else { return }
                let hasUid = relevant.contains { cookie in
                    cookie.name == "yyuid" && !cookie.value.isEmpty && cookie.value != "0"
                }
                guard hasUid else { return }
                self?.onCookie(relevant)
                DispatchQueue.main.async {
                    self?.onFinish()
                }
            }
        }
    }
}