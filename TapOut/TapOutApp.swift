import SwiftUI

@main
struct TapOutApp: App {
    @StateObject private var store = TapOutStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .onOpenURL { url in
                    store.handleIncomingURL(url)
                }
        }
    }
}