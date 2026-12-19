import SwiftUI

@main
struct SkiFinderWatchApp: App {
    @StateObject private var locator = LocationManager()
    @StateObject private var forecasts = ForecastStore()

    var body: some Scene {
        WindowGroup {
            WatchContentView()
                .environmentObject(locator)
                .environmentObject(forecasts)
        }
    }
}
