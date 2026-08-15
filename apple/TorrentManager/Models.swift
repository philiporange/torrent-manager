/**
 Data models for the Torrent Manager API.

 Every DTO decodes the server's JSON directly using its snake_case keys, so no
 CodingKeys are needed. Optional fields are optional here too: rTorrent and
 Transmission clients emit slightly different shapes, and the poller enriches
 torrents with seeding and transfer info that only exists once known.
 */

import Foundation
import SwiftUI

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
    var mediaKind: MediaKind {
        let ext = (filename as NSString).pathExtension.lowercased()
        let audio = ["mp3", "m4a", "m4b", "wav", "ogg", "flac", "aac", "opus", "wma"]
        let video = ["mp4", "webm", "mkv", "avi", "mov", "m4v"]
        if audio.contains(ext) { return .audio }
        if video.contains(ext) { return .video }
        return .none
    }
}

enum MediaKind {
    case none, audio, video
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
