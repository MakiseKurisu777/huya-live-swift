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

    private let columns = [GridItem(.adaptive(minimum: 168), spacing: 12)]

    var body: some View {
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
        .navigationTitle(area.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: HuyaRoom.self) { room in
            RoomView(room: room)
        }
        .refreshable { await load() }
        .overlay {
            if isLoading && rooms.isEmpty {
                ProgressView()
            } else if let errorMessage, rooms.isEmpty {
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

/// 搜索。虎牙搜索只返回正在直播的房间；没开播的主播会显示头像并可进入主播主页。
struct SearchView: View {
    @EnvironmentObject private var store: LocalStore
    @State private var keyword = ""
    @State private var rooms: [HuyaRoom] = []
    @State private var page = 1
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    @State private var hasSearched = false

    private let columns = [GridItem(.adaptive(minimum: 168), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !hasSearched, !store.keywords.isEmpty {
                        historySection
                    }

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
            }
            .navigationTitle("搜索")
            .navigationDestination(for: HuyaRoom.self) { room in
                RoomView(room: room)
            }
            // 搜索栏固定显示在导航栏，不再需要上划才出现。
            .searchable(
                text: $keyword,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索主播或房间"
            )
            .onSubmit(of: .search) {
                Task { await search() }
            }
            .task(id: keyword) {
                // 输入停顿后自动搜索，不依赖键盘的搜索键。
                let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    rooms = []
                    hasSearched = false
                    errorMessage = nil
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                await search()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("搜索") {
                        Task { await search() }
                    }
                    .disabled(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .overlay {
                if isSearching {
                    ProgressView()
                } else if let errorMessage {
                    ErrorPlaceholder(message: errorMessage) { await search() }
                } else if hasSearched && rooms.isEmpty {
                    ContentUnavailableView.search(text: keyword)
                } else if !hasSearched && store.keywords.isEmpty {
                    ContentUnavailableView(
                        "搜索开播中的房间",
                        systemImage: "magnifyingglass",
                        description: Text("虎牙搜索只返回正在直播的结果")
                    )
                }
            }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("搜索历史")
                    .font(.headline)
                Spacer()
                Button("清空") {
                    store.clearKeywords()
                }
                .font(.caption)
            }

            ForEach(store.keywords, id: \.self) { word in
                Button {
                    keyword = word
                    Task { await search() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(word)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func search() async {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSearching else { return }
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }
        do {
            let result = try await HuyaAPI.search(keyword: text, page: 1)
            rooms = result
            page = 1
            hasMore = !result.isEmpty
            hasSearched = true
            store.addKeyword(text)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasMore, !isSearching, !isLoadingMore, !text.isEmpty else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = try await HuyaAPI.search(keyword: text, page: page + 1)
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
