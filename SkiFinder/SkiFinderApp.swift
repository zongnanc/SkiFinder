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

        // One trail map window per resort.
        WindowGroup("Resort Map", id: "trailMap", for: Resort.self) { $resort in
            if let resort {
                MacTrailMapView(resort: resort).frame(minWidth: 560, minHeight: 420)
            }
        }
        .defaultSize(width: 980, height: 720)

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
