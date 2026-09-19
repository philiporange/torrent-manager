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
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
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

// MARK: - App delegate

#if os(iOS)
/**
 Two jobs the SwiftUI lifecycle can't do on its own.

 Background downloads: when one finishes while the app is suspended the system
 relaunches the app and hands over a completion handler that has to be called
 once the session's events are delivered.

 Orientation: the app supports landscape for video, but individual screens can
 narrow that — UIKit asks the delegate for the current mask, so the lock lives
 here and `OrientationLock` drives it.
 */
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .all

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        Task { @MainActor in
            FileDownloadManager.shared.registerBackgroundCompletion(completionHandler,
                                                                    for: identifier)
        }
    }
}
#endif

// MARK: - Orientation

/**
 Pins a screen to a set of orientations for as long as it is on screen.

 Changing the delegate's mask only affects the *next* rotation, so the current
 geometry is requested explicitly too — otherwise opening the player while
 holding the phone in landscape would leave it landscape until the user turned
 the device. A no-op on the Mac.
 */
enum OrientationLock {
    enum Mode {
        /// Upright only — for screens whose layout assumes a tall window.
        case portrait
        /// Whatever the app itself supports.
        case free
    }

    @MainActor
    static func set(_ mode: Mode) {
        #if os(iOS)
        let mask: UIInterfaceOrientationMask = mode == .portrait ? .portrait : .allButUpsideDown
        AppDelegate.orientationLock = mask
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        #endif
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
