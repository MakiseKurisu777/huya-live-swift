import SwiftUI

/// 搜索页：自动聚焦、450ms 防抖、搜索历史、结果计数与分页加载。
struct SearchView: View {
    @EnvironmentObject private var store: LocalStore
    @Environment(\.dismiss) private var dismiss

    @State private var keyword = ""
    @State private var rooms: [HuyaRoom] = []
    @State private var page = 1
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    @State private var hasSearched = false
    @State private var searchToken = 0
    @State private var submitNonce = 0
    @State private var immediateSearch = false
    @State private var recordNext = false
    @FocusState private var focused: Bool

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider().opacity(0.35)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasSearched {
                        historyOrPrompt
                    } else {
                        resultsArea
                    }
                }
                .padding(.vertical, 10)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color(.systemBackground))
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task(id: "\(keyword)#\(submitNonce)") {
            let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                searchToken += 1
                rooms = []
                page = 1
                hasMore = true
                hasSearched = false
                errorMessage = nil
                isSearching = false
                isLoadingMore = false
                recordNext = false
                immediateSearch = false
                return
            }
            let shouldRecord = recordNext || immediateSearch
            recordNext = false
            let immediate = immediateSearch
            immediateSearch = false
            if !immediate {
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
            }
            await search(record: shouldRecord)
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                focused = true
            }
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 8) {
            Button {
                Haptic.light()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.pressable)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.18))
                TextField("搜索主播、房间或游戏", text: $keyword)
                    .font(.subheadline)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit {
                        triggerSearch()
                    }
                if !keyword.isEmpty {
                    Button {
                        keyword = ""
                        focused = true
                        Haptic.light()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(
                        focused ? Theme.accent.opacity(0.7) : Color(red: 1.0, green: 0.78, blue: 0.25).opacity(0.9),
                        lineWidth: 1.3
                    )
            )

            Button("搜索") {
                triggerSearch()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .disabled(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .buttonStyle(.pressable)
        }
    }

    @ViewBuilder
    private var historyOrPrompt: some View {
        if store.keywords.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass.circle")
                    .font(.system(size: 42))
                    .foregroundStyle(.tertiary)
                Text("搜索开播中的房间")
                    .font(.headline)
                Text("支持主播昵称、房间标题与游戏名称")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("搜索历史")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("清空") {
                        store.clearKeywords()
                        Haptic.light()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 96), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(store.keywords, id: \.self) { word in
                        Button {
                            Haptic.selection()
                            focused = false
                            recordNext = true
                            immediateSearch = true
                            keyword = word
                            submitNonce += 1
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(.system(size: 10))
                                Text(word)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(Color(.secondarySystemFill), in: Capsule())
                        }
                        .buttonStyle(.pressable)
                    }
                }
            }
            .padding(.horizontal, 14)
        }
    }

    @ViewBuilder
    private var resultsArea: some View {
        if isSearching && rooms.isEmpty {
            SkeletonRoomGrid()
        } else if let errorMessage {
            ErrorPlaceholder(message: errorMessage) {
                await search(record: false)
            }
            .padding(.top, 36)
        } else if hasSearched && rooms.isEmpty {
            ContentUnavailableView.search(text: keyword)
                .padding(.top, 36)
        } else if !rooms.isEmpty {
            HStack {
                Text("找到 \(rooms.count) 个正在直播的房间")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if isSearching {
                    ProgressView()
                        .controlSize(.mini)
                }
                Spacer()
            }
            .padding(.horizontal, 14)

            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(rooms) { room in
                    NavigationLink {
                        RoomView(room: room)
                    } label: {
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

            if isLoadingMore {
                ProgressView()
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
            } else if !hasMore {
                Text("没有更多了")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
            }
        } else if isSearching {
            ProgressView()
                .padding(.top, 40)
                .frame(maxWidth: .infinity)
        }
    }

    private func triggerSearch() {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        Haptic.light()
        recordNext = true
        immediateSearch = true
        submitNonce += 1
        focused = false
    }

    private func search(record: Bool) async {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searchToken += 1
        let token = searchToken
        isSearching = true
        isLoadingMore = false
        errorMessage = nil
        defer {
            if token == searchToken { isSearching = false }
        }
        do {
            let result = try await HuyaAPI.search(keyword: text, page: 1)
            guard token == searchToken else { return }
            rooms = result
            page = 1
            hasMore = !result.isEmpty
            hasSearched = true
            if record {
                store.addKeyword(text)
            }
        } catch {
            guard token == searchToken else { return }
            rooms = []
            hasSearched = false
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasMore, !isSearching, !isLoadingMore, !text.isEmpty, !rooms.isEmpty else { return }
        let token = searchToken
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = try await HuyaAPI.search(keyword: text, page: page + 1)
            guard !Task.isCancelled, token == searchToken,
                  text == keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            else { return }
            if next.isEmpty {
                hasMore = false
                return
            }
            var seen = Set(rooms.map(\.roomId))
            rooms.append(contentsOf: next.filter { seen.insert($0.roomId).inserted })
            page += 1
        } catch {
            // 保留 hasMore，网络恢复后可继续翻页。
        }
    }
}