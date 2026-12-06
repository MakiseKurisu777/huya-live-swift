import Foundation

/// 本地记录：关注、收藏、观看历史、搜索历史。全部持久化在 UserDefaults。
///
/// 虎牙的关注与收藏接口没有可验证的协议，这里先做本地记录，不与账号同步。
@MainActor
final class LocalStore: ObservableObject {
    @Published private(set) var follows: [HuyaProfile] = []
    @Published private(set) var favorites: [HuyaRoom] = []
    @Published private(set) var history: [HuyaRoom] = []
    @Published private(set) var keywords: [String] = []

    private let store = UserDefaults.standard

    private enum Keys {
        static let follows = "local.follows"
        static let favorites = "local.favorites"
        static let history = "local.history"
        static let keywords = "local.keywords"
    }

    /// 供 SwiftUI 属性初始化器在非隔离上下文里构造。
    nonisolated init() {}

    func restore() {
        follows = decode([HuyaProfile].self, key: Keys.follows) ?? []
        favorites = decode([HuyaRoom].self, key: Keys.favorites) ?? []
        history = decode([HuyaRoom].self, key: Keys.history) ?? []
        keywords = store.stringArray(forKey: Keys.keywords) ?? []
    }

    private func decode<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = store.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func persist<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            store.set(data, forKey: key)
        }
    }

    func isFollowing(_ uid: Int64) -> Bool {
        follows.contains { $0.uid == uid }
    }

    func toggleFollow(_ profile: HuyaProfile) {
        if let index = follows.firstIndex(where: { $0.uid == profile.uid }) {
            follows.remove(at: index)
        } else {
            follows.insert(profile, at: 0)
        }
        persist(follows, key: Keys.follows)
    }

    func isFavorite(_ roomId: String) -> Bool {
        favorites.contains { $0.roomId == roomId }
    }

    func toggleFavorite(_ room: HuyaRoom) {
        if let index = favorites.firstIndex(where: { $0.roomId == room.roomId }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(room, at: 0)
        }
        persist(favorites, key: Keys.favorites)
    }

    func recordHistory(_ room: HuyaRoom) {
        history.removeAll { $0.roomId == room.roomId }
        history.insert(room, at: 0)
        if history.count > 100 {
            history = Array(history.prefix(100))
        }
        persist(history, key: Keys.history)
    }

    func addKeyword(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        keywords.removeAll { $0 == trimmed }
        keywords.insert(trimmed, at: 0)
        if keywords.count > 20 {
            keywords = Array(keywords.prefix(20))
        }
        store.set(keywords, forKey: Keys.keywords)
    }

    func clearFollows() {
        follows = []
        persist(follows, key: Keys.follows)
    }

    func clearFavorites() {
        favorites = []
        persist(favorites, key: Keys.favorites)
    }

    func clearHistory() {
        history = []
        persist(history, key: Keys.history)
    }

    func clearKeywords() {
        keywords = []
        store.set(keywords, forKey: Keys.keywords)
    }
}
