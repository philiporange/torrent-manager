/**
 Torrent detail sheet.

 Owns a NavigationStack with a single dismiss button. Shows live stats (the row
 data is re-read from the manager on each poll), start/pause and a menu of
 destructive or queueing actions, label editing, and the torrent's file list
 with inline playback for streamable media.
 */

import SwiftUI

struct TorrentDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var manager = TorrentsManager.shared

    let torrent: Torrent

    @State private var files: TorrentFileList?
    @State private var labels: [String] = []
    @State private var newLabel = ""
    @State private var filesError: String?
    @State private var actionError: String?
    @State private var confirmDeleteData = false
    @State private var confirmRemove = false
    /// Split by presentation: media takes over the screen, documents get a sheet.
    @State private var playbackItem: MediaItem?
    @State private var documentItem: MediaItem?

    /// Live copy from the manager so progress keeps updating while open.
    private var current: Torrent {
        manager.torrents.first { $0.info_hash == torrent.info_hash } ?? torrent
    }

    private var serverId: String? { current.server_id }

    var body: some View {
        NavigationStack {
            List {
                actionsSection
                statsSection
                labelsSection
                filesSection
            }
            .listStyle(.plain)
            .navigationTitle(current.displayName)
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                }
            }
            .task { await loadDetails() }
            .refreshable { await loadDetails() }
            .confirmationDialog("Remove this torrent?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { remove(deleteData: false) }
            }
            .confirmationDialog("Remove torrent and delete its data?",
                                isPresented: $confirmDeleteData, titleVisibility: .visible) {
                Button("Remove & Delete Data", role: .destructive) { remove(deleteData: true) }
            }
            .playbackCover(item: $playbackItem) { item in
                MediaPlayerView(item: item,
                                displayTitle: item.filename,
                                displaySubtitle: current.displayName == item.filename ? "" : current.displayName)
            }
            .sheet(item: $documentItem) { item in
                if item.kind == .book {
                    EPUBReaderView(item: item)
                } else {
                    DocumentViewerView(item: item)
                }
            }
        }
    }

    // MARK: - Sections

    private var actionsSection: some View {
        Section {
            HStack(spacing: 12) {
                if current.is_active == true {
                    Button {
                        Task { await pause() }
                    } label: {
                        Label("Pause", systemImage: "pause")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        Task { await start() }
                    } label: {
                        Label("Start", systemImage: "play")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Menu {
                    Button {
                        queueTransfer()
                    } label: {
                        Label("Download to Server Storage", systemImage: "internaldrive")
                    }
                    .disabled(!current.isFinished)
                    Button(role: .destructive) {
                        confirmRemove = true
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                    Button(role: .destructive) {
                        confirmDeleteData = true
                    } label: {
                        Label("Remove & Delete Data", systemImage: "trash.fill")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .buttonStyle(.bordered)
                .frame(width: 44)
            }
            .listRowSeparator(.hidden)
            if let actionError {
                Text(actionError)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .listRowSeparator(.hidden)
            }
        }
    }

    private var statsSection: some View {
        Section("Details") {
            LabeledRow(label: "Status", value: current.displayStatus)
            LabeledRow(label: "Progress", value: percentText)
            LabeledRow(label: "Size", value: formatBytes(current.size))
            LabeledRow(label: "Downloaded", value: formatBytes(current.downloaded ?? current.bytes_done))
            LabeledRow(label: "Uploaded", value: formatBytes(current.uploaded))
            LabeledRow(label: "Ratio", value: String(format: "%.2f", current.ratio ?? 0))
            LabeledRow(label: "Peers", value: "\(current.peers ?? 0)")
            if let seeds = current.seeds {
                LabeledRow(label: "Seeds", value: "\(seeds)")
            }
            LabeledRow(label: "Server", value: current.server_name ?? "—")
            if let added = formatDateISO(current.added_at) {
                LabeledRow(label: "Added", value: added)
            }
            if current.isFinished, let duration = current.seeding_duration, duration > 0 {
                LabeledRow(label: "Seeded", value: formatDuration(duration))
            }
            LabeledRow(label: "Info Hash", value: current.info_hash, mono: true)
        }
    }

    private var percentText: String {
        if current.isTransferring, let transferProgress = current.transfer?.progress {
            return "\(Int(transferProgress))% transferred"
        }
        return String(format: "%.1f%%", (current.progress ?? 0) * 100)
    }

    private var labelsSection: some View {
        Section("Labels") {
            if labels.isEmpty {
                Text("No labels")
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(labels, id: \.self) { label in
                            LabelChip(label: label) {
                                removeLabel(label)
                            }
                        }
                    }
                }
                .listRowSeparator(.hidden)
                .padding(.vertical, 2)
            }
            HStack {
                TextField("Add label", text: $newLabel)
                    .onSubmit(addLabel)
                Button("Add", action: addLabel)
                    .disabled(newLabel.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    @ViewBuilder
    private var filesSection: some View {
        Section("Files") {
            if let filesError {
                Text(filesError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            } else if let files {
                if files.files.isEmpty {
                    Text("No files")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(files.files) { file in
                        FileRow(file: file,
                                onOpen: { open(file, in: files) },
                                item: files.mediaItem(for: file))
                            .listRowSeparator(.hidden)
                    }
                }
            } else {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowSeparator(.hidden)
            }
        }
    }

    // MARK: - Loading

    private func loadDetails() async {
        guard let serverId else { return }
        do {
            let fileResponse = try await APIClient.shared.torrentFiles(current.info_hash, serverId: serverId)
            files = fileResponse
            filesError = nil
            labels = (try? await APIClient.shared.labels(current.info_hash, serverId: serverId)) ?? []
        } catch {
            filesError = error.localizedDescription
        }
    }

    // MARK: - Opening files

    /// Send each file to the viewer that suits it: player, reader or document.
    private func open(_ file: TorrentFile, in list: TorrentFileList) {
        let item = list.mediaItem(for: file)
        guard item.canOpen else {
            actionError = "There is no way to open this file from the server."
            return
        }
        if item.kind.isPlayable {
            playbackItem = item
        } else {
            documentItem = item
        }
    }

    // MARK: - Actions

    private func start() async {
        guard let serverId else { return }
        do {
            try await APIClient.shared.startTorrent(current.info_hash, serverId: serverId)
            await manager.refresh()
        } catch { actionError = error.localizedDescription }
    }

    private func pause() async {
        guard let serverId else { return }
        do {
            try await APIClient.shared.stopTorrent(current.info_hash, serverId: serverId)
            await manager.refresh()
        } catch { actionError = error.localizedDescription }
    }

    private func queueTransfer() {
        guard let serverId else { return }
        Task {
            do {
                try await APIClient.shared.queueTransfer(infoHash: current.info_hash, serverId: serverId)
                actionError = nil
            } catch { actionError = error.localizedDescription }
        }
    }

    private func remove(deleteData: Bool) {
        guard let serverId else { return }
        Task {
            do {
                try await APIClient.shared.deleteTorrent(current.info_hash, serverId: serverId,
                                                         deleteData: deleteData)
                await manager.refresh()
                dismiss()
            } catch { actionError = error.localizedDescription }
        }
    }

    private func addLabel() {
        let label = newLabel.trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, let serverId else { return }
        newLabel = ""
        Task {
            do { labels = try await APIClient.shared.addLabel(label, infoHash: current.info_hash, serverId: serverId) }
            catch { actionError = error.localizedDescription }
        }
    }

    private func removeLabel(_ label: String) {
        guard let serverId else { return }
        Task {
            do { labels = try await APIClient.shared.removeLabel(label, infoHash: current.info_hash, serverId: serverId) }
            catch { actionError = error.localizedDescription }
        }
    }
}

// MARK: - Rows

/// Simple label/value stat row.
struct LabeledRow: View {
    let label: String
    let value: String
    var mono = false

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .foregroundStyle(mono ? .secondary : .primary)
                .font(mono ? .caption.monospaced() : .body)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.subheadline)
    }
}

/// Removable label chip.
struct LabelChip: View {
    let label: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption.weight(.medium))
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.appAccent.opacity(0.15))
        .foregroundStyle(Color.appAccent)
        .clipShape(Capsule())
    }
}

/**
 One file row.

 Anything the app can open — video, audio, books, PDFs, images, text — gets an
 action button suited to it, plus a resume indicator when the file was partly
 played or read before. The trailing control saves the file to the device and
 then shares it onwards.
 */
struct FileRow: View {
    let file: TorrentFile
    let onOpen: () -> Void

    /// The resolved item backs both the resume indicator and the download
    /// control, which need the same identity the players write under.
    let item: MediaItem

    private var kind: MediaKind { item.kind }
    private var progress: Double? {
        guard kind.isPlayable else { return nil }
        return PlaybackProgressStore.fraction(for: item.resumeKey)
    }

    var body: some View {
        HStack(spacing: 8) {
            if item.canOpen {
                Button(action: onOpen) {
                    fileSummary
                }
                .buttonStyle(.plain)
            } else {
                fileSummary
            }
            FileDownloadButton(item: item)
        }
        .padding(.vertical, 2)
    }

    /**
     The open target deliberately excludes the trailing download control.

     Nesting that control inside a row-sized `Button` made SwiftUI route its
     gesture and disabled state through the parent. In particular, files the
     app cannot preview could not be saved even when they had a download URL.
     */
    private var fileSummary: some View {
        HStack(spacing: 12) {
            Image(systemName: kind.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.filename)
                    .font(.subheadline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(formatBytes(file.size))
                    if let progress, progress > 0.01 {
                        Text("· \(Int(progress * 100))% played")
                            .foregroundStyle(Color.appAccent)
                    } else if kind.isPlayable, item.route == .transcode {
                        Text("· converts on play")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if item.canOpen {
                Image(systemName: kind.actionImage)
                    .font(.title2)
                    .foregroundStyle(Color.appAccent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
