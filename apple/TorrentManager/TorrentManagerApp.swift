/**
 Main app entry point.

 Gates the whole UI on auth state: no stored API key → login; key present but
 startup validation pending → splash; validated → tabbed content. Startup work
 is a single `/auth/me` round-trip that verifies the stored key still works.
 */

import SwiftUI

extension Color {
    static let appAccent = Color(red: 0.4, green: 0.7, blue: 1.0)
}

extension ShapeStyle where Self == Color {
    static var appAccent: Color { Color.appAccent }
}

@main
struct TorrentManagerApp: App {
    @ObservedObject private var auth = AuthManager.shared
    @State private var isReady = false

    var body: some Scene {
        WindowGroup {
            Group {
                if !auth.isAuthenticated {
                    LoginView()
                } else if isReady {
                    ContentView()
                        .tint(.appAccent)
                } else {
                    SplashScreen()
                }
            }
            #if os(iOS)
            .statusBarHidden()
            #endif
            .task(id: auth.isAuthenticated) {
                guard auth.isAuthenticated else {
                    isReady = false
                    return
                }
                _ = try? await APIClient.shared.me()
                if auth.isAuthenticated { isReady = true }
            }
        }
    }
}

// MARK: - Splash

/**
 Brand splash shown only while startup validation runs. Pure white, centered
 mascot, nothing else.
 */
struct SplashScreen: View {
    var body: some View {
        ZStack {
            Color.white
                .ignoresSafeArea()
            Image("commercial_cat")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 256, height: 256)
        }
    }
}
