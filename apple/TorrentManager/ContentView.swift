/**
 Root navigation: a single TabView spanning torrents, servers, RSS feeds and
 settings. The tint is applied once here; every control inherits it.

 While an audiobook is loaded the tab bar carries a mini player, so playback
 keeps running — and stays reachable — while browsing the rest of the app.
 */

import SwiftUI

struct ContentView: View {
    @ObservedObject private var playback = PlaybackController.shared
    @State private var selectedTab = AppTab.torrents

    enum AppTab: Hashable {
        case torrents, servers, feeds, settings
    }

    var body: some View {
        #if os(iOS)
        // The tab bar's accessory slot is the system's own mini-player spot.
        // Hiding it when nothing is playing needs 26.1; below that the bar
        // simply renders empty.
        if #available(iOS 26.1, *) {
            tabs.tabViewBottomAccessory(isEnabled: playback.item != nil) {
                MiniPlayerBar()
            }
        } else {
            tabs.tabViewBottomAccessory {
                MiniPlayerBar()
            }
        }
        #else
        VStack(spacing: 0) {
            tabs
            if playback.item != nil {
                Divider()
                MiniPlayerBar()
                    .padding(.vertical, 6)
            }
        }
        #endif
    }

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            Tab("Torrents", systemImage: "arrow.down.circle", value: AppTab.torrents) {
                TorrentsView()
            }
            Tab("Servers", systemImage: "server.rack", value: AppTab.servers) {
                ServersView()
            }
            Tab("Feeds", systemImage: "antenna.rss", value: AppTab.feeds) {
                FeedsView()
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
        }
    }
}
