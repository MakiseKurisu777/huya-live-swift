import SwiftUI

/// 某个游戏分区下的房间。
struct AreaRoomsView: View {
    let area: HuyaArea
    @State private var rooms: [HuyaRoom] = []
    @State private var isLoading = false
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
            rooms = try await HuyaAPI.rooms(gameId: area.id, page: 1)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 搜索。虎牙搜索只返回正在直播的房间。
struct SearchView: View {
    @State private var keyword = ""
    @State private var rooms: [HuyaRoom] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var hasSearched = false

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
                } else if !hasSearched {
                    ContentUnavailableView(
                        "搜索开播中的房间",
                        systemImage: "magnifyingglass",
                        description: Text("虎牙搜索只返回正在直播的结果")
                    )
                }
            }
        }
    }

    private func search() async {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSearching else { return }
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }
        do {
            rooms = try await HuyaAPI.search(keyword: text, page: 1)
            hasSearched = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
