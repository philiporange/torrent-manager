/**
 Server management list.

 One row per torrent server with type badge and endpoint. Rows open the edit
 form, the toolbar button opens the add form, and swiping deletes. Connection
 tests run from the form's footer.
 */

import SwiftUI

struct ServersView: View {
    @ObservedObject private var manager = TorrentsManager.shared
    @State private var editingServer: TorrentServer?
    @State private var showAdd = false
    @State private var toast: Toast?

    var body: some View {
        NavigationStack {
            Group {
                if manager.servers.isEmpty && !manager.isLoading {
                    ContentUnavailableView {
                        Label("No Servers", systemImage: "server.rack")
                    } description: {
                        Text("Add an rTorrent or Transmission server to manage its torrents.")
                    }
                } else {
                    list
                }
            }
            .navigationTitle("Servers")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .task { await manager.refreshServersOnly() }
            .refreshable { await manager.refreshServersOnly() }
            .sheet(item: $editingServer) { server in
                ServerFormView(server: server)
            }
            .sheet(isPresented: $showAdd) {
                ServerFormView(server: nil)
            }
            .toast($toast)
        }
    }

    // MARK: - List

    private var list: some View {
        List {
            ForEach(manager.servers) { server in
                Button {
                    editingServer = server
                } label: {
                    ServerRow(server: server)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                .listRowSeparator(.hidden)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        delete(server)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    // MARK: - Actions

    private func delete(_ server: TorrentServer) {
        Task {
            do {
                try await APIClient.shared.deleteServer(id: server.id)
                await manager.refreshServersOnly()
                toast = Toast(message: "Server deleted", isError: false)
            } catch { toast = Toast(message: error.localizedDescription, isError: true) }
        }
    }
}

// MARK: - Row

/// Server row: name, type badge, endpoint and default marker.
struct ServerRow: View {
    let server: TorrentServer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(server.name)
                    .font(.body.weight(.medium))
                if server.is_default == true {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.appAccent)
                }
                Spacer()
                Text(server.server_type)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.appAccent.opacity(0.15))
                    .foregroundStyle(Color.appAccent)
                    .clipShape(Capsule())
            }
            Text(server.endpoint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}
