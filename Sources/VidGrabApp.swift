import SwiftUI

@main
struct VidGrabApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            BrowserView()
                .tabItem { Label("Browser", systemImage: "globe") }
            DownloadsView()
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
        }
    }
}
