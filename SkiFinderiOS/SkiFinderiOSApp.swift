import SwiftUI

@main
struct SkiFinderiOSApp: App {
    @StateObject private var locator = LocationManager()
    @StateObject private var forecasts = ForecastStore()
    @StateObject private var tracker = SkiTracker()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PhoneContentView()
                .environmentObject(locator)
                .environmentObject(forecasts)
                .environmentObject(tracker)
                .onChange(of: phase, initial: true) { _, now in
                    if now != .inactive { tracker.setActive(now == .active) }
                }
        }
    }
}
