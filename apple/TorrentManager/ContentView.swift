/**
 Root navigation: a single TabView spanning torrents, servers, RSS feeds and
 settings. The tint is applied once here; every control inherits it.
 */

import SwiftUI

struct ContentView: View {
    @State private var selectedTab = AppTab.torrents

    enum AppTab: Hashable {
        case torrents, servers, feeds, settings
    }

    var body: some View {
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
