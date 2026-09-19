/**
 Audio playback engine, shared across the app.

 Audio outlives the screen that started it: the library here is mostly
 audiobooks, so playback continues when the sheet is dismissed, when the app is
 backgrounded and when the device locks. That means one long-lived AVPlayer
 owned here rather than one per view, wired to the system's Now Playing centre
 so the lock screen and Control Centre drive it.

 Video does not use this controller — video sessions are modal and die with
 their sheet (aside from Picture in Picture, which AVKit handles itself).

 Positions are remembered per file so a 15-hour audiobook resumes where it was
 left, and finished items reset to the start instead of resuming at the end.
 */

import AVFoundation
import Combine
import Foundation
import MediaPlayer

#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Chapters

struct MediaChapter: Identifiable, Hashable {
    let index: Int
    let title: String
    let start: Double
    let end: Double

    var id: Int { index }
    func contains(_ time: Double) -> Bool { time >= start && time < end }
}

// MARK: - Resume positions

/**
 Remembered playback positions, keyed by server + path.

 Kept in UserDefaults: it is a handful of doubles, and it has to survive the app
 being killed while an audiobook is half-finished. The store is trimmed so a
 large library cannot grow it without bound.
 */
@MainActor
enum PlaybackProgressStore {
    private static let key = "playbackPositions"
    private static let limit = 300

    private struct Entry: Codable {
        var position: Double
        var duration: Double
        var updated: Double
    }

    /// Held in memory because file rows read it while rendering; UserDefaults
    /// is written through, not re-decoded per lookup.
    private static var cache: [String: Entry]?

    private static func load() -> [String: Entry] {
        if let cache { return cache }
        let decoded: [String: Entry]
        if let data = UserDefaults.standard.data(forKey: key),
           let stored = try? JSONDecoder().decode([String: Entry].self, from: data) {
            decoded = stored
        } else {
            decoded = [:]
        }
        cache = decoded
        return decoded
    }

    private static func save(_ entries: [String: Entry]) {
        var entries = entries
        if entries.count > limit {
            let oldest = entries.sorted { $0.value.updated > $1.value.updated }.dropFirst(limit)
            for (key, _) in oldest { entries.removeValue(forKey: key) }
        }
        cache = entries
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// Where to resume, or nil when the file was never played or was finished.
    static func position(for key: String) -> Double? {
        guard let entry = load()[key], entry.position > 5 else { return nil }
        // Within a minute of the end counts as finished; start over instead.
        if entry.duration > 0 && entry.position > entry.duration - 60 { return nil }
        return entry.position
    }

    static func fraction(for key: String) -> Double? {
        guard let entry = load()[key], entry.duration > 0 else { return nil }
        return min(max(entry.position / entry.duration, 0), 1)
    }

    static func record(key: String, position: Double, duration: Double) {
        guard position.isFinite, duration.isFinite else { return }
        var entries = load()
        entries[key] = Entry(position: position, duration: duration, updated: Date().timeIntervalSince1970)
        save(entries)
    }

    static func clear(key: String) {
        var entries = load()
        entries.removeValue(forKey: key)
        save(entries)
    }
}

// MARK: - Controller

@MainActor
final class PlaybackController: NSObject, ObservableObject {
    static let shared = PlaybackController()

    @Published private(set) var item: MediaItem?
    @Published private(set) var title = ""
    @Published private(set) var subtitle = ""
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var chapters: [MediaChapter] = []
    @Published private(set) var artwork: Data?
    @Published private(set) var errorMessage: String?
    /// Snapped to 0.1x steps by `PlaybackSpeed`, so repeated nudges can't drift.
    @Published private(set) var playbackSpeed: Float = PlaybackSpeed.normal
    @Published private(set) var sleepTimerRemaining: TimeInterval?
    /// The option the running sleep timer was started with, for the picker.
    @Published private(set) var sleepTimerMinutes: Int?
    /// Position to return to after a big jump, and when it was recorded.
    @Published private(set) var goBackPosition: TimeInterval?
    @Published private(set) var goBackTimestamp: Date?
    /// Theming pulled out of the cover: accent colour and spectrogram hues.
    @Published private(set) var accentColorHex: String?
    @Published private(set) var spectrumColors: [String] = []

    /**
     Local file playback, used whenever the file has been downloaded.

     AVAudioPlayer rather than AVPlayer, because the spectrogram needs level
     metering and a file on disk to read FFT windows from — streaming gives
     neither. The scrubber falls back to idle bars when this is nil.
     */
    private(set) var audioPlayer: AVAudioPlayer?
    private(set) var currentAudioFilePath: String?

    private var sleepTimer: Timer?
    private var localTicker: Timer?
    private var meteringEnabled = false
    private lazy var playbackEndDelegate = LocalPlaybackDelegate(controller: self)
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var itemObservers: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var lastRecorded: Double = 0
    private var remoteCommandsConfigured = false

    private override init() {
        super.init()
        let stored = UserDefaults.standard.object(forKey: "playbackSpeed") as? Float
        playbackSpeed = PlaybackSpeed.restored(from: stored)
    }

    // MARK: Loading

    /**
     Start (or resume) playback of an audio file.

     Re-selecting what is already loaded does nothing, so reopening the screen
     from the mini player neither restarts the book nor overrides a pause.

     Playback starts before metadata finishes loading: reading chapter markers
     out of a 15-hour M4B over HTTP takes a moment, and the resume position is
     local, so there is nothing to wait for. Chapters, artwork and duration fill
     in behind it.

     `fallbackDuration` covers HLS renditions, where a growing EVENT playlist
     has no duration of its own but the transcoder reported the source's length.
     */
    func play(_ item: MediaItem, title: String, subtitle: String = "", url: URL,
              fallbackDuration: Double? = nil, resume: Bool = true) {
        // Reopening the screen for what is already loaded must not restart it,
        // and must not override a deliberate pause.
        if self.item?.id == item.id, player != nil { return }

        stop(persist: true)

        self.item = item
        self.title = title
        self.subtitle = subtitle
        self.errorMessage = nil
        self.isLoading = true
        self.currentTime = 0
        self.duration = 0
        self.chapters = []
        self.artwork = nil

        configureAudioSession()
        configureRemoteCommands()

        // Prefer a downloaded copy: it plays without the network and, unlike a
        // stream, can drive the spectrogram.
        let localURL = FileDownloadManager.shared.savedURL(for: item)
        let assetURL: URL
        if let localURL, startLocalPlayback(url: localURL) {
            assetURL = localURL
        } else {
            startStreamingPlayback(url: url)
            assetURL = url
        }

        // A local file already reported its own length; the fallback is only for
        // streams, which have none until the metadata load lands.
        if duration <= 0 { duration = fallbackDuration ?? 0 }
        if resume, let position = PlaybackProgressStore.position(for: item.resumeKey) {
            seekBackend(to: position)
            currentTime = position
            lastRecorded = position
        }
        isLoading = false
        resumePlayback()

        let asset = AVURLAsset(url: assetURL, options: assetURL.isFileURL ? [:] :
                                ["AVURLAssetHTTPHeaderFieldsKey": APIConfig.authHeaders])
        loadTask = Task { [weak self] in
            let details = await MediaMetadata.load(from: asset, artworkURL: item.artworkURL)
            guard let self, !Task.isCancelled, self.item?.id == item.id else { return }

            if details.duration > 0 { self.duration = details.duration }
            self.chapters = details.chapters
            self.artwork = details.artwork
            if details.artwork == nil, let artworkURL = item.artworkURL {
                self.artwork = await MediaMetadata.fetchArtwork(from: artworkURL)
            }
            if self.title.isEmpty { self.title = details.title ?? item.filename }
            if self.subtitle.isEmpty, let author = details.artist { self.subtitle = author }
            self.updateNowPlaying()
            self.deriveCoverColors()
        }
    }

    /// Returns false when the file cannot be opened locally, so the caller can
    /// fall back to streaming.
    private func startLocalPlayback(url: URL) -> Bool {
        guard let local = try? AVAudioPlayer(contentsOf: url) else { return false }
        local.delegate = playbackEndDelegate
        local.enableRate = true
        local.rate = playbackSpeed
        local.isMeteringEnabled = meteringEnabled
        local.prepareToPlay()
        audioPlayer = local
        currentAudioFilePath = url.path
        duration = local.duration
        startLocalTicker()
        return true
    }

    private func startStreamingPlayback(url: URL) {
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": APIConfig.authHeaders])
        let playerItem = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: playerItem)
        player.allowsExternalPlayback = true
        self.player = player
        observe(player: player, item: playerItem)
    }

    /// Local playback has no periodic observer of its own; poll the player often
    /// enough for a smooth playhead and spectrogram.
    private func startLocalTicker() {
        localTicker?.invalidate()
        localTicker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let local = self.audioPlayer, local.isPlaying else { return }
                self.handleTick(local.currentTime)
            }
        }
    }

    private func observe(player: AVPlayer, item: AVPlayerItem) {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                self?.handleTick(time.seconds)
            }
        }

        itemObservers = Self.makeObservers(player: player, item: item, controller: self)

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isPlaying = false
                if let key = self.item?.resumeKey { PlaybackProgressStore.clear(key: key) }
            }
        }
    }

    /// KVO fires on whichever queue AVFoundation happened to change the value
    /// on, so — like the remote commands — these observers are formed outside
    /// the actor and hop back onto it.
    private nonisolated static func makeObservers(player: AVPlayer, item: AVPlayerItem,
                                                  controller: PlaybackController) -> [NSKeyValueObservation] {
        [
            item.observe(\.status, options: [.new]) { [weak controller] item, _ in
                guard let controller, item.status == .failed else { return }
                let failure = item.error?.localizedDescription ?? "This file could not be played"
                Task { @MainActor in controller.reportPlaybackFailure(failure) }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak controller] player, _ in
                guard let controller else { return }
                let playing = player.timeControlStatus == .playing
                Task { @MainActor in controller.reportPlayingState(playing) }
            },
        ]
    }

    fileprivate func reportPlaybackFailure(_ message: String) {
        errorMessage = message
        isLoading = false
        isPlaying = false
    }

    fileprivate func reportPlayingState(_ playing: Bool) {
        isPlaying = playing
        updateNowPlaying()
    }

    fileprivate func handlePlaybackEnded() {
        isPlaying = false
        localTicker?.invalidate()
        localTicker = nil
        if let key = item?.resumeKey { PlaybackProgressStore.clear(key: key) }
        updateNowPlaying()
    }

    private func handleTick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        currentTime = seconds
        if duration <= 0, let itemDuration = player?.currentItem?.duration.seconds, itemDuration.isFinite {
            duration = itemDuration
        }
        // Persist sparingly: a periodic observer fires twice a second.
        if abs(seconds - lastRecorded) > 5, let key = item?.resumeKey {
            lastRecorded = seconds
            PlaybackProgressStore.record(key: key, position: seconds, duration: duration)
        }
        updateNowPlayingTime()
    }

    // MARK: Transport

    func resumePlayback() {
        configureAudioSession()
        if let local = audioPlayer {
            // An interruption can leave the session inactive; reactivating first
            // means play() actually starts audio instead of failing silently.
            local.rate = playbackSpeed
            guard local.play() else {
                isPlaying = false
                updateNowPlaying()
                return
            }
            startLocalTicker()
        } else if let player {
            player.play()
            // play() resets the rate, so reapply the chosen speed after it.
            if playbackSpeed != 1 { player.rate = playbackSpeed }
        } else {
            return
        }
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        // The ticker is stopped in the background, so the last known position can
        // be stale by the time a lock-screen pause arrives.
        syncCurrentTime()
        audioPlayer?.pause()
        player?.pause()
        localTicker?.invalidate()
        localTicker = nil
        isPlaying = false
        persistPosition()
        updateNowPlaying()
    }

    func togglePlayPause() {
        isPlaying ? pause() : resumePlayback()
    }

    // MARK: Speed

    @discardableResult
    func setPlaybackSpeed(_ requestedSpeed: Float) -> Float {
        playbackSpeed = PlaybackSpeed.normalized(requestedSpeed)
        applySpeed()
        return playbackSpeed
    }

    @discardableResult
    func adjustPlaybackSpeed(by stepCount: Int) -> Float {
        playbackSpeed = PlaybackSpeed.adjusted(playbackSpeed, by: stepCount)
        applySpeed()
        return playbackSpeed
    }

    private func applySpeed() {
        audioPlayer?.rate = playbackSpeed
        if isPlaying { player?.rate = playbackSpeed }
        UserDefaults.standard.set(playbackSpeed, forKey: "playbackSpeed")
        updateNowPlaying()
    }

    // MARK: Seeking

    /// Skips are scaled by speed, so 30 seconds at 2x covers a minute of book.
    func skipForward(seconds: TimeInterval = 30) {
        seek(to: min(currentTime + seconds * Double(playbackSpeed), duration))
    }

    func skipBackward(seconds: TimeInterval = 30) {
        seek(to: max(0, currentTime - seconds * Double(playbackSpeed)))
    }

    func skip(_ interval: Double) {
        interval >= 0 ? skipForward(seconds: interval) : skipBackward(seconds: -interval)
    }

    func seek(to seconds: Double) {
        let clamped = max(0, duration > 0 ? min(seconds, duration - 0.5) : seconds)
        recordJumpIfNeeded(from: currentTime, to: clamped)
        seekBackend(to: clamped)
        currentTime = clamped
        persistPosition()
        updateNowPlayingTime()
    }

    private func seekBackend(to seconds: Double) {
        if let local = audioPlayer {
            local.currentTime = min(seconds, max(0, local.duration))
        } else if let player {
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    /// Re-read the position from the backend — the ticker doesn't run in the
    /// background, so `currentTime` is stale after any background playback.
    func syncCurrentTime() {
        if let local = audioPlayer, local.currentTime.isFinite {
            currentTime = local.currentTime
        } else if let time = player?.currentTime().seconds, time.isFinite {
            currentTime = time
        }
    }

    /// Metering costs battery, so it is only on while the player screen (and its
    /// spectrogram) is visible.
    func setMeteringEnabled(_ enabled: Bool) {
        meteringEnabled = enabled
        audioPlayer?.isMeteringEnabled = enabled
    }

    // MARK: Go back

    /// Records the position before a jump of more than five minutes, so a
    /// knocked scrubber can be undone.
    private func recordJumpIfNeeded(from oldPosition: TimeInterval, to newPosition: TimeInterval) {
        guard abs(newPosition - oldPosition) >= 300 else { return }
        // Keep the original position if an unexpired one is already recorded.
        if goBackAvailable {
            goBackTimestamp = Date()
            return
        }
        goBackPosition = oldPosition
        goBackTimestamp = Date()
    }

    var goBackAvailable: Bool {
        guard let goBackTimestamp, goBackPosition != nil else { return false }
        return Date().timeIntervalSince(goBackTimestamp) < 60
    }

    func goBack() {
        guard let position = goBackPosition else { return }
        goBackPosition = nil
        goBackTimestamp = nil
        seekBackend(to: position)
        currentTime = position
        persistPosition()
        updateNowPlayingTime()
    }

    func stop(persist: Bool = true) {
        loadTask?.cancel()
        loadTask = nil
        cancelSleepTimer()
        if persist { persistPosition() }
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        itemObservers.forEach { $0.invalidate() }
        itemObservers = []
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        localTicker?.invalidate()
        localTicker = nil
        audioPlayer?.stop()
        audioPlayer = nil
        currentAudioFilePath = nil
        player?.pause()
        player = nil
        item = nil
        title = ""
        subtitle = ""
        isPlaying = false
        isLoading = false
        currentTime = 0
        duration = 0
        chapters = []
        artwork = nil
        accentColorHex = nil
        spectrumColors = []
        goBackPosition = nil
        goBackTimestamp = nil
        lastRecorded = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: Cover colours

    /**
     Derive the player's theming from the cover.

     The accent comes from the artwork's prominent colours, skipping anything too
     dark or too light to read against the blurred background; the spectrum hues
     colour the spectrogram's bars. Both are computed off the main thread.
     */
    private func deriveCoverColors() {
        guard let artwork, let image = PlatformImage(data: artwork) else {
            accentColorHex = nil
            spectrumColors = []
            return
        }
        guard let cgImage = image.cgImageForAnalysis else { return }

        Task { [weak self] in
            let derived = await Task.detached(priority: .utility) { () -> (accent: String?, spectrum: [String]) in
                let hues = ColorSpectrum.dominantHues(image: cgImage, n: 5).map(\.hex)
                let palette = ProminentColorsOKLab.extract(from: cgImage, colorCount: 5).palette
                // Mid-luminance colours read naturally against both the
                // lightened and darkened versions of the background.
                let accent = palette.first { $0.luminance > 0.2 && $0.luminance < 0.75 } ?? palette.first
                return (accent?.hex, hues)
            }.value
            guard let self else { return }
            self.accentColorHex = derived.accent
            self.spectrumColors = derived.spectrum
        }
    }

    private func persistPosition() {
        guard let key = item?.resumeKey, currentTime > 0 else { return }
        PlaybackProgressStore.record(key: key, position: currentTime, duration: duration)
    }

    // MARK: Sleep timer

    /// Counts down every second so the player can show the time remaining.
    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        sleepTimerRemaining = TimeInterval(minutes * 60)
        sleepTimerMinutes = minutes
        // Scheduled timers fire on the main run loop, which is the main actor's
        // executor — the invalidation path goes through cancelSleepTimer() so
        // the timer itself never crosses isolation.
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let remaining = self.sleepTimerRemaining else { return }
                if remaining <= 1 {
                    self.pause()
                    self.cancelSleepTimer()
                } else {
                    self.sleepTimerRemaining = remaining - 1
                }
            }
        }
    }

    func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerRemaining = nil
        sleepTimerMinutes = nil
    }

    // MARK: Chapters

    var currentChapter: MediaChapter? {
        chapters.last { $0.start <= currentTime }
    }

    var currentChapterIndex: Int {
        currentChapter?.index ?? 0
    }

    func seekToChapter(_ index: Int) {
        guard chapters.indices.contains(index) else { return }
        seek(to: chapters[index].start)
    }

    func nextChapter() {
        guard let next = chapters.first(where: { $0.start > currentTime + 1 }) else { return }
        seek(to: next.start)
    }

    func previousChapter() {
        // Mirror the physical-media convention: rewind to the start of the
        // current chapter first, and only step back on a second press.
        let current = currentChapter
        if let current, currentTime - current.start > 3 {
            seek(to: current.start)
        } else if let previous = chapters.last(where: { $0.start < (current?.start ?? currentTime) - 1 }) {
            seek(to: previous.start)
        } else {
            seek(to: 0)
        }
    }

    func skipToAdjacentChapter(forward: Bool) {
        guard !chapters.isEmpty else {
            skip(forward ? 30 : -30)
            return
        }
        forward ? nextChapter() : previousChapter()
    }

    // MARK: System integration

    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // .spokenAudio gets audiobook-appropriate behaviour from the system
        // (e.g. pausing rather than ducking for navigation prompts).
        try? session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
        try? session.setActive(true)
        #endif
    }

    private func configureRemoteCommands() {
        guard !remoteCommandsConfigured else { return }
        remoteCommandsConfigured = true
        Self.installRemoteCommands(for: self)
    }

    /**
     Install the lock screen and Control Centre handlers.

     Nonisolated on purpose. MediaPlayer invokes these on its own queues, and a
     handler closure formed inside an actor-isolated method would carry an
     isolation check that traps when that happens — so each handler is formed
     outside the actor and hops back onto it to do the work.
     */
    private nonisolated static func installRemoteCommands(for controller: PlaybackController) {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak controller] _ in
            guard let controller else { return .commandFailed }
            Task { @MainActor in controller.resumePlayback() }
            return .success
        }
        center.pauseCommand.addTarget { [weak controller] _ in
            guard let controller else { return .commandFailed }
            Task { @MainActor in controller.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak controller] _ in
            guard let controller else { return .commandFailed }
            Task { @MainActor in controller.togglePlayPause() }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak controller] _ in
            guard let controller else { return .commandFailed }
            Task { @MainActor in controller.skip(30) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak controller] _ in
            guard let controller else { return .commandFailed }
            Task { @MainActor in controller.skip(-15) }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak controller] _ in
            guard let controller else { return .commandFailed }
            Task { @MainActor in controller.skipToAdjacentChapter(forward: true) }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak controller] _ in
            guard let controller else { return .commandFailed }
            Task { @MainActor in controller.skipToAdjacentChapter(forward: false) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak controller] event in
            guard let controller, let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in controller.seek(to: position) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard item != nil else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentChapter?.title ?? title,
            MPMediaItemPropertyArtist: subtitle.isEmpty ? title : subtitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackSpeed) : 0,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if !title.isEmpty { info[MPMediaItemPropertyAlbumTitle] = title }
        if let artwork, let item = Self.artworkItem(from: artwork) {
            info[MPMediaItemPropertyArtwork] = item
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /**
     Wrap cover art for the Now Playing centre.

     Deliberately built outside the actor: MediaPlayer calls the request handler
     on its own queue when it renders the lock screen, and a closure formed
     inside an actor-isolated method carries an isolation check that traps
     there. Same reasoning as `installRemoteCommands`.
     */
    private nonisolated static func artworkItem(from data: Data) -> MPMediaItemArtwork? {
        guard let image = PlatformImage(data: data) else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func updateNowPlayingTime() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(playbackSpeed) : 0
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let chapterTitle = currentChapter?.title { info[MPMediaItemPropertyTitle] = chapterTitle }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

// MARK: - Local playback end

/// Separate delegate object: AVAudioPlayer's callbacks arrive on the audio
/// queue, and a delegate method on the actor-isolated controller would carry an
/// isolation check that traps there.
private final class LocalPlaybackDelegate: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    weak var controller: PlaybackController?

    init(controller: PlaybackController) {
        self.controller = controller
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak controller] in controller?.handlePlaybackEnded() }
    }
}

// MARK: - Image helpers

extension PlatformImage {
    /// CGImage for colour analysis, however the platform stores it.
    var cgImageForAnalysis: CGImage? {
        #if canImport(UIKit)
        return cgImage
        #else
        var rect = CGRect(origin: .zero, size: size)
        return cgImage(forProposedRect: &rect, context: nil, hints: nil)
        #endif
    }
}

// MARK: - Metadata loading

// `PlatformImage` (UIImage/NSImage) comes from ProminentColorOKLab.swift.

/**
 Asset metadata used by the audio UI.

 M4B audiobooks carry everything worth showing — title, author, cover art and a
 full chapter list — so the app reads it straight off the asset instead of
 asking the server for it.
 */
struct MediaMetadata: Sendable {
    var duration: Double = 0
    var title: String?
    var artist: String?
    var artwork: Data?
    var chapters: [MediaChapter] = []

    static func load(from asset: AVURLAsset, artworkURL: URL?) async -> MediaMetadata {
        var result = MediaMetadata()

        if let duration = try? await asset.load(.duration), duration.seconds.isFinite {
            result.duration = max(0, duration.seconds)
        }

        if let metadata = try? await asset.load(.commonMetadata) {
            for entry in metadata {
                switch entry.commonKey {
                case .commonKeyTitle:
                    result.title = try? await entry.load(.stringValue)
                case .commonKeyArtist, .commonKeyAuthor:
                    if result.artist == nil { result.artist = try? await entry.load(.stringValue) }
                case .commonKeyArtwork:
                    result.artwork = try? await entry.load(.dataValue)
                default:
                    break
                }
            }
        }

        let languages = Locale.preferredLanguages
        if let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: languages) {
            var chapters: [MediaChapter] = []
            for (index, group) in groups.enumerated() {
                let titleItem = group.items.first { $0.commonKey == .commonKeyTitle }
                let title = (try? await titleItem?.load(.stringValue)) ?? nil
                let start = group.timeRange.start.seconds
                let end = group.timeRange.end.seconds
                guard start.isFinite else { continue }
                chapters.append(MediaChapter(
                    index: index,
                    title: title ?? "Chapter \(index + 1)",
                    start: start,
                    end: end.isFinite ? end : start
                ))
            }
            result.chapters = chapters
        }

        return result
    }

    /// Sibling cover image, for files whose metadata carries no artwork.
    static func fetchArtwork(from url: URL) async -> Data? {
        var request = URLRequest(url: url)
        for (field, value) in APIConfig.authHeaders { request.setValue(value, forHTTPHeaderField: field) }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              PlatformImage(data: data) != nil else { return nil }
        return data
    }
}
