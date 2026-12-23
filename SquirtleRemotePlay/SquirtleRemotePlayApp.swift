import SwiftUI

@main struct SquirtleRemotePlayApp: App {
    @StateObject private var store = SettingsStore()
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(store)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
        }
    }
}
