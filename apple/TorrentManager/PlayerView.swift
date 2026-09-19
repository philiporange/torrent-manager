/**
 Media playback screens.

 `MediaPlayerView` is the single entry point: it works out how the file has to
 reach AVFoundation, prepares a server-side HLS rendition when the container is
 one AVFoundation cannot open, then hands off to the video stage or the audio
 screen.

 Video runs on its own player inside the sheet — closing it ends playback, apart
 from Picture in Picture, which AVKit keeps alive. Audio is handed to the shared
 `PlaybackController` so it survives dismissal, backgrounding and lock.
 */

import AVFoundation
import AVKit
import SwiftUI

// MARK: - Stream preparation

/// Progress of getting a playable URL for one file.
enum StreamPreparation {
    case idle
    case preparing(status: String, fraction: Double?)
    case ready(url: URL, duration: Double?)
    case failed(message: String, needsTransfer: Bool)

    var readyURL: URL? {
        if case .ready(let url, _) = self { return url }
        return nil
    }
}

// MARK: - Entry point

struct MediaPlayerView: View {
    @Environment(\.dismiss) private var dismiss

    let item: MediaItem
    var displayTitle: String?
    var displaySubtitle: String = ""

    @State private var preparation: StreamPreparation = .idle
    @State private var transcodeFraction: Double?
    @State private var progressTask: Task<Void, Never>?

    private var title: String { displayTitle ?? item.filename }

    var body: some View {
        content
            .task { await prepare() }
            .onDisappear { progressTask?.cancel() }
    }

    /// The audio screen brings its own full-bleed chrome (blurred cover, close
    /// chevron), so it is presented without a navigation bar; everything else
    /// gets the standard sheet framing.
    @ViewBuilder
    private var content: some View {
        if case .ready(let url, let duration) = preparation, item.kind != .video {
            AudioPlayerScreen(item: item, url: url, title: title,
                              subtitle: displaySubtitle, knownDuration: duration)
        } else {
            NavigationStack {
                Group {
                    switch preparation {
                    case .idle:
                        preparingView(status: "Opening…", fraction: nil)
                    case .preparing(let status, let fraction):
                        preparingView(status: status, fraction: fraction)
                    case .failed(let message, let needsTransfer):
                        failureView(message: message, needsTransfer: needsTransfer)
                    case .ready(let url, let duration):
                        VideoStage(item: item, url: url, title: title,
                                   knownDuration: duration, transcodeFraction: transcodeFraction)
                    }
                }
                .navigationTitle(title)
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
            }
        }
    }

    // MARK: States

    private func preparingView(status: String, fraction: Double?) -> some View {
        VStack(spacing: 16) {
            ProgressView(value: fraction.map { min(max($0, 0.02), 1) })
                .progressViewStyle(.circular)
            Text(status)
                .font(.callout)
                .foregroundStyle(.secondary)
            if let fraction {
                Text("\(Int(fraction * 100))% converted")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failureView(message: String, needsTransfer: Bool) -> some View {
        ContentUnavailableView {
            Label("Can't Play This File", systemImage: "play.slash")
        } description: {
            VStack(spacing: 8) {
                Text(message)
                if needsTransfer {
                    Text("This format has to be converted by the server, which can only read files stored on it. Download the torrent to server storage first.")
                        .font(.footnote)
                }
            }
        } actions: {
            if needsTransfer {
                Button("Download to Server Storage") {
                    Task {
                        try? await APIClient.shared.queueTransfer(infoHash: item.infoHash, serverId: item.serverID)
                        dismiss()
                    }
                }
            }
        }
    }

    // MARK: Preparation

    private func prepare() async {
        guard case .idle = preparation else { return }

        if item.route == .direct, let url = item.downloadURL {
            preparation = .ready(url: url, duration: nil)
            return
        }

        guard let streamPath = item.streamPath else {
            preparation = .failed(message: "The server offers no stream for this file.", needsTransfer: false)
            return
        }

        preparation = .preparing(status: "Preparing stream…", fraction: nil)
        do {
            let job = try await APIClient.shared.startStream(path: streamPath)
            guard let playlist = job.playlistURL else {
                preparation = .failed(message: "The server returned an unusable stream URL.", needsTransfer: false)
                return
            }

            followTranscodeProgress(jobID: job.job_id)

            let ready = await APIClient.shared.waitForPlaylist(playlist)
            guard ready else {
                preparation = .failed(message: "The stream did not start in time. The server may still be converting it — try again in a moment.",
                                      needsTransfer: false)
                return
            }
            preparation = .ready(url: playlist, duration: job.knownDuration)
        } catch let error as APIError {
            // A 404/400 here means the file is not on the server's own storage,
            // which is the only place the transcoder can read from.
            let needsTransfer: Bool
            if case .httpError(let code, _) = error { needsTransfer = code == 404 || code == 400 } else { needsTransfer = false }
            preparation = .failed(message: error.localizedDescription, needsTransfer: needsTransfer)
        } catch {
            preparation = .failed(message: error.localizedDescription, needsTransfer: false)
        }
    }

    /// Poll the job so the UI can show how much is watchable — an EVENT playlist
    /// only lets you seek into the part that has already been converted.
    private func followTranscodeProgress(jobID: String) {
        progressTask?.cancel()
        progressTask = Task {
            while !Task.isCancelled {
                guard let info = try? await APIClient.shared.streamInfo(jobID: jobID, serverID: item.serverID) else { return }
                transcodeFraction = info.isFinished ? nil : info.fraction
                if case .preparing = preparation {
                    // A job that dies before writing a playlist would otherwise
                    // leave the screen spinning until the wait times out.
                    if let failure = info.failure {
                        preparation = .failed(message: failure, needsTransfer: false)
                        return
                    }
                    preparation = .preparing(status: "Converting on the server…", fraction: info.fraction)
                }
                if info.isFinished || info.failure != nil { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

// MARK: - Video

/**
 Video playback with the system player UI.

 AVPlayerViewController brings the full transport: scrubbing with thumbnails,
 AirPlay routing, Picture in Picture, subtitle and audio track menus. Position
 is remembered per file, like audio, so a half-watched episode resumes.
 */
private struct VideoStage: View {
    let item: MediaItem
    let url: URL
    let title: String
    let knownDuration: Double?
    let transcodeFraction: Double?

    @State private var player: AVPlayer?
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if let player {
                SystemVideoPlayer(player: player)
                    .ignoresSafeArea(edges: .bottom)
            }
            if let transcodeFraction, transcodeFraction < 1 {
                transcodeBanner(transcodeFraction)
            }
        }
        .onAppear { start() }
        .onDisappear { stop() }
    }

    private func transcodeBanner(_ fraction: Double) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(.white)
            Text("Converting on the server — \(Int(fraction * 100))% available")
                .font(.caption)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.black.opacity(0.6), in: Capsule())
        .padding(.top, 8)
    }

    private func start() {
        // Pausing any running audiobook avoids two things playing at once.
        PlaybackController.shared.pause()

        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": APIConfig.authHeaders])
        let playerItem = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: playerItem)
        player.allowsExternalPlayback = true
        self.player = player

        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif

        if let resume = PlaybackProgressStore.position(for: item.resumeKey) {
            player.seek(to: CMTime(seconds: resume, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()

        saveTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                record()
            }
        }
    }

    private func record() {
        guard let player, let current = player.currentItem else { return }
        let position = player.currentTime().seconds
        let total = current.duration.seconds.isFinite ? current.duration.seconds : (knownDuration ?? 0)
        guard position.isFinite, position > 0 else { return }
        PlaybackProgressStore.record(key: item.resumeKey, position: position, duration: total)
    }

    private func stop() {
        record()
        saveTask?.cancel()
        saveTask = nil
        player?.pause()
        player = nil
    }
}

/// The platform's own player view: PiP and AirPlay on iOS, floating controls on macOS.
private struct SystemVideoPlayer {
    let player: AVPlayer
}

#if os(iOS)
extension SystemVideoPlayer: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.videoGravity = .resizeAspect
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}
#else
extension SystemVideoPlayer: NSViewRepresentable {
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
#endif

// MARK: - Mini player

/**
 Persistent bar shown while audio is loaded, so browsing the library does not
 stop the book. Tapping it reopens the full screen.
 */
struct MiniPlayerBar: View {
    @ObservedObject private var controller = PlaybackController.shared
    @State private var showFullPlayer = false

    var body: some View {
        if let item = controller.item {
            HStack(spacing: 12) {
                thumbnail
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.currentChapter?.title ?? controller.title)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                    Text(controller.subtitle.isEmpty ? controller.title : controller.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { controller.skip(-15) } label: {
                    Image(systemName: "gobackward.15")
                }
                Button { controller.togglePlayPause() } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 22)
                }
                Button { controller.stop() } label: {
                    Image(systemName: "xmark")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.appAccent)
            .padding(.horizontal, 14)
            .overlay(alignment: .bottom) {
                ProgressView(value: controller.duration > 0 ? controller.currentTime / controller.duration : 0)
                    .progressViewStyle(.linear)
                    .tint(Color.appAccent)
                    .scaleEffect(x: 1, y: 0.5, anchor: .bottom)
            }
            .contentShape(Rectangle())
            .onTapGesture { showFullPlayer = true }
            .sheet(isPresented: $showFullPlayer) {
                MediaPlayerView(item: item, displayTitle: controller.title, displaySubtitle: controller.subtitle)
            }
        }
    }

    private var thumbnail: some View {
        Group {
            if let data = controller.artwork, let image = PlatformImage(data: data) {
                #if os(iOS)
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                #else
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                #endif
            } else {
                Image(systemName: "waveform")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 34, height: 34)
        .background(.quaternary)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
