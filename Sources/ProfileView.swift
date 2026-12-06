import AVKit
import SwiftUI

/// 主播主页。未开播时展示主播资料、公告、回放与相关推荐。
struct ProfileView: View {
    let detail: HuyaRoomDetail
    @EnvironmentObject private var store: LocalStore
    @State private var replayPlayer = AVPlayer()

    private var nick: String {
        let value = detail.profile?.nick ?? detail.room.nick
        return value.isEmpty ? "未知主播" : value
    }

    private var avatar: String {
        let value = detail.profile?.avatar ?? detail.room.avatar
        return value.isEmpty ? detail.room.avatar : value
    }

    private var roomId: String {
        let value = detail.profile?.roomId ?? detail.room.roomId
        return value.isEmpty ? detail.room.roomId : value
    }

    private var followProfile: HuyaProfile {
        detail.profile ?? HuyaProfile(
            uid: detail.presenterUid,
            nick: nick,
            avatar: avatar,
            roomId: roomId
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            if !detail.notice.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("主播公告")
                        .font(.headline)
                    Text(detail.notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if !detail.room.title.isEmpty {
                Text(detail.room.title)
                    .font(.subheadline)
            }

            replaySection
            recommendSection
        }
        .padding(16)
        .onDisappear {
            replayPlayer.pause()
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            AsyncImage(url: URL(string: avatar)) { phase in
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
            .frame(width: 64, height: 64)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text(nick)
                    .font(.headline)
                Text("房间号 \(roomId)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Label("未开播", systemImage: "moon.zzz")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button {
                store.toggleFollow(followProfile)
            } label: {
                Text(store.isFollowing(followProfile.uid) ? "已关注" : "关注")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        store.isFollowing(followProfile.uid) ? Color(.systemGray5) : Theme.accent,
                        in: Capsule()
                    )
                    .foregroundStyle(store.isFollowing(followProfile.uid) ? Color.primary : Color.white)
            }
        }
    }

    private var replaySection: some View {
        Group {
            if let replay = detail.replay, let url = URL(string: replay.url) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("最近回放")
                        .font(.headline)
                    PlayerContainer(player: replayPlayer)
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .task {
                            replayPlayer.replaceCurrentItem(with: AVPlayerItem(url: url))
                            replayPlayer.play()
                        }
                }
            } else {
                ContentUnavailableView("暂无回放", systemImage: "film")
            }
        }
    }

    private var recommendSection: some View {
        Group {
            if !detail.recommends.isEmpty {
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
            }
        }
    }
}
