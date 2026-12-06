import SwiftUI

/// 全站推荐。支持下拉刷新与滚动到底自动加载下一页。
struct HomeView: View {
    @State private var rooms: [HuyaRoom] = []
    @State private var page = 1
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasMore = true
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
                        .onAppear {
                            if room.id == rooms.last?.id {
                                Task { await loadMore() }
                            }
                        }
                    }

                    if isLoadingMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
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
            let result = try await HuyaAPI.rooms(gameId: nil, page: 1)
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
            let next = try await HuyaAPI.rooms(gameId: nil, page: page + 1)
            if next.isEmpty {
                hasMore = false
                return
            }
            var seen = Set(rooms.map(\.roomId))
            let appended = next.filter { seen.insert($0.roomId).inserted }
            rooms.append(contentsOf: appended)
            page += 1
        } catch {
            hasMore = false
        }
    }
}

/// 分区主页：上半部分是可自定义的「我的分区」，下半部分是四个业务线入口。
struct CategoryListView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var categories: [HuyaCategory] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isEditing = false
    @State private var showPicker = false

    private let areaColumns = [GridItem(.adaptive(minimum: 96), spacing: 12)]
    private let cardColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    myAreasSection
                    categorySection
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("分区")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isEditing ? "完成" : "编辑") {
                        isEditing.toggle()
                    }
                }
            }
            .refreshable { await load() }
            .overlay {
                if isLoading && categories.isEmpty {
                    ProgressView()
                } else if let errorMessage, categories.isEmpty {
                    ErrorPlaceholder(message: errorMessage) { await load() }
                }
            }
            .task { await load() }
            .sheet(isPresented: $showPicker) {
                AreaPickerView(categories: categories)
                    .environmentObject(settings)
            }
        }
    }

    private var myAreasSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("我的分区")
                    .font(.headline)
                Spacer()
                if isEditing {
                    Button {
                        showPicker = true
                    } label: {
                        Label("添加", systemImage: "plus.circle")
                            .font(.subheadline)
                    }
                }
            }

            if settings.pinnedAreas.isEmpty {
                Text("还没有常用分区。点右上角「编辑」后添加。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if isEditing {
                VStack(spacing: 8) {
                    ForEach(settings.pinnedAreas) { area in
                        editingRow(area)
                    }
                }
            } else {
                LazyVGrid(columns: areaColumns, spacing: 14) {
                    ForEach(settings.pinnedAreas) { area in
                        NavigationLink {
                            AreaRoomsView(area: area)
                        } label: {
                            AreaTileView(area: area)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func editingRow(_ area: HuyaArea) -> some View {
        let index = settings.pinnedAreas.firstIndex(of: area) ?? 0
        let isFirst = index == 0
        let isLast = index == settings.pinnedAreas.count - 1
        return HStack(spacing: 12) {
            AsyncImage(url: URL(string: area.pic)) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    Image(systemName: "gamecontroller")
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(area.name)
                .font(.subheadline)

            Spacer(minLength: 0)

            Button {
                move(area, by: -1)
            } label: {
                Image(systemName: "arrow.up")
            }
            .disabled(isFirst)

            Button {
                move(area, by: 1)
            } label: {
                Image(systemName: "arrow.down")
            }
            .disabled(isLast)

            Button(role: .destructive) {
                remove(area)
            } label: {
                Image(systemName: "trash")
            }
        }
        .padding(12)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("全部分区")
                .font(.headline)
            LazyVGrid(columns: cardColumns, spacing: 12) {
                ForEach(categories) { category in
                    NavigationLink {
                        AreaListView(category: category)
                    } label: {
                        CategoryCardView(category: category)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func move(_ area: HuyaArea, by offset: Int) {
        guard let index = settings.pinnedAreas.firstIndex(of: area) else { return }
        let target = index + offset
        guard settings.pinnedAreas.indices.contains(target) else { return }
        settings.pinnedAreas.swapAt(index, target)
    }

    private func remove(_ area: HuyaArea) {
        settings.pinnedAreas.removeAll { $0.id == area.id }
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

        // 首次进入时用网游分区的前 8 个作为默认常用分区，之后完全由用户维护。
        if !settings.pinnedInitialized, let first = result.first, !first.areas.isEmpty {
            settings.pinnedAreas = Array(first.areas.prefix(8))
            settings.pinnedInitialized = true
        }
    }
}

/// 从全部分区里挑选要放进「我的分区」的条目。
struct AreaPickerView: View {
    let categories: [HuyaCategory]
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var keyword = ""

    private var filtered: [HuyaCategory] {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return categories }
        return categories.compactMap { category in
            let areas = category.areas.filter { $0.name.localizedCaseInsensitiveContains(text) }
            guard !areas.isEmpty else { return nil }
            return HuyaCategory(id: category.id, name: category.name, areas: areas)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(filtered) { category in
                    Section(category.name) {
                        ForEach(category.areas) { area in
                            Button {
                                toggle(area)
                            } label: {
                                HStack {
                                    Text(area.name)
                                    Spacer()
                                    if settings.pinnedAreas.contains(where: { $0.id == area.id }) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .navigationTitle("添加分区")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $keyword, prompt: "筛选分区")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func toggle(_ area: HuyaArea) {
        if let index = settings.pinnedAreas.firstIndex(where: { $0.id == area.id }) {
            settings.pinnedAreas.remove(at: index)
        } else {
            settings.pinnedAreas.append(area)
        }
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

/// 分区图标瓦片。
struct AreaTileView: View {
    let area: HuyaArea

    var body: some View {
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
            .frame(width: 64, height: 64)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            Text(area.name)
                .font(.footnote)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }
}

/// 某个顶级分区下的游戏。
struct AreaListView: View {
    let category: HuyaCategory
    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(category.areas) { area in
                    NavigationLink {
                        AreaRoomsView(area: area)
                    } label: {
                        AreaTileView(area: area)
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
