import SwiftUI

/// 全站推荐。
struct HomeView: View {
    @State private var rooms: [HuyaRoom] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 168), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(rooms) { room in
                        NavigationLink(value: room) {
                            RoomCardView(room: room)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .navigationTitle("推荐")
            .navigationDestination(for: HuyaRoom.self) { room in
                RoomView(room: room)
            }
            .refreshable { await load() }
            .overlay {
                if isLoading && rooms.isEmpty {
                    ProgressView()
                } else if let errorMessage, rooms.isEmpty {
                    ErrorPlaceholder(message: errorMessage) { await load() }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            rooms = try await HuyaAPI.rooms(gameId: nil, page: 1)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 顶级分区。
struct CategoryListView: View {
    @State private var categories: [HuyaCategory] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List(categories) { category in
                NavigationLink {
                    AreaListView(category: category)
                } label: {
                    HStack {
                        Text(category.name)
                        Spacer()
                        Text("\(category.areas.count)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("分区")
            .overlay {
                if isLoading && categories.isEmpty {
                    ProgressView()
                } else if let errorMessage, categories.isEmpty {
                    ErrorPlaceholder(message: errorMessage) { await load() }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        var result: [HuyaCategory] = []
        for category in HuyaAPI.topCategories {
            var item = category
            item.areas = (try? await HuyaAPI.areas(bussType: category.id)) ?? []
            result.append(item)
        }
        if result.allSatisfy({ $0.areas.isEmpty }) {
            errorMessage = "分区列表获取失败"
        }
        categories = result
    }
}

/// 某个顶级分区下的游戏。
struct AreaListView: View {
    let category: HuyaCategory
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(category.areas) { area in
                    NavigationLink {
                        AreaRoomsView(area: area)
                    } label: {
                        VStack(spacing: 6) {
                            AsyncImage(url: URL(string: area.pic)) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().aspectRatio(contentMode: .fill)
                                default:
                                    Rectangle().fill(.quaternary)
                                }
                            }
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                            Text(area.name)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if category.areas.isEmpty {
                ContentUnavailableView("暂无分区", systemImage: "square.grid.2x2")
            }
        }
    }
}