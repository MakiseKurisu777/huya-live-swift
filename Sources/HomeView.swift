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

/// 顶级分区。四个业务线用卡片网格呈现，避免大片空白。
struct CategoryListView: View {
    @State private var categories: [HuyaCategory] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(categories) { category in
                        NavigationLink {
                            AreaListView(category: category)
                        } label: {
                            CategoryCardView(category: category)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("分区")
            .refreshable { await load() }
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

/// 顶级分区卡片：图标 + 名称 + 分区数量。
struct CategoryCardView: View {
    let category: HuyaCategory

    private var symbol: String {
        switch category.id {
        case "1": return "gamecontroller.fill"
        case "2": return "desktopcomputer"
        case "8": return "sparkles"
        case "3": return "iphone"
        default: return "square.grid.2x2.fill"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44)
                .background(
                    Theme.accent.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(category.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("\(category.areas.count) 个分区")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }
}

/// 某个顶级分区下的游戏。
struct AreaListView: View {
    let category: HuyaCategory
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(category.areas) { area in
                    NavigationLink {
                        AreaRoomsView(area: area)
                    } label: {
                        VStack(spacing: 8) {
                            AsyncImage(url: URL(string: area.pic)) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().aspectRatio(contentMode: .fill)
                                default:
                                    Image(systemName: "gamecontroller")
                                        .font(.title3)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .frame(width: 72, height: 72)
                            .background(Color(.secondarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                            Text(area.name)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if category.areas.isEmpty {
                ContentUnavailableView("暂无分区", systemImage: "square.grid.2x2")
            }
        }
    }
}
