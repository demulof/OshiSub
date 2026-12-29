import SwiftUI

@main
struct OshiSubApp: App {
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            TabView {
                Tab("看台", systemImage: "play.rectangle") { HomeView() }
                Tab("頻道", systemImage: "pin") { ChannelsView() }
                Tab("設定", systemImage: "gearshape") { SettingsView() }
            }
            .environment(store)
            .tint(Theme.live)
        }
    }
}
