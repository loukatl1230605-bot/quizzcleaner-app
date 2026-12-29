import SwiftUI

@main
struct QuizzCleanerApp: App {
    @StateObject private var settings = CleanerSettings()

    var body: some Scene {
        WindowGroup {
            MainTabView(settings: settings)
                .preferredColorScheme(settings.appearance.colorScheme)
        }
    }
}
