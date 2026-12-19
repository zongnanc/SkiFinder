import SwiftUI

@main
struct SkiFinderiOSApp: App {
    @StateObject private var locator = LocationManager()
    @StateObject private var forecasts = ForecastStore()

    var body: some Scene {
        WindowGroup {
            PhoneContentView()
                .environmentObject(locator)
                .environmentObject(forecasts)
        }
    }
}
