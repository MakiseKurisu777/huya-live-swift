import AVKit
import SwiftUI

/// 主播主页。未开播时展示主播资料与最近回放。
struct ProfileView: View {
    let detail: HuyaRoomDetail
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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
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
            }

            if !detail.room.title.isEmpty {
                Text(detail.room.title)
                    .font(.subheadline)
            }

            if let replay = detail.replay, let url = URL(string: replay.url) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("最近回放")
                        .font(.headline)
                    VideoPlayer(player: replayPlayer)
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
        .padding(16)
        .onDisappear {
            replayPlayer.pause()
        }
    }
}
