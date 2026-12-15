import SwiftUI

@main
struct TinyChatApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(state)
                .tint(Theme.ember)
        }
    }
}
