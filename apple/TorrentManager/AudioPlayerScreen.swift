/**
 Immersive audiobook player, ported from the Books app.

 The layout, theming and transport behaviour are that player's: cover art over a
 heavily blurred version of itself (lightened in light mode, darkened in dark),
 an accent colour picked from the artwork's own palette, and the spectrogram
 scrubber from the shared `Spectrogram` package driving mirrored bars coloured by
 the cover's dominant hues.

 The one real difference is where the audio comes from. Books plays files it has
 downloaded; here a file may be streamed straight off the server, and a stream
 offers neither level metering nor a file to read FFT windows from. Downloaded
 files therefore play through AVAudioPlayer and animate the spectrogram; streamed
 ones show the same scrubber with idle bars.
 */

import Spectrogram
import SwiftUI

struct AudioPlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var player = PlaybackController.shared

    let item: MediaItem
    let url: URL
    let title: String
    let subtitle: String
    var knownDuration: Double?

    @State private var showingChapters = false
    @State private var showingSleepTimer = false
    @State private var showingSpeedPicker = false
    @State private var lastSeekTime: Date = .distantPast
    @State private var goBackVisible = false

    private var isDarkMode: Bool { colorScheme == .dark }

    /// Accent extracted from the cover, or the app tint when nothing usable was found.
    private var accentColor: Color {
        guard let hex = player.accentColorHex, let color = Color(hex: hex) else { return .appAccent }
        return color
    }

    private var primaryColor: Color { isDarkMode ? .white : .black }
    private var secondaryColor: Color { isDarkMode ? .white.opacity(0.7) : .black.opacity(0.6) }
    private var tertiaryColor: Color { isDarkMode ? .white.opacity(0.5) : .black.opacity(0.4) }

    private var hasChapters: Bool { player.chapters.count > 1 }

    /// On the Mac the player hugs together as one vertically centred block
    /// instead of pinning to the window's top and bottom edges.
    private var isMacLayout: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    var body: some View {
        ZStack {
            PlayerBackground(imageData: player.artwork, seed: item.id.hashValue)
                .ignoresSafeArea()

            VStack(spacing: 24) {
                coverImage
                    // Clears the close button, which now sits up in the safe
                    // area; this is the Books player's own inset.
                    .padding(.top, isMacLayout ? 0 : 96)
                    .padding(.bottom, 14)
                    .padding(.horizontal, 24)

                VStack(alignment: .leading, spacing: 6) {
                    Text(player.title.isEmpty ? title : player.title)
                        .font(.title)
                        .fontWeight(.bold)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(primaryColor.opacity(0.85))

                    Text(player.subtitle.isEmpty ? subtitle : player.subtitle)
                        .font(.body)
                        .foregroundStyle(secondaryColor.opacity(0.85))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)

                if !isMacLayout {
                    Spacer()
                }

                SpectrogramScrubber(
                    spectrumHexColors: player.spectrumColors,
                    isPlaying: player.isPlaying,
                    currentTime: player.currentTime,
                    duration: max(player.duration, 1),
                    playbackSpeed: player.playbackSpeed,
                    audioPlayer: player.audioPlayer,
                    audioFilePath: player.currentAudioFilePath,
                    onSeek: { throttledSeek(to: $0) },
                    onSeekStart: {},
                    onSeekEnd: { player.seek(to: $0) }
                )
                .padding(.horizontal, 24)

                transportControls

                bottomOptions
            }
            .frame(maxWidth: 520)

            if goBackVisible {
                goBackButton
            }

            // The status bar is hidden here, so the close button sits up in that
            // reclaimed space rather than pushing into the cover.
            VStack {
                HStack {
                    Spacer()
                    closeButton
                }
                // Equal insets from the top and trailing edges.
                .padding(.trailing, 26)
                .padding(.top, 26)
                Spacer()
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .hideStatusBar()
        .onAppear {
            // The layout is a single tall column — cover, titles, scrubber,
            // transport — with no landscape variant, so hold it upright.
            OrientationLock.set(.portrait)
            player.play(item, title: title, subtitle: subtitle, url: url, fallbackDuration: knownDuration)
            // Metering feeds the spectrogram; only pay for it while visible.
            player.setMeteringEnabled(true)
        }
        .onDisappear {
            OrientationLock.set(.free)
            player.setMeteringEnabled(false)
        }
        .onChange(of: scenePhase) { _, newPhase in
            // The ticker doesn't run in the background, so the position is stale
            // on return — including after playback that has since paused, which
            // is why this isn't gated on isPlaying.
            if newPhase == .active { player.syncCurrentTime() }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            updateGoBackVisibility()
        }
        .sheet(isPresented: $showingChapters) {
            ChaptersSheet(chapters: player.chapters, currentIndex: player.currentChapterIndex) { index in
                player.seekToChapter(index)
                showingChapters = false
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingSleepTimer) {
            SleepTimerSheet().presentationDetents([.medium])
        }
        .sheet(isPresented: $showingSpeedPicker) {
            SpeedPickerSheet().presentationDetents([.medium])
        }
    }

    // MARK: - Pieces

    private var coverImage: some View {
        CoverArtView(imageData: player.artwork, seed: item.id.hashValue, cornerRadius: 3)
            .fixedSize(horizontal: false, vertical: true)
            .shadow(color: .black.opacity(0.15), radius: 8, x: 0, y: 4)
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.black.opacity(0.65))
                .frame(width: 58, height: 58)
                .background(.white.opacity(0.35), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private var transportControls: some View {
        HStack(spacing: 36) {
            if hasChapters {
                Button {
                    player.previousChapter()
                } label: {
                    Image(systemName: "backward.end.circle")
                        .font(.largeTitle)
                }
            }

            Button {
                player.skipBackward(seconds: 30)
            } label: {
                Image(systemName: "gobackward.30")
                    .font(.largeTitle)
            }

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 70))
                    .transaction { $0.animation = nil }
            }

            Button {
                player.skipForward(seconds: 30)
            } label: {
                Image(systemName: "goforward.30")
                    .font(.largeTitle)
            }

            if hasChapters {
                Button {
                    player.nextChapter()
                } label: {
                    Image(systemName: "forward.end.circle")
                        .font(.largeTitle)
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(primaryColor.opacity(0.8))
    }

    private var bottomOptions: some View {
        HStack(spacing: 60) {
            if hasChapters {
                Button {
                    showingChapters = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                            .font(.title3)
                        Text("Chapters")
                            .font(.caption2)
                    }
                }
                .foregroundStyle(tertiaryColor)
            }

            Button {
                showingSleepTimer = true
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: player.sleepTimerRemaining != nil ? "moon.fill" : "moon")
                        .font(.title3)
                    Text(player.sleepTimerRemaining.map { formatTimestamp($0) } ?? "Sleep")
                        .font(.caption2)
                }
            }
            .foregroundStyle(player.sleepTimerRemaining != nil ? primaryColor : tertiaryColor)

            Button {
                showingSpeedPicker = true
            } label: {
                VStack(spacing: 4) {
                    Text(formatPlaybackSpeed(player.playbackSpeed))
                        .font(.headline)
                        .fontWeight(.bold)
                    Text("Speed")
                        .font(.caption2)
                }
            }
            .foregroundStyle(player.playbackSpeed != PlaybackSpeed.normal ? primaryColor : tertiaryColor)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 8)
    }

    private var goBackButton: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Button {
                    player.goBack()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.backward")
                        Text("Go back")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(accentColor)
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.2), radius: 4, x: 0, y: 2)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 320)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    // MARK: - Behaviour

    private func updateGoBackVisibility() {
        let shouldShow = player.goBackAvailable
        if shouldShow != goBackVisible {
            withAnimation(.easeInOut(duration: 0.25)) { goBackVisible = shouldShow }
        }
    }

    /// Seek at most twice a second while a drag is in flight; the final position
    /// is committed on release.
    private func throttledSeek(to position: TimeInterval) {
        let now = Date()
        guard now.timeIntervalSince(lastSeekTime) >= 0.5 else { return }
        lastSeekTime = now
        player.seek(to: position)
    }
}

// MARK: - Background

/// Blurred cover with a lightening (light mode) or darkening (dark mode) wash.
struct PlayerBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    let imageData: Data?
    let seed: Int

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let imageData, let image = PlatformImage(data: imageData) {
                    Image(platformImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 60)
                        .scaleEffect(1.3)
                        .clipped()

                    Rectangle()
                        .fill(colorScheme == .dark ? Color.black.opacity(0.5) : Color.white.opacity(0.6))
                } else {
                    colorScheme == .dark ? Color.black : SeededPaleColor.color(for: seed)
                }
            }
        }
    }
}

// MARK: - Cover

/// Square cover art, falling back to a seeded pale panel when a file carries no
/// artwork — the same treatment the Books app gives coverless titles.
struct CoverArtView: View {
    let imageData: Data?
    let seed: Int
    var cornerRadius: CGFloat = 3

    var body: some View {
        ZStack {
            if let imageData, let image = PlatformImage(data: imageData) {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    SeededPaleColor.color(for: seed)
                    Image(systemName: "waveform")
                        .font(.system(size: 56))
                        .foregroundStyle(.black.opacity(0.25))
                }
                .aspectRatio(1, contentMode: .fit)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

/// Deterministic pale colour, so a given file always gets the same placeholder.
enum SeededPaleColor {
    static func color(for seed: Int) -> Color {
        var generator = SeededRandomGenerator(seed: UInt64(bitPattern: Int64(seed)))
        let hue = Double.random(in: 0...1, using: &generator)
        let saturation = Double.random(in: 0.15...0.35, using: &generator)
        let brightness = Double.random(in: 0.82...0.94, using: &generator)
        return Color(hue: hue, saturation: saturation, brightness: brightness)
    }
}

struct SeededRandomGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x4d59_5df4_d0f3_3173 : seed
    }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

// MARK: - Chapters sheet

struct ChaptersSheet: View {
    @Environment(\.dismiss) private var dismiss

    let chapters: [MediaChapter]
    let currentIndex: Int
    let onSelect: (Int) -> Void

    /// Strip a prefix shared by every chapter title ("Chapter 01 - ", "Part 3: ").
    private var commonPrefix: String {
        let titles = chapters.map(\.title)
        guard let first = titles.first, titles.count > 1 else { return "" }
        var prefix = first
        for title in titles.dropFirst() {
            while !title.hasPrefix(prefix) && !prefix.isEmpty {
                prefix = String(prefix.dropLast())
            }
        }
        // Only strip at a word boundary, and never so much that titles go empty.
        guard let last = prefix.last, " -:—–_.".contains(last) else { return "" }
        guard titles.allSatisfy({ $0.count > prefix.count }) else { return "" }
        return prefix
    }

    var body: some View {
        NavigationStack {
            List(chapters) { chapter in
                Button {
                    onSelect(chapter.index)
                } label: {
                    HStack(spacing: 12) {
                        Text(displayTitle(for: chapter))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer()
                        Text(formatTimestamp(chapter.start))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if chapter.index == currentIndex {
                            Image(systemName: "speaker.wave.2.fill")
                                .foregroundStyle(Color.appAccent)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("Chapters")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func displayTitle(for chapter: MediaChapter) -> String {
        let prefix = commonPrefix
        guard !prefix.isEmpty, chapter.title.hasPrefix(prefix) else { return chapter.title }
        return String(chapter.title.dropFirst(prefix.count))
    }
}

// MARK: - Sleep timer sheet

struct SleepTimerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = PlaybackController.shared

    private let options: [(String, Int?)] = [
        ("Off", nil),
        ("5 minutes", 5),
        ("10 minutes", 10),
        ("15 minutes", 15),
        ("30 minutes", 30),
        ("45 minutes", 45),
        ("60 minutes", 60),
    ]

    var body: some View {
        NavigationStack {
            List {
                ForEach(options, id: \.1) { option in
                    Button {
                        if let minutes = option.1 {
                            player.setSleepTimer(minutes: minutes)
                        } else {
                            player.cancelSleepTimer()
                        }
                        dismiss()
                    } label: {
                        HStack {
                            Text(option.0)
                                .foregroundStyle(.primary)
                            Spacer()
                            if player.sleepTimerMinutes == option.1 {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Sleep Timer")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - Speed sheet

struct SpeedPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = PlaybackController.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer().frame(maxHeight: 20)

                VStack(spacing: 8) {
                    Text(formatPlaybackSpeed(player.playbackSpeed))
                        .font(.system(size: 72, weight: .medium, design: .rounded))
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())

                    Text(player.playbackSpeed == PlaybackSpeed.normal ? "Normal" : " ")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 60) {
                    Button {
                        adjust(by: -1)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(player.playbackSpeed <= PlaybackSpeed.minimum
                                             ? AnyShapeStyle(.secondary.opacity(0.3)) : AnyShapeStyle(.secondary))
                            .frame(width: 68, height: 68)
                            .contentShape(Circle())
                    }
                    .disabled(player.playbackSpeed <= PlaybackSpeed.minimum)
                    .accessibilityLabel("Decrease playback speed")
                    .accessibilityValue(formatPlaybackSpeed(player.playbackSpeed))

                    Button {
                        adjust(by: 1)
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(player.playbackSpeed >= PlaybackSpeed.maximum
                                             ? AnyShapeStyle(.secondary.opacity(0.3)) : AnyShapeStyle(.secondary))
                            .frame(width: 68, height: 68)
                            .contentShape(Circle())
                    }
                    .disabled(player.playbackSpeed >= PlaybackSpeed.maximum)
                    .accessibilityLabel("Increase playback speed")
                    .accessibilityValue(formatPlaybackSpeed(player.playbackSpeed))
                }
                .buttonStyle(.plain)

                Spacer()
            }
            .frame(maxWidth: .infinity)
            .navigationTitle("Playback Speed")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func adjust(by steps: Int) {
        withAnimation(.easeOut(duration: 0.15)) {
            _ = player.adjustPlaybackSpeed(by: steps)
        }
    }
}

// MARK: - Helpers

func formatPlaybackSpeed(_ speed: Float) -> String {
    speed == floor(speed) ? "\(Int(speed))x" : String(format: "%.1fx", speed)
}

extension Color {
    /// Creates a Color from a hex string (e.g. "#FF5733" or "FF5733").
    init?(hex: String) {
        guard let rgb = csParseHexRGB(hex) else { return nil }
        self.init(red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255)
    }
}

extension Image {
    /// UIImage on iOS, NSImage on the Mac.
    init(platformImage: PlatformImage) {
        #if os(iOS)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

extension View {
    /// The player runs full-bleed on iOS; the Mac has no status bar to hide.
    @ViewBuilder
    func hideStatusBar() -> some View {
        #if os(iOS)
        statusBar(hidden: true)
        #else
        self
        #endif
    }
}
