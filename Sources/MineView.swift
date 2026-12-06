import SwiftUI

/// 我的：关注、收藏、观看历史（本地记录）。
struct MineView: View {
    @EnvironmentObject private var store: LocalStore

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.follows.isEmpty {
                        Text("还没有关注的主播")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.follows, id: \.uid) { profile in
                            NavigationLink {
                                RoomView(room: room(from: profile))
                            } label: {
                                HStack(spacing: 12) {
                                    AsyncImage(url: URL(string: profile.avatar)) { phase in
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
                                    .frame(width: 40, height: 40)
                                    .clipShape(Circle())

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(profile.nick)
                                            .font(.subheadline)
                                        Text("房间号 \(profile.roomId)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    sectionHeader("我的关注", hasItems: !store.follows.isEmpty) {
                        store.clearFollows()
                    }
                } footer: {
                    Text("关注与收藏为本地记录，暂不与虎牙账号同步。")
                }

                Section {
                    if store.favorites.isEmpty {
                        Text("还没有收藏的直播间")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.favorites) { room in
                            NavigationLink {
                                RoomView(room: room)
                            } label: {
                                RoomRowView(room: room)
                            }
                        }
                    }
                } header: {
                    sectionHeader("我的收藏", hasItems: !store.favorites.isEmpty) {
                        store.clearFavorites()
                    }
                }

                Section {
                    if store.history.isEmpty {
                        Text("还没有观看记录")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.history) { room in
                            NavigationLink {
                                RoomView(room: room)
                            } label: {
                                RoomRowView(room: room)
                            }
                        }
                    }
                } header: {
                    sectionHeader("观看历史", hasItems: !store.history.isEmpty) {
                        store.clearHistory()
                    }
                }
            }
            .navigationTitle("我的")
        }
    }

    private func sectionHeader(
        _ title: String,
        hasItems: Bool,
        clear: @escaping () -> Void
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            if hasItems {
                Button("清空", action: clear)
                    .font(.caption)
                    .textCase(nil)
            }
        }
    }

    private func room(from profile: HuyaProfile) -> HuyaRoom {
        HuyaRoom(
            roomId: profile.roomId,
            title: "",
            nick: profile.nick,
            avatar: profile.avatar,
            cover: "",
            areaName: "",
            popularity: "",
            isPaid: false
        )
    }
}

/// 列表里的紧凑房间行：封面 + 标题 + 主播。
struct RoomRowView: View {
    let room: HuyaRoom

    private var imageURL: URL? {
        let raw = room.cover.isEmpty ? room.avatar : room.cover
        return raw.isEmpty ? nil : URL(string: raw)
    }

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: imageURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    Rectangle()
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: "photo")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                }
            }
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(room.title.isEmpty ? room.nick : room.title)
                    .font(.subheadline)
                    .lineLimit(1)
                Text(room.nick)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}
