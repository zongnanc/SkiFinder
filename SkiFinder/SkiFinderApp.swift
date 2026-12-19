import SwiftUI

@main
struct SkiFinderApp: App {
    @StateObject private var locator = LocationManager()
    @StateObject private var forecasts = ForecastStore()

    var body: some Scene {
        WindowGroup("SkiFinder", id: "main") {
            ContentView()
                .environmentObject(locator)
                .environmentObject(forecasts)
                .frame(minWidth: 940, minHeight: 600)
        }
        .windowResizability(.contentMinSize)

        // Drops down from the menu bar at the top of the screen.
        MenuBarExtra {
            MenuBarPanel()
                .environmentObject(locator)
                .environmentObject(forecasts)
        } label: {
            Image(systemName: "mountain.2.fill")
        }
        .menuBarExtraStyle(.window)
    }
}
