/**
 Media player for torrent files.

 Plays directly from the server's download endpoint with AVPlayer, attaching
 the Bearer token via asset options. Video uses the system VideoPlayer; audio
 shows the filename above the same player chrome.
 */

import SwiftUI
import AVKit

struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss

    let file: TorrentFile
    let serverId: String

    @State private var player: AVPlayer?

    private var playbackURL: URL? {
        guard let relative = file.download_url, let base = APIConfig.serverURL else { return nil }
        return URL(string: relative, relativeTo: base)?.absoluteURL
    }

    var body: some View {
        NavigationStack {
            Group {
                if let player {
                    VStack(spacing: 24) {
                        if file.mediaKind == .audio {
                            Text(file.filename)
                                .font(.headline)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 32)
                        }
                        VideoPlayer(player: player)
                            .aspectRatio(file.mediaKind == .audio ? nil : 16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, 16)
                    }
                } else {
                    ContentUnavailableView("Playback Unavailable",
                                           systemImage: "play.slash",
                                           description: Text("No playable URL for this file."))
                }
            }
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
        .task { setupPlayer() }
        .onDisappear { player?.pause() }
    }

    private func setupPlayer() {
        guard let url = playbackURL else { return }
        var options: [String: Any] = [:]
        if let token = APIConfig.authToken {
            options["AVURLAssetHTTPHeaderFieldsKey"] = ["Authorization": "Bearer \(token)"]
        }
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: item)
        player = newPlayer
        newPlayer.play()
    }
}
