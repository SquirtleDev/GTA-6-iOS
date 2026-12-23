import SwiftUI
import UIKit

/// Landscape only, always — the previews are a landscape design and
/// portrait rendering is what wrapped CONTROLLER/CONTROLS and clipped
/// MENU SOUND. Info.plist declares it; this enforces it at runtime too.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?)
        -> UIInterfaceOrientationMask { .landscape }
}

@main struct SquirtleRemotePlayApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = SettingsStore()
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(store)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
        }
    }
}
