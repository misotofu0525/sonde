import SwiftUI

@main
struct SondeApp: App {
    init() {
        // Before any store reads its file, defaults or keychain items.
        CollieMigration.runIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
