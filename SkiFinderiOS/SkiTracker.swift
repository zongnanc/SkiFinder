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
    /// The run or lift you're on, if one is close enough to tell.
    @Published private(set) var nearby: TrailFeature?
    /// Riding, on a lift or standing still.
    @Published private(set) var activity: SkiActivity?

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
    private var detector = SkiActivityDetector()
    private var clock: Task<Void, Never>?
    /// The last location that counted as a new place.
    private var place: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        manager.pausesLocationUpdatesAutomatically = false
    }

    /// Call when the app comes to the front or leaves it.
    func setActive(_ active: Bool) {
        isActive = active
        if resort != nil { followClosely() }
        if active { resume() } else if resort == nil { manager.stopUpdatingLocation() }
    }

    private func turnOff() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        gate = ResortGate()
        askedForPrecise = false
        clearPosition()
        state = .off
    }

    private func clearPosition() {
        position = nil
        elevation = nil
        nearby = nil
        place = nil
        clock?.cancel()
        clock = nil
        detector = SkiActivityDetector()
        activity = nil
    }

    /// Every location while you're looking, to notice lifts and stops quickly. A little less often in your pocket.
    private func followClosely() {
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = isActive ? kCLDistanceFilterNone : 5
    }

    private func watch(_ fix: CLLocation, on entry: TrailMaps.Entry) {
        detector.add(fix, on: TrailMaps.map(for: entry))
        if activity != detector.activity { activity = detector.activity; findNearby(fix, on: entry) }
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.detector.tick(Date())
                if self.activity != self.detector.activity { self.activity = self.detector.activity }
            }
        }
    }

    private func findNearby(_ fix: CLLocation, on entry: TrailMaps.Entry) {
        // A run right beside the lift can be closer than the lift itself.
        if let lift = detector.ridingLift, lift.name != nil { nearby = lift; return }
        // Skiing under a lift is not being on it, so then only runs count.
        let near = TrailMaps.map(for: entry)?.nearest(to: fix.coordinate) { $0.name != nil && !($0.isLift && self.activity == .riding) }
        nearby = near.flatMap { $0.meters <= max(25, min(fix.horizontalAccuracy, 50)) ? $0.feature : nil }
    }

    private func show(_ fix: CLLocation, on entry: TrailMaps.Entry) {
        position = fix
        elevation = TrailMaps.map(for: entry)?.elevation?.height(at: MKMapPoint(fix.coordinate))
            ?? (fix.verticalAccuracy > 0 ? fix.altitude : nil)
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
        if let resort, let place, fix.distance(from: place) < 8, fix.horizontalAccuracy > place.horizontalAccuracy * 0.7 {
            // Still about the same place: only what you're doing and your speed can be new.
            watch(fix, on: resort)
            if let position, fix.distance(from: position) >= 3 || abs(fix.speed - position.speed) > 0.7 { show(fix, on: resort) }
            return
        }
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
            followClosely()
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
        }
        place = fix
        watch(fix, on: now)
        show(fix, on: now)
        findNearby(fix, on: now)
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
