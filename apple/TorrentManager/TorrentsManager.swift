/**
 Shared torrent and server state with adaptive polling.

 Fetches the cached torrent list and server list from the API on a loop: every
 3 seconds while downloads or transfers are active, otherwise every 15 seconds.
 Screens observe the single shared instance; actions anywhere in the app call
 `refresh()` so every visible view stays in sync.
 */

import Foundation
import Observation

@MainActor
final class TorrentsManager: ObservableObject {
    static let shared = TorrentsManager()

    @Published private(set) var torrents: [Torrent] = []
    @Published private(set) var servers: [TorrentServer] = []
    @Published private(set) var isLoading = true
    @Published var errorMessage: String?

    private var pollTask: Task<Void, Never>?
    private let activeInterval: Duration = .seconds(3)
    private let idleInterval: Duration = .seconds(15)

    private init() {}

    // MARK: - Lifecycle

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: hasActivity ? activeInterval : idleInterval)
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private var hasActivity: Bool {
        torrents.contains {
            ($0.is_active == true && !$0.isFinished) || $0.isTransferring
        }
    }

    // MARK: - Data

    func refresh() async {
        do {
            async let torrentsTask = APIClient.shared.listTorrents()
            async let serversTask = APIClient.shared.listServers()
            let (newTorrents, newServers) = try await (torrentsTask, serversTask)
            torrents = Self.sorted(newTorrents)
            servers = newServers
            errorMessage = nil
        } catch is CancellationError {
        } catch let error as APIError where error.isAuthFailure {
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func refreshServersOnly() async {
        if let servers = try? await APIClient.shared.listServers() {
            self.servers = servers
        }
    }

    /// Newest first by added date when the client reports it; the poller's own
    /// order (all servers enabled, in sequence) otherwise.
    private static func sorted(_ torrents: [Torrent]) -> [Torrent] {
        guard torrents.contains(where: { $0.added_at != nil }) else { return torrents }
        return torrents.sorted { ($0.added_at ?? "") > ($1.added_at ?? "") }
    }

    // MARK: - Derived

    var totalDownRate: Int { torrents.reduce(0) { $0 + ($1.download_rate ?? 0) } }
    var totalUpRate: Int { torrents.reduce(0) { $0 + ($1.upload_rate ?? 0) } }
    var activeCount: Int { torrents.filter { $0.is_active == true && !$0.isFinished }.count }

    func server(named id: String?) -> TorrentServer? {
        servers.first { $0.id == id }
    }
}

extension APIError {
    var isAuthFailure: Bool {
        if case .authenticationRequired = self { return true }
        return false
    }
}
