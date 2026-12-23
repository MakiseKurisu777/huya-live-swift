import SwiftUI

/// 首页：搜索框 + 分类标签 + 双列直播信息流。分类数据本地缓存，切回秒开；支持下拉刷新与分页加载。
struct HomeView: View {
    @State private var selectedCategory = "recommend"
    @State private var rooms: [HuyaRoom] = []
    @State private var cache: [String: [HuyaRoom]] = [:]
    @State private var pageMap: [String: Int] = [:]
    @State private var hasMoreMap: [String: Bool] = [:]
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var requestToken = 0

    private let chips: [(id: String, title: String)] = [
        ("recommend", "推荐"),
        ("1", "网游"),
        ("2", "单机"),
        ("8", "娱乐"),
        ("3", "手游"),
    ]

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 10) {
                    searchBar
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                    chipBar
                    content
                }
                .padding(.bottom, 16)
            }
            .background(Color(.systemBackground))
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: HuyaRoom.self) { room in
                RoomView(room: room)
            }
            .refreshable {
                await load(category: selectedCategory)
            }
            .task(id: selectedCategory) {
                await switchCategory(selectedCategory)
            }
        }
    }

    private var searchBar: some View {
        NavigationLink {
            SearchView()
        } label: {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.18))
                    Text("搜索主播、房间或游戏")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color(red: 1.0, green: 0.78, blue: 0.25).opacity(0.9), lineWidth: 1.5)
                )

                Image(systemName: "gamecontroller")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Image(systemName: "calendar.badge.clock")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Image(systemName: "plus.circle")
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
        .buttonStyle(.pressable)
    }

    private var chipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(chips, id: \.id) { chip in
                    let active = selectedCategory == chip.id
                    Button {
                        guard selectedCategory != chip.id else { return }
                        Haptic.selection()
                        selectedCategory = chip.id
                    } label: {
                        VStack(spacing: 5) {
                            Text(chip.title)
                                .font(.system(size: active ? 16 : 15, weight: active ? .bold : .medium))
                                .foregroundStyle(active ? Color.primary : Color.secondary)
                            Capsule()
                                .fill(active ? Theme.accent : Color.clear)
                                .frame(width: 22, height: 3)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && rooms.isEmpty {
            SkeletonRoomGrid()
                .padding(.top, 4)
        } else if let errorMessage, rooms.isEmpty {
            ErrorPlaceholder(message: errorMessage) {
                await load(category: selectedCategory)
            }
            .padding(.top, 36)
        } else if rooms.isEmpty {
            ContentUnavailableView(
                "暂无直播",
                systemImage: "tv.slash",
                description: Text("换个分区看看吧")
            )
            .padding(.top, 36)
        } else {
            if let errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("刷新失败：\(errorMessage)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("重试") {
                        Task { await load(category: selectedCategory) }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 14)
            }

            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(rooms) { room in
                    NavigationLink(value: room) {
                        RoomCardView(room: room)
                    }
                    .buttonStyle(.pressable)
                    .onAppear {
                        if room.id == rooms.last?.id {
                            Task { await loadMore(category: selectedCategory) }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)

            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        if isLoadingMore {
            ProgressView()
                .padding(.vertical, 12)
        } else if hasMoreMap[selectedCategory] == false {
            Text("没有更多了")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.vertical, 12)
        } else {
            Color.clear
                .frame(height: 12)
        }
    }

    private func switchCategory(_ category: String) async {
        errorMessage = nil
        if let cached = cache[category] {
            requestToken += 1
            isLoading = false
            rooms = cached
            if hasMoreMap[category] == nil {
                hasMoreMap[category] = true
            }
            return
        }
        rooms = []
        await load(category: category)
    }

    private func load(category: String) async {
        requestToken += 1
        let token = requestToken
        isLoading = true
        errorMessage = nil
        defer {
            if token == requestToken { isLoading = false }
        }
        let gameId: String? = category == "recommend" ? nil : category
        do {
            let result = try await HuyaAPI.rooms(gameId: gameId, page: 1)
            guard token == requestToken else { return }
            rooms = result
            cache[category] = result
            pageMap[category] = 1
            hasMoreMap[category] = !result.isEmpty
        } catch {
            guard token == requestToken else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore(category: String) async {
        guard category == selectedCategory,
              hasMoreMap[category] ?? true,
              !isLoading,
              !isLoadingMore,
              !rooms.isEmpty
        else {
            return
        }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let nextPage = (pageMap[category] ?? 1) + 1
        let gameId: String? = category == "recommend" ? nil : category
        do {
            let next = try await HuyaAPI.rooms(gameId: gameId, page: nextPage)
            guard category == selectedCategory else { return }
            if next.isEmpty {
                hasMoreMap[category] = false
                return
            }
            var seen = Set(rooms.map(\.roomId))
            let appended = next.filter { seen.insert($0.roomId).inserted }
            rooms.append(contentsOf: appended)
            cache[category] = rooms
            pageMap[category] = nextPage
            if appended.isEmpty {
                hasMoreMap[category] = false
            }
        } catch {
            hasMoreMap[category] = false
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
                        Haptic.light()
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
                        .buttonStyle(.pressable)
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
            RemoteImage(url: URL(string: area.pic), placeholderSymbol: "gamecontroller", maxPixel: 160)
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
                    .buttonStyle(.pressable)
                }
            }
        }
    }

    private func move(_ area: HuyaArea, by offset: Int) {
        guard let index = settings.pinnedAreas.firstIndex(of: area) else { return }
        let target = index + offset
        guard settings.pinnedAreas.indices.contains(target) else { return }
        settings.pinnedAreas.swapAt(index, target)
        Haptic.light()
    }

    private func remove(_ area: HuyaArea) {
        settings.pinnedAreas.removeAll { $0.id == area.id }
        Haptic.light()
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
        Haptic.selection()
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
            RemoteImage(url: URL(string: area.pic), placeholderSymbol: "gamecontroller", maxPixel: 200)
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
                    .buttonStyle(.pressable)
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