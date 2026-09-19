/**
 File type classification and playback routing.

 Torrent contents are whatever the release group shipped, so the app has to
 decide per file how to open it. AVFoundation plays MP4/MOV/M4A/M4B/MP3/FLAC
 straight from the download endpoint (which supports Range requests, so seeking
 works), but it cannot demux Matroska, AVI or WebM at all. Those go through the
 server's HLS transcoder instead — usually a stream copy, since most releases
 are already H.264/AAC and only the container is the problem.

 Books, PDFs, images and plain text get their own viewers rather than a player.
 */

import Foundation

// MARK: - Kinds

enum MediaKind: String, Hashable {
    case video, audio, book, pdf, image, text, other

    var systemImage: String {
        switch self {
        case .video: return "film"
        case .audio: return "waveform"
        case .book: return "book"
        case .pdf: return "doc.richtext"
        case .image: return "photo"
        case .text: return "doc.plaintext"
        case .other: return "doc"
        }
    }

    /// Icon for the row's leading action button — what tapping the file does.
    var actionImage: String {
        switch self {
        case .video, .audio: return "play.circle.fill"
        case .book, .pdf, .text: return "book.circle.fill"
        case .image: return "eye.circle.fill"
        case .other: return "doc"
        }
    }

    var isPlayable: Bool { self == .video || self == .audio }
    var isViewable: Bool { self != .other }
}

// MARK: - Routing

/// How a playable file reaches AVFoundation.
enum PlaybackRoute: Hashable {
    /// Play the bytes as served: the container is one AVFoundation demuxes.
    case direct
    /// Ask the server to remux/transcode to HLS first (Matroska, AVI, …).
    case transcode
}

// MARK: - Format tables

enum MediaFormats {
    /// Containers AVFoundation opens directly.
    static let nativeVideo: Set<String> = ["mp4", "m4v", "mov", "qt"]
    static let nativeAudio: Set<String> = [
        "mp3", "m4a", "m4b", "m4r", "aac", "adts", "wav", "aif", "aiff", "aifc", "caf", "flac",
    ]

    /// Containers the server has to repackage before AVFoundation will touch them.
    static let transcodeVideo: Set<String> = [
        "mkv", "avi", "wmv", "flv", "webm", "ts", "m2ts", "mts", "mpg", "mpeg",
        "vob", "ogv", "divx", "rmvb", "asf", "3gp",
    ]
    static let transcodeAudio: Set<String> = ["ogg", "oga", "opus", "wma", "mka", "ape", "wv", "ra"]

    static let book: Set<String> = ["epub"]
    static let pdf: Set<String> = ["pdf"]
    static let image: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff"]
    static let text: Set<String> = ["txt", "nfo", "md", "markdown", "log", "cue", "srt", "vtt", "json", "xml", "opf"]

    static func kind(forExtension ext: String) -> MediaKind {
        let ext = ext.lowercased()
        if nativeVideo.contains(ext) || transcodeVideo.contains(ext) { return .video }
        if nativeAudio.contains(ext) || transcodeAudio.contains(ext) { return .audio }
        if book.contains(ext) { return .book }
        if pdf.contains(ext) { return .pdf }
        if image.contains(ext) { return .image }
        if text.contains(ext) { return .text }
        return .other
    }

    static func route(forExtension ext: String) -> PlaybackRoute {
        let ext = ext.lowercased()
        return (nativeVideo.contains(ext) || nativeAudio.contains(ext)) ? .direct : .transcode
    }
}

// MARK: - File description

/**
 Everything a viewer needs to open one file, resolved once at the call site.

 `downloadPath` and `streamPath` are the server-relative URLs from the file
 listing; they are turned into absolute URLs by `APIConfig.url(forPath:)`, which
 percent-encodes the path (release names are full of spaces and typographic
 punctuation).
 */
struct MediaItem: Identifiable, Hashable {
    let serverID: String
    let infoHash: String
    let path: String
    let downloadPath: String?
    let streamPath: String?
    let kind: MediaKind
    let route: PlaybackRoute
    let size: Int?
    /// Sibling image from the same torrent, used as audiobook/podcast artwork.
    let artworkPath: String?

    var id: String { "\(serverID)|\(path)" }
    var filename: String { path.split(separator: "/").last.map(String.init) ?? path }
    var fileExtension: String { (filename as NSString).pathExtension.lowercased() }

    /// Stable key for remembering playback position across launches.
    var resumeKey: String { "\(serverID)|\(path)" }

    var downloadURL: URL? { downloadPath.flatMap { APIConfig.url(forPath: $0) } }
    var artworkURL: URL? { artworkPath.flatMap { APIConfig.url(forPath: $0) } }

    /// Saving a file is independent of whether the app knows how to open it.
    /// Archives and other unknown formats are still perfectly valid downloads.
    var canDownload: Bool { downloadPath != nil }

    /// Transcoded playback needs the stream endpoint; everything else — direct
    /// playback, books, documents — needs the file itself.
    var canOpen: Bool {
        guard kind != .other else { return false }
        return route == .transcode ? streamPath != nil : downloadPath != nil
    }

    init(file: TorrentFile, list: TorrentFileList, artworkPath: String? = nil) {
        self.serverID = list.server_id ?? ""
        self.infoHash = list.info_hash
        self.path = file.path
        self.downloadPath = file.download_url
        self.streamPath = file.stream_url
        self.size = file.size
        self.artworkPath = artworkPath
        let ext = (file.path as NSString).pathExtension.lowercased()
        self.kind = MediaFormats.kind(forExtension: ext)
        // Routing only means anything for media; a book is always fetched whole.
        self.route = kind.isPlayable ? MediaFormats.route(forExtension: ext) : .direct
    }
}

extension TorrentFileList {
    /// Cover art shipped alongside the media, preferring a file actually named
    /// like a cover over an arbitrary screenshot.
    var artworkPath: String? {
        let images = files.filter { MediaFormats.image.contains(($0.path as NSString).pathExtension.lowercased()) }
        let preferred = images.first { file in
            let name = file.path.lowercased()
            return name.contains("cover") || name.contains("folder") || name.contains("front")
        }
        return (preferred ?? images.first)?.download_url
    }

    func mediaItem(for file: TorrentFile) -> MediaItem {
        MediaItem(file: file, list: self, artworkPath: artworkPath)
    }
}
