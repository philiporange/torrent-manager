/**
 Saving whole files to the device.

 Streaming covers watching and listening, but a 15-hour audiobook is worth
 keeping offline, and anything saved should be shareable onwards — AirDrop, the
 Files app, another player. Downloads therefore land in the app's Documents
 directory, which is exposed to the Files app, and are handed to the system
 share sheet from there.

 A background URLSession does the transfer so a 900 MB download survives the app
 being backgrounded or killed; the delegate is a separate, non-isolated object
 because URLSession calls it on its own queue.
 */

import Foundation
import SwiftUI

#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Model

struct FileDownload: Identifiable, Hashable {
    let id: String
    let filename: String
    var received: Int64 = 0
    var expected: Int64 = 0
    var error: String?

    var fraction: Double {
        expected > 0 ? min(max(Double(received) / Double(expected), 0), 1) : 0
    }
    var progressLabel: String {
        expected > 0
            ? "\(formatBytes(Int(received))) of \(formatBytes(Int(expected)))"
            : formatBytes(Int(received))
    }
}

struct SavedFile: Identifiable, Hashable {
    let url: URL
    let size: Int
    let modified: Date

    var id: String { url.path }
    var filename: String { url.lastPathComponent }
    var kind: MediaKind { MediaFormats.kind(forExtension: url.pathExtension.lowercased()) }
}

// MARK: - Manager

@MainActor
final class FileDownloadManager: ObservableObject {
    static let shared = FileDownloadManager()

    /// In-flight downloads, keyed by `MediaItem.id`.
    @Published private(set) var active: [String: FileDownload] = [:]
    /// Everything already on disk, newest first.
    @Published private(set) var saved: [SavedFile] = []

    private static let sessionIdentifier = "com.philiporange.TorrentManager.downloads"

    private var session: URLSession!
    private let delegate = DownloadDelegate()
    /// Held for the system while background events are delivered after a relaunch.
    private var backgroundCompletion: (() -> Void)?

    private init() {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        // Not discretionary: the user asked for this file now, and the server
        // is usually on the same network.
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        delegate.manager = self
        refreshSaved()
        // Adopt anything still running from a previous launch of the app.
        Task { await adoptExistingTasks() }
    }

    // MARK: Locations

    /// Nonisolated: the session delegate moves finished files into this
    /// directory from its own queue.
    nonisolated static var downloadsDirectory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let directory = documents.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Where a given file would be saved, and whether it already is.
    func savedURL(for item: MediaItem) -> URL? {
        let url = Self.downloadsDirectory.appendingPathComponent(Self.safeFilename(item.filename))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func safeFilename(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    // MARK: Transfers

    func download(_ item: MediaItem) {
        guard active[item.id] == nil, savedURL(for: item) == nil else { return }
        guard let path = item.downloadPath, let url = APIConfig.url(forPath: path) else {
            active[item.id] = FileDownload(id: item.id, filename: item.filename,
                                           error: "This file cannot be downloaded from the server.")
            return
        }

        var request = URLRequest(url: url)
        for (field, value) in APIConfig.authHeaders { request.setValue(value, forHTTPHeaderField: field) }

        let task = session.downloadTask(with: request)
        // The task has to carry its own identity: after a relaunch the delegate
        // gets tasks back with no other context.
        task.taskDescription = "\(item.id)\n\(Self.safeFilename(item.filename))"
        task.resume()

        active[item.id] = FileDownload(id: item.id, filename: item.filename)
    }

    func cancel(_ id: String) {
        active[id] = nil
        Task {
            let tasks = await session.allTasks
            for task in tasks where task.taskDescription?.hasPrefix(id + "\n") == true {
                task.cancel()
            }
        }
    }

    func delete(_ file: SavedFile) {
        try? FileManager.default.removeItem(at: file.url)
        refreshSaved()
    }

    func deleteDownload(for item: MediaItem) {
        guard let url = savedURL(for: item) else { return }
        try? FileManager.default.removeItem(at: url)
        refreshSaved()
    }

    // MARK: State

    func refreshSaved() {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let contents = (try? manager.contentsOfDirectory(at: Self.downloadsDirectory,
                                                         includingPropertiesForKeys: keys)) ?? []
        saved = contents.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.fileSize != nil else { return nil }
            return SavedFile(url: url, size: values.fileSize ?? 0,
                             modified: values.contentModificationDate ?? .distantPast)
        }
        .sorted { $0.modified > $1.modified }
    }

    var totalSavedBytes: Int {
        saved.reduce(0) { $0 + $1.size }
    }

    private func adoptExistingTasks() async {
        for task in await session.allTasks {
            guard let description = task.taskDescription else { continue }
            let parts = description.split(separator: "\n", maxSplits: 1)
            guard let id = parts.first.map(String.init), active[id] == nil else { continue }
            let filename = parts.count > 1 ? String(parts[1]) : id
            active[id] = FileDownload(id: id, filename: filename,
                                      received: task.countOfBytesReceived,
                                      expected: task.countOfBytesExpectedToReceive)
        }
    }

    /// Called when the system relaunches the app to deliver finished downloads.
    func registerBackgroundCompletion(_ completion: @escaping () -> Void, for identifier: String) {
        guard identifier == Self.sessionIdentifier else { return completion() }
        backgroundCompletion = completion
    }

    fileprivate func finishBackgroundEvents() {
        let completion = backgroundCompletion
        backgroundCompletion = nil
        completion?()
    }

    // MARK: Delegate callbacks

    /// Update only what is still being tracked. Delegate callbacks already in
    /// flight when a download is cancelled would otherwise resurrect it, leaving
    /// a download that can never finish stuck on screen.
    fileprivate func updateProgress(id: String, filename: String, received: Int64, expected: Int64) {
        guard var download = active[id] else { return }
        download.received = received
        download.expected = expected
        active[id] = download
    }

    fileprivate func finish(id: String, error: String?) {
        guard var download = active[id] else {
            // Cancelled or already cleared; the file list may still have changed.
            refreshSaved()
            return
        }
        if let error {
            download.error = error
            active[id] = download
        } else {
            active[id] = nil
        }
        refreshSaved()
    }
}

// MARK: - Session delegate

/**
 URLSession's delegate, deliberately outside the main actor.

 The completion callback hands over a temporary file that is only valid for the
 duration of the call, so the move happens right here rather than after a hop.
 */
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var manager: FileDownloadManager?

    private func identity(of task: URLSessionTask) -> (id: String, filename: String)? {
        guard let description = task.taskDescription else { return nil }
        let parts = description.split(separator: "\n", maxSplits: 1)
        guard let id = parts.first.map(String.init) else { return nil }
        return (id, parts.count > 1 ? String(parts[1]) : id)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let (id, filename) = identity(of: downloadTask) else { return }
        Task { @MainActor [weak manager] in
            manager?.updateProgress(id: id, filename: filename,
                                    received: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let (id, filename) = identity(of: downloadTask) else { return }

        var failure: String?
        if let response = downloadTask.response as? HTTPURLResponse, !(200...299).contains(response.statusCode) {
            failure = response.statusCode == 401
                ? "Not authorised — sign in again."
                : "The server refused the download (\(response.statusCode))."
        } else {
            let destination = FileDownloadManager.downloadsDirectory.appendingPathComponent(filename)
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
            } catch {
                failure = error.localizedDescription
            }
        }

        let result = failure
        Task { @MainActor [weak manager] in manager?.finish(id: id, error: result) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor [weak manager] in manager?.finishBackgroundEvents() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let (id, _) = identity(of: task) else { return }
        // A cancelled task is a deliberate act, not a failure to report.
        let message: String?
        if let error = error as? URLError, error.code == .cancelled {
            message = nil
        } else {
            message = error?.localizedDescription
        }
        if error == nil { return }  // success is handled in didFinishDownloadingTo
        Task { @MainActor [weak manager] in manager?.finish(id: id, error: message) }
    }
}

// MARK: - Row control

/**
 The download affordance on a file row: start, watch, then share.

 One control with three states keeps the row uncluttered — tapping starts the
 download, tapping again cancels it, and once the file is on the device it turns
 into a share button.
 */
struct FileDownloadButton: View {
    @ObservedObject private var downloads = FileDownloadManager.shared

    let item: MediaItem

    private var inFlight: FileDownload? { downloads.active[item.id] }
    private var savedURL: URL? { downloads.savedURL(for: item) }

    var body: some View {
        Group {
            if let savedURL {
                ShareLink(item: savedURL) {
                    Image(systemName: "square.and.arrow.up.circle.fill")
                        .font(.title2)
                }
                .contextMenu {
                    Button(role: .destructive) {
                        downloads.deleteDownload(for: item)
                    } label: {
                        Label("Delete Download", systemImage: "trash")
                    }
                }
            } else if let inFlight {
                Button {
                    downloads.cancel(item.id)
                } label: {
                    ZStack {
                        if inFlight.expected > 0 {
                            ProgressView(value: inFlight.fraction)
                                .progressViewStyle(.circular)
                        } else {
                            ProgressView().progressViewStyle(.circular)
                        }
                        Image(systemName: "stop.fill")
                            .font(.system(size: 8))
                    }
                    .frame(width: 22, height: 22)
                }
            } else {
                Button {
                    downloads.download(item)
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.title2)
                }
                .disabled(!item.canDownload)
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.appAccent)
    }
}

// MARK: - Downloads screen

/// Everything saved on the device: share it onwards, or clear it out.
struct DownloadsView: View {
    @ObservedObject private var downloads = FileDownloadManager.shared

    var body: some View {
        List {
            if !downloads.active.isEmpty {
                Section("Downloading") {
                    ForEach(downloads.active.values.sorted { $0.filename < $1.filename }) { download in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(download.filename)
                                .font(.subheadline)
                                .lineLimit(1)
                            if let error = download.error {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            } else {
                                ProgressView(value: download.fraction)
                                    .tint(Color.appAccent)
                                Text(download.progressLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                downloads.cancel(download.id)
                            } label: {
                                Label("Cancel", systemImage: "xmark")
                            }
                        }
                    }
                }
            }

            Section {
                if downloads.saved.isEmpty {
                    Text("No files saved to this device")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(downloads.saved) { file in
                        SavedFileRow(file: file)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    downloads.delete(file)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
            } header: {
                Text("On This Device")
            } footer: {
                if !downloads.saved.isEmpty {
                    Text("\(downloads.saved.count) files · \(formatBytes(downloads.totalSavedBytes)). Also available in the Files app under Torrent Manager.")
                }
            }
        }
        .navigationTitle("Downloads")
        .inlineTitle()
        .refreshable { downloads.refreshSaved() }
        .onAppear { downloads.refreshSaved() }
    }
}

private struct SavedFileRow: View {
    let file: SavedFile

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: file.kind.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.filename)
                    .font(.subheadline)
                    .lineLimit(2)
                Text(formatBytes(file.size))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            #if os(macOS)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            #endif
            ShareLink(item: file.url) {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(.borderless)
        }
        .foregroundStyle(Color.primary)
    }
}
