import SwiftUI

@main
struct ClaudeUsageApp: App {
    @State private var usageService = UsageService()
    @AppStorage("menuBarIcon") private var menuBarIcon = "sparkle"

    var body: some Scene {
        MenuBarExtra {
            ContentView(usageService: usageService)
        } label: {
            Image(systemName: menuBarIcon)
        }
        .menuBarExtraStyle(.window)
    }
}
