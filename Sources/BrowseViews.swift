import SwiftUI

/// 某个游戏分区下的房间。支持滚动到底自动加载下一页。
struct AreaRoomsView: View {
    let area: HuyaArea
    @State private var rooms: [HuyaRoom] = []
    @State private var page = 1
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var errorMessage: String?

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        ScrollView {
            if isLoading && rooms.isEmpty {
                SkeletonRoomGrid()
                    .padding(.top, 10)
            } else {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(rooms) { room in
                        NavigationLink(value: room) {
                            RoomCardView(room: room)
                        }
                        .buttonStyle(.pressable)
                        .onAppear {
                            if room.id == rooms.last?.id {
                                Task { await loadMore() }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                if isLoadingMore {
                    ProgressView()
                        .padding(.vertical, 12)
                } else if !rooms.isEmpty && !hasMore {
                    Text("没有更多了")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 12)
                }
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(area.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: HuyaRoom.self) { room in
            RoomView(room: room)
        }
        .refreshable { await load() }
        .overlay {
            if let errorMessage, rooms.isEmpty {
                ErrorPlaceholder(message: errorMessage) { await load() }
            } else if !isLoading && rooms.isEmpty {
                ContentUnavailableView("暂无直播", systemImage: "tv.slash")
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await HuyaAPI.rooms(gameId: area.id, page: 1)
            rooms = result
            page = 1
            hasMore = !result.isEmpty
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = try await HuyaAPI.rooms(gameId: area.id, page: page + 1)
            if next.isEmpty {
                hasMore = false
                return
            }
            var seen = Set(rooms.map(\.roomId))
            rooms.append(contentsOf: next.filter { seen.insert($0.roomId).inserted })
            page += 1
        } catch {
            hasMore = false
        }
    }
}