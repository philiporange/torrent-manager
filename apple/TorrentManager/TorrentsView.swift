/**
 Torrent dashboard.

 Global speed/count stats across the top, then a plain list of torrent rows.
 Rows show name, status, server, a progress bar and live rates; swipe actions
 start/stop or remove, and tapping opens the detail sheet. Data comes from the
 shared TorrentsManager, which polls adaptively while this screen is visible.

 Search runs over the already-loaded list — the poller holds every torrent from
 every server, so there is nothing to ask the server for.
 */

import SwiftUI

struct TorrentsView: View {
    @ObservedObject private var manager = TorrentsManager.shared
    @State private var selectedTorrent: Torrent?
    @State private var showAdd = false
    @State private var serverFilter: String?
    @State private var statusFilter: StatusFilter = .all
    @State private var searchText = ""
    @State private var toast: Toast?

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case downloading = "Downloading"
        case seeding = "Seeding"
        case finished = "Finished"
        case transferring = "Transferring"
        var id: String { rawValue }
    }

    private var filteredTorrents: [Torrent] {
        let terms = searchTerms
        return manager.torrents.filter { torrent in
            let matchesServer = serverFilter == nil || torrent.server_id == serverFilter
            let matchesStatus = statusFilter == .all || torrent.displayStatus == statusFilter.rawValue.lowercased()
            return matchesServer && matchesStatus && torrent.matches(searchTerms: terms)
        }
    }

    /// Normalized query terms; matching itself lives on `Torrent`.
    private var searchTerms: [String] {
        Torrent.searchTerms(from: searchText)
    }

    var body: some View {
        NavigationStack {
            Group {
                if manager.servers.isEmpty && !manager.isLoading {
                    emptyServers
                } else if filteredTorrents.isEmpty && !manager.isLoading {
                    emptyTorrents
                } else {
                    list
                }
            }
            .navigationTitle("Torrents")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(manager.servers.isEmpty)
                }
                ToolbarItem(placement: .automatic) {
                    filterMenu
                }
            }
            .searchable(text: $searchText, prompt: "Search torrents")
            .minimizedSearch()
            .refreshable { await manager.refresh() }
            .task { manager.startPolling() }
            .onDisappear { manager.stopPolling() }
            .sheet(item: $selectedTorrent) { torrent in
                TorrentDetailView(torrent: torrent)
            }
            .sheet(isPresented: $showAdd) {
                AddTorrentView(servers: manager.servers)
            }
            .toast($toast)
        }
    }

    // MARK: - List

    private var list: some View {
        List {
            Section {
                statsHeader
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowSeparator(.hidden)
            }
            if let error = manager.errorMessage {
                Section {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .listRowSeparator(.hidden)
                }
            }
            Section {
                ForEach(filteredTorrents) { torrent in
                    Button {
                        selectedTorrent = torrent
                    } label: {
                        TorrentRow(torrent: torrent)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            remove(torrent)
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                        if torrent.is_active == true {
                            Button {
                                Task { await stop(torrent) }
                            } label: {
                                Label("Pause", systemImage: "pause")
                            }
                            .tint(.orange)
                        } else {
                            Button {
                                Task { await start(torrent) }
                            } label: {
                                Label("Start", systemImage: "play")
                            }
                            .tint(.green)
                        }
                    }
                }
            } header: {
                // Say "N of M" while narrowed, so a filter or search left on by
                // accident is visible rather than looking like a short library.
                let shown = filteredTorrents.count
                let total = manager.torrents.count
                Text(shown == total ? "\(total) torrents" : "\(shown) of \(total) torrents")
            }
        }
        .listStyle(.plain)
    }

    private var statsHeader: some View {
        HStack(spacing: 8) {
            StatBlock(caption: "Download", value: formatSpeed(manager.totalDownRate), color: .green)
            StatBlock(caption: "Upload", value: formatSpeed(manager.totalUpRate), color: .orange)
            StatBlock(caption: "Active", value: "\(manager.activeCount)", color: .appAccent)
            StatBlock(caption: "Total", value: "\(manager.torrents.count)")
        }
    }

    // MARK: - Filters

    private var filterMenu: some View {
        Menu {
            Picker("Server", selection: $serverFilter) {
                Text("All Servers").tag(String?.none)
                ForEach(manager.servers) { server in
                    Text(server.name).tag(String?.some(server.id))
                }
            }
            Picker("Status", selection: $statusFilter) {
                ForEach(StatusFilter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
    }

    // MARK: - Empty states

    private var emptyServers: some View {
        ContentUnavailableView {
            Label("No Servers", systemImage: "server.rack")
        } description: {
            Text("Add a torrent server in the Servers tab to get started.")
        }
    }

    /// Three ways to end up with nothing on screen — a failed fetch, a search
    /// that missed, or a genuinely empty client — and each needs saying plainly.
    @ViewBuilder
    private var emptyTorrents: some View {
        if let error = manager.errorMessage {
            ContentUnavailableView {
                Label("Can't Load Torrents", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") { Task { await manager.refresh() } }
            }
        } else if !searchTerms.isEmpty {
            ContentUnavailableView {
                Label("No Results", systemImage: "magnifyingglass")
            } description: {
                Text("No torrents match “\(searchText)”.")
            } actions: {
                Button("Clear Search") { searchText = "" }
            }
        } else {
            ContentUnavailableView {
                Label("No Torrents", systemImage: "arrow.down.circle")
            } description: {
                Text(statusFilter == .all && serverFilter == nil
                     ? "Add a torrent to get started."
                     : "Nothing matches the current filters.")
            }
        }
    }

    // MARK: - Actions

    private func start(_ torrent: Torrent) async {
        guard let serverId = torrent.server_id else { return }
        do {
            try await APIClient.shared.startTorrent(torrent.info_hash, serverId: serverId)
            await manager.refresh()
        } catch { toast = Toast(message: error.localizedDescription, isError: true) }
    }

    private func stop(_ torrent: Torrent) async {
        guard let serverId = torrent.server_id else { return }
        do {
            try await APIClient.shared.stopTorrent(torrent.info_hash, serverId: serverId)
            await manager.refresh()
        } catch { toast = Toast(message: error.localizedDescription, isError: true) }
    }

    private func remove(_ torrent: Torrent) {
        guard let serverId = torrent.server_id else { return }
        Task {
            do {
                try await APIClient.shared.deleteTorrent(torrent.info_hash, serverId: serverId, deleteData: false)
                await manager.refresh()
            } catch { toast = Toast(message: error.localizedDescription, isError: true) }
        }
    }
}

// MARK: - Torrent Row

/// One torrent: name and status, a progress bar, then size/speed details.
struct TorrentRow: View {
    let torrent: Torrent

    private var progressValue: Double {
        if torrent.isTransferring, let transferProgress = torrent.transfer?.progress {
            return min(max(transferProgress / 100, 0), 1)
        }
        return min(max(torrent.progress ?? 0, 0), 1)
    }

    private var detailLine: String {
        var parts = [formatBytes(torrent.size)]
        if torrent.download_rate ?? 0 > 0 { parts.append("↓ \(formatSpeed(torrent.download_rate))") }
        if torrent.upload_rate ?? 0 > 0 { parts.append("↑ \(formatSpeed(torrent.upload_rate))") }
        if let hours = torrent.seedHoursRemaining, torrent.isFinished {
            parts.append(hours == 0 ? "seeded" : String(format: "%.1fh to seed", hours))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(torrent.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if torrent.is_private == true {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Spacer()
                StatusLabel(text: torrent.displayStatus, color: torrent.statusColor)
            }
            ProgressView(value: progressValue)
                .tint(torrent.statusColor)
            HStack {
                Text(detailLine)
                Spacer()
                if let serverName = torrent.server_name {
                    Text(serverName)
                        .lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}
