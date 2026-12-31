import SwiftUI
import CoreLocation
import MapKit

/// Marks your position on the trail map. It follows you only while the tracker is switched on
/// AND you are inside a ski resort. Positions stay in memory on this iPhone.
@MainActor
final class SkiTracker: NSObject, ObservableObject {
    enum State: Equatable {
        case off
        case needsPermission
        case needsPreciseLocation
        case checking
        case outside
        case tracking(TrailMaps.Entry)
    }

    @Published private(set) var state: State = .off
    /// Your latest position. Nil unless tracking.
    @Published private(set) var position: CLLocation?
    /// Meters above sea level: the ground where you are, or the GPS height where the map has no terrain.
    @Published private(set) var elevation: Double?
    /// Where you've been since tracking started.
    @Published private(set) var trail: [CLLocationCoordinate2D] = []
    /// The run or lift you're on, if one is close enough to tell.
    @Published private(set) var nearby: TrailFeature?

    @Published var isOn: Bool = UserDefaults.standard.bool(forKey: "skiTracker") {
        didSet {
            guard isOn != oldValue else { return }
            UserDefaults.standard.set(isOn, forKey: "skiTracker")
            isOn ? resume() : turnOff()
        }
    }

    var resort: TrailMaps.Entry? {
        if case .tracking(let entry) = state { return entry }
        return nil
    }

    private let manager = CLLocationManager()
    private var gate = ResortGate()
    private var isActive = false
    private var askedForPrecise = false

    override init() {
        super.init()
        manager.delegate = self
        manager.pausesLocationUpdatesAutomatically = false
    }

    /// Call when the app comes to the front or leaves it.
    func setActive(_ active: Bool) {
        isActive = active
        if active { resume() } else if resort == nil { manager.stopUpdatingLocation() }
    }

    private func turnOff() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        gate = ResortGate()
        askedForPrecise = false
        clearPosition()
        trail = []
        state = .off
    }

    private func clearPosition() {
        position = nil
        elevation = nil
        nearby = nil
    }

    /// Picks the right mode for the switch, the permission and the last known place.
    private func resume() {
        guard isOn else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            state = .checking
            manager.requestWhenInUseAuthorization()
            return
        case .denied, .restricted:
            stop(.needsPermission)
            return
        default:
            break
        }
        guard manager.accuracyAuthorization == .fullAccuracy else {
            stop(.needsPreciseLocation)
            if isActive, !askedForPrecise {
                askedForPrecise = true
                manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "SkiTracker")
            }
            return
        }
        if resort != nil { return }
        guard isActive else { return }
        // Only a rough check for a resort nearby, and only while the app is open.
        if state != .outside { state = .checking }
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 100
        manager.startUpdatingLocation()
    }

    private func stop(_ next: State) {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        gate = ResortGate()
        clearPosition()
        state = next
    }

    private func handle(_ fix: CLLocation) {
        guard isOn, abs(fix.timestamp.timeIntervalSinceNow) < 30 else { return }
        let before = gate.current
        guard gate.update(fix.coordinate, accuracy: fix.horizontalAccuracy) else { return }
        guard let now = gate.current else {
            if before != nil { stop(.outside); resume() }   // left the resort
            else if state != .outside { state = .outside }
            return
        }
        if resort != now { state = .tracking(now) }
        if before == nil {
            // Arrived. Follow closely, also with the phone in a pocket.
            trail = []
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.distanceFilter = 8
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
        }
        position = fix
        elevation = TrailMaps.map(for: now)?.elevation?.height(at: MKMapPoint(fix.coordinate))
            ?? (fix.verticalAccuracy > 0 ? fix.altitude : nil)
        if fix.horizontalAccuracy <= 50 {
            trail.append(fix.coordinate)
            // A long day is roughly 10,000 points. Thin out the older ones beyond that.
            if trail.count > 12_000 { trail = trail.enumerated().filter { $0.offset % 2 == 0 }.map(\.element) }
        }
        let near = TrailMaps.map(for: now)?.nearest(to: fix.coordinate) { $0.name != nil }
        nearby = near.flatMap { $0.meters <= max(25, min(fix.horizontalAccuracy, 50)) ? $0.feature : nil }
    }
}

extension SkiTracker: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.resume() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in locations.forEach(self.handle) }
    }

    // A failed reading is normal in the mountains. Core Location keeps trying.
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
