/**
 RSS feed automation list.

 Rows show feed name, URL, target server and pending/added item counts, with
 an inline enabled toggle. Rows expand to reveal recent detected items; swipe
 deletes, and the toolbar button adds a new feed.
 */

import SwiftUI

struct FeedsView: View {
    @State private var feeds: [RSSFeed] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showAdd = false
    @State private var toast: Toast?

    var body: some View {
        NavigationStack {
            Group {
                if feeds.isEmpty && !isLoading {
                    ContentUnavailableView {
                        Label("No Feeds", systemImage: "antenna.rss")
                    } description: {
                        Text("Add an RSS feed to auto-download new torrents.")
                    }
                } else {
                    list
                }
            }
            .navigationTitle("Feeds")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .task { await load() }
            .refreshable { await load() }
            .sheet(isPresented: $showAdd) {
                FeedFormView(servers: TorrentsManager.shared.servers)
            }
            .toast($toast)
        }
    }

    // MARK: - List

    private var list: some View {
        List {
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .listRowSeparator(.hidden)
            }
            ForEach(feeds) { feed in
                FeedRow(feed: feed,
                        onToggle: { enabled in await toggle(feed, enabled: enabled) },
                        onRefresh: { await refresh(feed) },
                        onDelete: { await delete(feed) })
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
    }

    // MARK: - Actions

    private func load() async {
        // The add-feed form needs servers; this tab can be opened before the
        // torrents screen has ever populated them.
        if TorrentsManager.shared.servers.isEmpty {
            await TorrentsManager.shared.refreshServersOnly()
        }
        do {
            feeds = try await APIClient.shared.listFeeds()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func toggle(_ feed: RSSFeed, enabled: Bool) async {
        do {
            try await APIClient.shared.updateFeed(id: feed.id, enabled: enabled)
            await load()
        } catch { toast = Toast(message: error.localizedDescription, isError: true) }
    }

    private func refresh(_ feed: RSSFeed) async {
        do {
            let newItems = try await APIClient.shared.refreshFeed(id: feed.id)
            toast = Toast(message: newItems > 0 ? "\(newItems) new items" : "No new items", isError: false)
            await load()
        } catch { toast = Toast(message: error.localizedDescription, isError: true) }
    }

    private func delete(_ feed: RSSFeed) async {
        do {
            try await APIClient.shared.deleteFeed(id: feed.id)
            await load()
        } catch { toast = Toast(message: error.localizedDescription, isError: true) }
    }
}

// MARK: - Row

/// Expandable feed row with enabled toggle and item counts.
struct FeedRow: View {
    let feed: RSSFeed
    let onToggle: (Bool) async -> Void
    let onRefresh: () async -> Void
    let onDelete: () async -> Void

    @State private var isExpanded = false

    private var countsText: String {
        let counts = feed.item_counts
        return "pending \(counts?.pending ?? 0) · added \(counts?.added ?? 0) · skipped \(counts?.skipped ?? 0)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(feed.name)
                    .font(.body.weight(.medium))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { feed.enabled },
                    set: { newValue in Task { await onToggle(newValue) } }
                ))
                .labelsHidden()
                .scaleEffect(0.8)
            }
            Text(feed.url)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack {
                Text(countsText)
                Spacer()
                if let serverName = feed.server_name {
                    Text(serverName)
                }
                if feed.delay_hours > 0 {
                    Text("· \(feed.delay_hours)h delay")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            if let error = feed.last_error, !error.isEmpty {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
            DisclosureGroup("Recent Items", isExpanded: $isExpanded) {
                recentItems
                    .padding(.top, 4)
            }
            .font(.caption)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { await onDelete() }
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                Task { await onRefresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .tint(.appAccent)
        }
    }

    @ViewBuilder
    private var recentItems: some View {
        let items = feed.recent_items ?? []
        if items.isEmpty {
            Text("No items detected yet")
                .foregroundStyle(.secondary)
        } else {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title ?? item.uri ?? item.id)
                        .lineLimit(1)
                    HStack {
                        Text(item.status)
                            .foregroundStyle(item.status == "added" ? Color.green : Color.secondary)
                        if let detected = formatDateISO(item.detected_at) {
                            Text(detected)
                        }
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }
}
