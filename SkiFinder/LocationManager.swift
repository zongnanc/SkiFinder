import Foundation
import CoreLocation

/// Wraps CLLocationManager and publishes the latest location for SwiftUI.
@MainActor
final class LocationManager: NSObject, ObservableObject {
    @Published private(set) var location: CLLocation?
    @Published private(set) var status: CLAuthorizationStatus = .notDetermined
    @Published private(set) var errorMessage: String?
    @Published private(set) var isLocating = false

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        status = manager.authorizationStatus
    }

    var isAuthorized: Bool {
        #if os(macOS)
        return status == .authorizedAlways
        #else
        return status == .authorizedAlways || status == .authorizedWhenInUse
        #endif
    }

    var isDenied: Bool {
        status == .denied || status == .restricted
    }

    /// `precise` is for telling whether you're at a resort. The list of resorts needs only a rough location.
    func requestLocation(precise: Bool = false) {
        errorMessage = nil
        manager.desiredAccuracy = precise ? kCLLocationAccuracyHundredMeters : kCLLocationAccuracyKilometer
        guard CLLocationManager.locationServicesEnabled() else {
            errorMessage = "Location Services are turned off. Turn them on in System Settings › Privacy & Security › Location Services."
            return
        }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            errorMessage = "SkiFinder doesn't have permission to use your location. Allow it in System Settings › Privacy & Security › Location Services."
        default:
            isLocating = true
            manager.requestLocation()
        }
    }
}

extension LocationManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let newStatus = manager.authorizationStatus
        Task { @MainActor in
            self.status = newStatus
            if self.isAuthorized && self.location == nil {
                self.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in
            self.location = latest
            self.isLocating = false
            self.errorMessage = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        let isTransient = (error as? CLError)?.code == .locationUnknown
        Task { @MainActor in
            self.isLocating = false
            if !isTransient || self.location == nil {
                self.errorMessage = "Couldn't get your location: \(message)"
            }
        }
    }
}
