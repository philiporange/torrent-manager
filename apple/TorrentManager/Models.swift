/**
 Data models for the Torrent Manager API.

 Every DTO decodes the server's JSON directly using its snake_case keys, so no
 CodingKeys are needed. Optional fields are optional here too: rTorrent and
 Transmission clients emit slightly different shapes, and the poller enriches
 torrents with seeding and transfer info that only exists once known.
 */

import Foundation
import SwiftUI

// MARK: - Lenient decoding

/**
 Per-field tolerant decoding for the torrent payload.

 The API's torrent shape is not uniform across client types: rTorrent reports
 `state` as an integer while Transmission reports a string, and Transmission
 derives byte counts as floats. Strict decoding turns any one of those
 mismatches into a failure for the *whole* list, which empties the screen, so
 fields are decoded individually, coerced across JSON number/string types, and
 degrade to nil when they can't be read.
 */
private extension KeyedDecodingContainer {
    func optional<T: Decodable>(_ key: Key) -> T? {
        try? decodeIfPresent(T.self, forKey: key)
    }

    /// Int from a JSON int, a float (Transmission's derived byte counts) or a numeric string.
    func intValue(_ key: Key) -> Int? {
        if let int: Int = optional(key) { return int }
        if let double: Double = optional(key) { return Int(double) }
        if let string: String = optional(key) { return Int(string) ?? Double(string).map(Int.init) }
        return nil
    }

    func doubleValue(_ key: Key) -> Double? {
        if let double: Double = optional(key) { return double }
        if let string: String = optional(key) { return Double(string) }
        return nil
    }

    /// String from a JSON string or number (rTorrent's numeric `state`).
    func stringValue(_ key: Key) -> String? {
        if let string: String = optional(key) { return string }
        if let int: Int = optional(key) { return String(int) }
        if let double: Double = optional(key) { return String(double) }
        return nil
    }

    func boolValue(_ key: Key) -> Bool? {
        if let bool: Bool = optional(key) { return bool }
        if let int: Int = optional(key) { return int != 0 }
        return nil
    }
}

// MARK: - Torrents

struct Torrent: Decodable, Identifiable, Hashable {
    let info_hash: String
    let name: String?
    let size: Int?
    let bytes_done: Int?
    let downloaded: Int?
    let uploaded: Int?
    let state: String?
    let is_active: Bool?
    let complete: Bool?
    let ratio: Double?
    let upload_rate: Int?
    let download_rate: Int?
    let peers: Int?
    let seeds: Int?
    let is_private: Bool?
    let is_multi_file: Bool?
    let is_magnet: Bool?
    let progress: Double?
    let base_path: String?
    let added_at: String?
    let server_id: String?
    let server_name: String?
    let server_type: String?
    let seeding_duration: Double?
    let seed_threshold: Double?
    let transfer: TransferStatus?

    private enum CodingKeys: String, CodingKey {
        case info_hash, name, size, bytes_done, downloaded, uploaded, state, is_active
        case complete, ratio, upload_rate, download_rate, peers, seeds, is_private
        case is_multi_file, is_magnet, progress, base_path, added_at, server_id
        case server_name, server_type, seeding_duration, seed_threshold, transfer
    }

    /// Only the info hash is required; every other field degrades to nil rather
    /// than failing the surrounding list. See the lenient decoding helpers above.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        info_hash = try container.decode(String.self, forKey: .info_hash)
        name = container.stringValue(.name)
        size = container.intValue(.size)
        bytes_done = container.intValue(.bytes_done)
        downloaded = container.intValue(.downloaded)
        uploaded = container.intValue(.uploaded)
        state = container.stringValue(.state)
        is_active = container.boolValue(.is_active)
        complete = container.boolValue(.complete)
        ratio = container.doubleValue(.ratio)
        upload_rate = container.intValue(.upload_rate)
        download_rate = container.intValue(.download_rate)
        peers = container.intValue(.peers)
        seeds = container.intValue(.seeds)
        is_private = container.boolValue(.is_private)
        is_multi_file = container.boolValue(.is_multi_file)
        is_magnet = container.boolValue(.is_magnet)
        progress = container.doubleValue(.progress)
        base_path = container.stringValue(.base_path)
        added_at = container.stringValue(.added_at)
        server_id = container.stringValue(.server_id)
        server_name = container.stringValue(.server_name)
        server_type = container.stringValue(.server_type)
        seeding_duration = container.doubleValue(.seeding_duration)
        seed_threshold = container.doubleValue(.seed_threshold)
        transfer = container.optional(.transfer)
    }

    var id: String { info_hash }
    var displayName: String {
        if let name, !name.isEmpty { return name }
        if is_magnet == true { return String(info_hash.prefix(16)) + "… (fetching metadata)" }
        return String(info_hash.prefix(16)) + "…"
    }
    var isFinished: Bool { complete == true || state == "finished" || (progress ?? 0) >= 1 }
    var isTransferring: Bool { transfer?.status == "transferring" }
    var displayStatus: String {
        if isTransferring { return "transferring" }
        if isFinished { return (is_active ?? false) ? "seeding" : "finished" }
        return "downloading"
    }
    var statusColor: Color {
        switch displayStatus {
        case "seeding": return .orange
        case "finished": return .green
        case "transferring": return .blue
        default: return .appAccent
        }
    }
    /**
     Whether this torrent matches a search.

     Terms are matched independently and all must hit, so "gibson idoru" finds
     "Gibson, William. 2026. Idoru. Bridge Trilogy #2…" — given how release
     names are written, a single substring rarely would. Server name and info
     hash are searchable too: the hash is the only handle a magnet has before
     its metadata arrives.
     */
    func matches(searchTerms terms: [String]) -> Bool {
        guard !terms.isEmpty else { return true }
        let haystack = [displayName, server_name ?? "", info_hash]
            .joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return terms.allSatisfy { haystack.contains($0) }
    }

    /// Split a query into normalized terms; shared by the matcher and its callers.
    static func searchTerms(from query: String) -> [String] {
        query
            .split(whereSeparator: \.isWhitespace)
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
    }

    var seedHoursRemaining: Double? {
        guard isFinished, let threshold = seed_threshold, threshold > 0 else { return nil }
        let remaining = threshold - (seeding_duration ?? 0)
        return remaining > 0 ? remaining / 3600 : 0
    }
}

struct TransferStatus: Decodable, Hashable {
    let status: String
    let progress: Double?
    let job_id: String?
}

struct TorrentFileList: Decodable {
    let info_hash: String
    let name: String?
    let path: String?
    let server_id: String?
    let server_name: String?
    let http_enabled: Bool?
    let stream_enabled: Bool?
    let files: [TorrentFile]
}

struct TorrentFile: Decodable, Identifiable, Hashable {
    let path: String
    let size: Int?
    let progress: Double?
    let priority: Int?
    let download_url: String?
    let stream_url: String?

    var id: String { path }
    var filename: String { path.split(separator: "/").last.map(String.init) ?? path }
    var fileExtension: String { (filename as NSString).pathExtension.lowercased() }
    /// What kind of viewer this file needs — see MediaKind.swift.
    var kind: MediaKind { MediaFormats.kind(forExtension: fileExtension) }
}

// MARK: - Streaming

/// Response from starting an HLS transcode/remux job for one file.
struct StreamJob: Decodable {
    let job_id: String
    let playlist: String
    let duration: Double?
    let status: String
    let media_type: String?
    let filename: String?
    let server_id: String?

    var playlistURL: URL? { APIConfig.url(forPath: playlist) }
    /// The transcoder reports a container-level duration up front, which is the
    /// only length available while an EVENT playlist is still growing.
    var knownDuration: Double? { (duration ?? 0) > 0 ? duration : nil }
    var isVideo: Bool { media_type != "audio" }
}

/// Progress of a running transcode job.
struct StreamProgress: Decodable {
    let job_id: String
    let status: String
    let duration: Double?
    let transcoded: Double?
    let progress: Double?

    var fraction: Double { min(max((progress ?? 0) / 100, 0), 1) }
    var isFinished: Bool { status == "done" }
    var failure: String? {
        if status.hasPrefix("error") { return "Transcoding failed (\(status))" }
        if status == "cancelled" { return "Transcoding was cancelled" }
        return nil
    }
}

struct LabelsResponse: Decodable {
    let labels: [String]
}

struct AddTorrentBody: Encodable {
    let uri: String
    let server_id: String
    var start: Bool = true
}

struct AddLabelBody: Encodable {
    let label: String
}

// MARK: - Servers

struct TorrentServer: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let server_type: String
    let host: String
    let port: Int
    let username: String?
    let password: String?
    let rpc_path: String?
    let use_ssl: Bool?
    let enabled: Bool?
    let is_default: Bool?
    let created_at: String?
    let http_enabled: Bool?
    let mount_path: String?
    let download_dir: String?

    var endpoint: String { "\(host):\(port)" }
}

struct AddServerBody: Encodable {
    var name: String
    var server_type: String
    var host: String
    var port: Int
    var username: String? = nil
    var password: String? = nil
    var rpc_path: String? = nil
    var use_ssl: Bool = false
}

struct UpdateServerBody: Encodable {
    var name: String? = nil
    var host: String? = nil
    var port: Int? = nil
    var username: String? = nil
    var password: String? = nil
    var rpc_path: String? = nil
    var use_ssl: Bool? = nil
}

struct ServerTestResult: Decodable {
    let status: String
    let message: String
    var isConnected: Bool { status == "connected" }
}

// MARK: - Auth & API keys

struct User: Decodable {
    let user_id: String
    let username: String
    let is_admin: Bool
    let auth_method: String?
}

struct ApiKey: Decodable, Identifiable, Hashable {
    let prefix: String
    let name: String
    let created_at: String?
    let last_used_at: String?
    let expires_at: String?
    let revoked: Bool

    var id: String { prefix }
}

struct ApiKeyCreated: Decodable {
    let api_key: String
    let name: String
}

struct CreateApiKeyBody: Encodable {
    let name: String
}

// MARK: - RSS

struct RSSFeed: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let url: String
    let server_id: String
    let server_name: String?
    let delay_hours: Int
    let enabled: Bool
    let created_at: String
    let last_checked_at: String?
    let last_success_at: String?
    let last_error: String?
    let last_item_count: Int?
    let item_counts: ItemCounts?
    let recent_items: [RSSFeedItem]?

    struct ItemCounts: Decodable, Hashable {
        let pending: Int
        let added: Int
        let skipped: Int
    }
}

struct RSSFeedItem: Decodable, Identifiable, Hashable {
    let id: String
    let feed_id: String
    let title: String?
    let uri: String?
    let status: String
    let detected_at: String?
    let added_at: String?
    let last_error: String?
    let attempt_count: Int?
}

struct RSSFeedBody: Encodable {
    var name: String
    var url: String
    var server_id: String
    var delay_hours: Int
    var enabled: Bool
}

struct RSSRefreshResult: Decodable {
    let new_items: Int
    let feed: RSSFeed
}

// MARK: - Generic responses

struct MessageResponse: Decodable {
    let message: String?
}
