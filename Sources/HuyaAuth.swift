import Foundation
import WebKit

/// 虎牙登录态管理。
///
/// 虎牙没有可直接复用的开放登录协议，这里采用网页登录：用户在内置 WebView 里
/// 完成登录后读取 UDB 体系的关键 Cookie 并持久化，用于关注、发送弹幕与会员清晰度。
/// 未登录时使用匿名观众身份，不影响观看。
@MainActor
final class HuyaAuth: ObservableObject {
    @Published private(set) var cookie: String = ""
    @Published private(set) var nickname: String = ""
    @Published private(set) var uid: Int64 = 0
    @Published private(set) var anonymousUid: Int64 = 0

    private let store = UserDefaults.standard
    private let cookieKey = "huya.cookie"
    private let uidKey = "huya.uid"
    private let nickKey = "huya.nickname"

    /// 供 SwiftUI 属性初始化器在非隔离上下文里构造，登录态由 restore 读取。
    nonisolated init() {}

    var isLoggedIn: Bool { !cookie.isEmpty && uid > 0 }

    /// 播放地址签名使用的观众身份：优先真实账号，否则匿名身份。
    var viewerUid: Int64 {
        if uid > 0 { return uid }
        return anonymousUid
    }

    /// 从本地恢复登录态。
    func restore() {
        cookie = store.string(forKey: cookieKey) ?? ""
        uid = Int64(store.string(forKey: uidKey) ?? "") ?? 0
        nickname = store.string(forKey: nickKey) ?? ""
    }

    /// 取得匿名观众身份。失败时保持为 0，签名会回退到本地兜底 uid。
    func ensureAnonymousIdentity() async {
        if anonymousUid > 0 { return }
        if let value = try? await HuyaAPI.anonymousUid(), value > 0 {
            anonymousUid = value
        }
    }

    /// 从 WebView 的 Cookie 存储里提取登录态。
    ///
    /// 虎牙前端脚本实际读取的字段是 `yyuid` / `udb_uid`（用户 id）与 `nick` / `username`（昵称）。
    func adopt(cookies: [HTTPCookie]) {
        let relevant = cookies.filter { $0.domain.contains("huya.com") }
        guard !relevant.isEmpty else { return }

        func firstValue(_ names: [String]) -> String {
            for name in names {
                if let cookie = relevant.first(where: { $0.name == name }),
                   !cookie.value.isEmpty,
                   cookie.value != "0" {
                    return cookie.value
                }
            }
            return ""
        }

        let header = relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        let uidValue = firstValue(["yyuid", "udb_uid"])
        let nickValue = firstValue(["nick", "username", "udb_n"])

        cookie = header
        uid = Int64(uidValue) ?? 0
        nickname = nickValue.removingPercentEncoding ?? nickValue
        store.set(cookie, forKey: cookieKey)
        store.set(String(uid), forKey: uidKey)
        store.set(nickname, forKey: nickKey)
    }

    func signOut() {
        cookie = ""
        uid = 0
        nickname = ""
        store.removeObject(forKey: cookieKey)
        store.removeObject(forKey: uidKey)
        store.removeObject(forKey: nickKey)
    }
}
