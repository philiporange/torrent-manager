/**
 API client and authentication state for the Torrent Manager backend.

 All networking goes through the `APIClient` actor with async/await. Login
 exchanges username/password for a long-lived API key (created over the session
 cookie established by the login call), which is stored in the Keychain and sent
 as a Bearer token on every subsequent request. A 401 anywhere clears the stored
 key and flips the auth gate back to the login screen via `AuthManager`.
 */

import Foundation

// MARK: - Errors

enum APIError: LocalizedError {
    case invalidResponse
    case invalidURL
    case httpError(statusCode: Int, detail: String?)
    case authenticationRequired

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Invalid server response"
        case .invalidURL: return "Invalid server URL"
        case .httpError(let code, let detail): return detail ?? "Server error: \(code)"
        case .authenticationRequired: return "Authentication required"
        }
    }
}

private struct ErrorDetail: Decodable {
    let detail: String?
}

// MARK: - Keychain

private nonisolated enum KeychainStore {
    private static let service = "com.philiporange.TorrentManager"

    static func read(key: String) -> String? {
        var query = baseQuery(key: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(key: String, value: String) {
        let data = Data(value.utf8)
        let status = SecItemUpdate(
            baseQuery(key: key) as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if status == errSecItemNotFound {
            var attributes = baseQuery(key: key)
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(attributes as CFDictionary, nil)
        }
    }

    static func delete(key: String) {
        SecItemDelete(baseQuery(key: key) as CFDictionary)
    }

    private static func baseQuery(key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }
}

// MARK: - Config

nonisolated enum APIConfig {
    private static let tokenKey = "authToken"
    private static let urlKey = "serverURL"

    /// Parses a user-entered server address leniently: trims whitespace,
    /// assumes `http://` when no scheme was given, and requires a host.
    /// Returns the URL with any trailing slashes removed, or nil if unusable.
    static func normalizeAddress(_ raw: String) -> URL? {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !candidate.lowercased().hasPrefix("http://")
            && !candidate.lowercased().hasPrefix("https://") {
            candidate = "http://" + candidate
        }
        guard var components = URLComponents(string: candidate),
              components.host != nil else { return nil }
        components.scheme = components.scheme?.lowercased()
        while components.path.count > 1 && components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.url
    }

    static var serverURL: URL? {
        get { KeychainStore.read(key: urlKey).flatMap { URL(string: $0) } }
        set {
            if let newValue {
                KeychainStore.write(key: urlKey, value: newValue.absoluteString)
            } else {
                KeychainStore.delete(key: urlKey)
            }
        }
    }

    static var authToken: String? {
        get { KeychainStore.read(key: tokenKey) }
        set {
            if let newValue { KeychainStore.write(key: tokenKey, value: newValue) }
            else { KeychainStore.delete(key: tokenKey) }
        }
    }

    static var isAuthenticated: Bool { authToken != nil && serverURL != nil }

    static func logout() { authToken = nil }
}

// MARK: - Auth state

@MainActor
final class AuthManager: ObservableObject {
    static let shared = AuthManager()

    @Published private(set) var isAuthenticated = APIConfig.isAuthenticated

    private init() {}

    func handleLogin() { isAuthenticated = true }

    func logout() {
        APIConfig.logout()
        isAuthenticated = false
    }
}

// MARK: - Client

actor APIClient {
    static let shared = APIClient()

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        session = URLSession(configuration: config)
    }

    // MARK: Requests

    private func url(_ path: String, base: URL?, query: [URLQueryItem]) throws -> URL {
        guard let base = base ?? APIConfig.serverURL else { throw APIError.invalidURL }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw APIError.invalidURL
        }
        var basePath = components.path
        while basePath.count > 1 && basePath.hasSuffix("/") { basePath.removeLast() }
        components.path = basePath + path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError.invalidURL }
        return url
    }

    private func fetch(_ path: String, method: String, base: URL? = nil,
                       query: [URLQueryItem] = [], bodyData: Data? = nil,
                       contentType: String? = "application/json") async throws -> Data {
        let target = try url(path, base: base, query: query)
        var request = URLRequest(url: target)
        request.httpMethod = method
        if let bodyData { request.httpBody = bodyData }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let token = APIConfig.authToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: request)
        try await validate(response, data: data)
        return data
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let data = try await fetch(path, method: "GET", query: query)
        return try decode(data)
    }

    private func send<T: Decodable, B: Encodable>(_ path: String, method: String, base: URL? = nil,
                                                 body: B? = nil, query: [URLQueryItem] = []) async throws -> T {
        let bodyData = try body.map { try JSONEncoder().encode($0) }
        let data = try await fetch(path, method: method, query: query, bodyData: bodyData)
        return try decode(data)
    }

    private func sendNoBody<T: Decodable>(_ path: String, method: String,
                                          query: [URLQueryItem] = []) async throws -> T {
        let data = try await fetch(path, method: method, query: query)
        return try decode(data)
    }

    private func sendEmpty(_ path: String, method: String, query: [URLQueryItem] = []) async throws {
        _ = try await fetch(path, method: method, query: query)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw APIError.invalidResponse }
    }

    private func validate(_ response: URLResponse, data: Data) async throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 401 {
            await AuthManager.shared.logout()
            throw APIError.authenticationRequired
        }
        guard (200...299).contains(http.statusCode) else {
            let detail = try? JSONDecoder().decode(ErrorDetail.self, from: data).detail
            throw APIError.httpError(statusCode: http.statusCode, detail: detail)
        }
    }

    // MARK: Auth

    func login(serverURL: URL, username: String, password: String) async throws {
        struct LoginBody: Encodable {
            let username: String
            let password: String
            let remember_me: Bool = false
        }
        _ = try await fetch("/auth/login", method: "POST", base: serverURL,
                            bodyData: try JSONEncoder().encode(LoginBody(username: username, password: password)))

        let created: ApiKeyCreated = try await send("/auth/api-keys", method: "POST",
                                                    base: serverURL,
                                                    body: CreateApiKeyBody(name: "iOS/macOS App"))
        APIConfig.serverURL = serverURL
        APIConfig.authToken = created.api_key
    }

    func me() async throws -> User {
        try await get("/auth/me")
    }

    func logout() async {
        if let token = APIConfig.authToken {
            let prefix = String(token.prefix(8))
            try? await sendEmpty("/auth/api-keys/\(prefix)", method: "DELETE")
        }
        await AuthManager.shared.logout()
    }

    // MARK: Torrents

    func listTorrents(serverId: String? = nil) async throws -> [Torrent] {
        var query: [URLQueryItem] = []
        if let serverId { query.append(URLQueryItem(name: "server_id", value: serverId)) }
        return try await get("/torrents", query: query)
    }

    func addTorrent(uri: String, serverId: String) async throws {
        let _: MessageResponse = try await send("/torrents", method: "POST",
                                                body: AddTorrentBody(uri: uri, server_id: serverId))
    }

    func uploadTorrent(data: Data, filename: String, serverId: String) async throws {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: application/x-bittorrent\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let _: MessageResponse = try await sendMultipart("/torrents/upload", body: body,
                                                         boundary: boundary,
                                                         query: [URLQueryItem(name: "server_id", value: serverId)])
    }

    private func sendMultipart<T: Decodable>(_ path: String, body: Data, boundary: String,
                                             query: [URLQueryItem] = []) async throws -> T {
        let data = try await fetch(path, method: "POST", query: query, bodyData: body,
                                   contentType: "multipart/form-data; boundary=\(boundary)")
        return try decode(data)
    }

    func startTorrent(_ infoHash: String, serverId: String) async throws {
        try await sendEmpty("/torrents/\(infoHash)/start", method: "POST",
                            query: [URLQueryItem(name: "server_id", value: serverId)])
    }

    func stopTorrent(_ infoHash: String, serverId: String) async throws {
        try await sendEmpty("/torrents/\(infoHash)/stop", method: "POST",
                            query: [URLQueryItem(name: "server_id", value: serverId)])
    }

    func deleteTorrent(_ infoHash: String, serverId: String, deleteData: Bool) async throws {
        try await sendEmpty("/torrents/\(infoHash)", method: "DELETE", query: [
            URLQueryItem(name: "server_id", value: serverId),
            URLQueryItem(name: "delete_data", value: deleteData ? "true" : "false"),
        ])
    }

    func torrentFiles(_ infoHash: String, serverId: String) async throws -> TorrentFileList {
        try await get("/torrents/\(infoHash)/files", query: [URLQueryItem(name: "server_id", value: serverId)])
    }

    func labels(_ infoHash: String, serverId: String) async throws -> [String] {
        let response: LabelsResponse = try await get("/torrents/\(infoHash)/labels",
                                                     query: [URLQueryItem(name: "server_id", value: serverId)])
        return response.labels
    }

    func addLabel(_ label: String, infoHash: String, serverId: String) async throws -> [String] {
        let response: LabelsResponse = try await send("/torrents/\(infoHash)/labels", method: "POST",
                                                      body: AddLabelBody(label: label),
                                                      query: [URLQueryItem(name: "server_id", value: serverId)])
        return response.labels
    }

    func removeLabel(_ label: String, infoHash: String, serverId: String) async throws -> [String] {
        let encoded = label.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? label
        let response: LabelsResponse = try await sendNoBody("/torrents/\(infoHash)/labels/\(encoded)", method: "DELETE",
                                                            query: [URLQueryItem(name: "server_id", value: serverId)])
        return response.labels
    }

    // MARK: Transfers

    func queueTransfer(infoHash: String, serverId: String) async throws {
        struct TransferBody: Encodable {
            let torrent_hash: String
            let server_id: String
        }
        let _: MessageResponse = try await send("/transfers", method: "POST",
                                                body: TransferBody(torrent_hash: infoHash, server_id: serverId))
    }

    // MARK: Servers

    func listServers() async throws -> [TorrentServer] {
        try await get("/servers")
    }

    func addServer(_ body: AddServerBody) async throws {
        let _: TorrentServer = try await send("/servers", method: "POST", body: body)
    }

    func updateServer(id: String, body: UpdateServerBody) async throws {
        let _: TorrentServer = try await send("/servers/\(id)", method: "PUT", body: body)
    }

    func deleteServer(id: String) async throws {
        try await sendEmpty("/servers/\(id)", method: "DELETE")
    }

    func testServer(id: String) async throws -> ServerTestResult {
        try await sendNoBody("/servers/\(id)/test", method: "POST")
    }

    // MARK: API keys

    func listApiKeys() async throws -> [ApiKey] {
        try await get("/auth/api-keys")
    }

    func createApiKey(name: String) async throws -> ApiKeyCreated {
        try await send("/auth/api-keys", method: "POST", body: CreateApiKeyBody(name: name))
    }

    func revokeApiKey(prefix: String) async throws {
        try await sendEmpty("/auth/api-keys/\(prefix)", method: "DELETE")
    }

    // MARK: RSS

    func listFeeds() async throws -> [RSSFeed] {
        try await get("/rss/feeds")
    }

    func addFeed(_ body: RSSFeedBody) async throws {
        let _: RSSFeed = try await send("/rss/feeds", method: "POST", body: body)
    }

    func updateFeed(id: String, name: String? = nil, url: String? = nil, serverId: String? = nil,
                    delayHours: Int? = nil, enabled: Bool? = nil) async throws {
        struct FeedUpdate: Encodable {
            var name: String? = nil
            var url: String? = nil
            var server_id: String? = nil
            var delay_hours: Int? = nil
            var enabled: Bool? = nil
        }
        let _: RSSFeed = try await send("/rss/feeds/\(id)", method: "PUT",
                                        body: FeedUpdate(name: name, url: url, server_id: serverId,
                                                         delay_hours: delayHours, enabled: enabled))
    }

    func deleteFeed(id: String) async throws {
        try await sendEmpty("/rss/feeds/\(id)", method: "DELETE")
    }

    func refreshFeed(id: String) async throws -> Int {
        let result: RSSRefreshResult = try await sendNoBody("/rss/feeds/\(id)/refresh", method: "POST")
        return result.new_items
    }
}
