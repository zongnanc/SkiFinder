import SwiftUI
import CoreLocation

/// The tracker tab. Looks for a ski resort near you, opens its trail map, and has the button that starts and stops tracking.
/// Opening the tab never starts the tracker.
struct TrackerView: View {
    /// Half a mile: how near a resort's runs or lifts you have to be for its map to open.
    /// Tracking itself starts only inside the resort. See ResortGate.
    static let nearMeters = TrailMap.margin

    /// Back to the resorts.
    let close: () -> Void
    let resorts: [Resort]
    @EnvironmentObject private var locator: LocationManager
    @EnvironmentObject private var tracker: SkiTracker
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var found: TrailMaps.Entry?
    @State private var hasLooked = false
    @State private var isNight = false
    /// How much of the map the print at the top covers.
    @State private var header = 0.0

    private var entry: TrailMaps.Entry? { tracker.resort ?? found }

    var body: some View {
        ZStack {
            if let entry {
                // A new map when you ski across to a connected resort. It fills the whole screen, under the bars.
                ResortMap(entry: entry, bottomRoom: 108, header: header).id(entry)
                    .safeAreaInset(edge: .top, spacing: 0) { mapHeader(entry) }
                    .onPreferenceChange(NightMap.self) { night in Task { @MainActor in isNight = night ?? false } }
            } else {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Button(action: close) { Label("Resorts", systemImage: "chevron.left").frame(minHeight: 36) }
                            Spacer()
                            about
                        }
                        Text("Ski Tracker").font(.title.bold()).lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                    }
                    .padding(.horizontal, 18).padding(.bottom, 10)
                    noResort.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .overlay(alignment: .bottom) {
            // Away from a resort there's nothing to start, but a tracker left on can be stopped.
            if entry != nil || tracker.isOn { bubble.padding(.bottom, 12) }
        }
        .onAppear(perform: check)
        .onChange(of: phase) { _, now in if now == .active { check() } }
        .onChange(of: locator.location?.timestamp) { look() }
        .onChange(of: locator.isLocating) { look() }
    }

    /// Only print and two buttons, right on the map. The print lets touches through to it.
    private func mapHeader(_ entry: TrailMaps.Entry) -> some View {
        let ink: Color = isNight ? .white : .black
        let needsSettings = tracker.state == .needsPermission || tracker.state == .needsPreciseLocation
        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                Button(action: close) { Image(systemName: "chevron.left").font(.title3.weight(.medium)).modifier(MapCircle()) }
                    .buttonStyle(.borderless).foregroundStyle(Color.accentColor).accessibilityLabel("Resorts")
                Text(entry.name).font(.headline).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                    .modifier(MapPrint(isNight: isNight)).accessibilityAddTraits(.isHeader).allowsHitTesting(false)
                about
            }
            SkiTrackerStatus(convention: TrailMaps.map(for: entry)?.convention, ink: ink)
                .modifier(MapPrint(isNight: isNight)).allowsHitTesting(needsSettings)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 16).padding(.bottom, 2)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { header = $0 }
        .environment(\.colorScheme, isNight ? .dark : .light)
    }

    private var about: some View {
        InfoButton(title: "Ski Tracker", notes: entry == nil ? [
            InfoNote("mountain.2", "The resort map opens here when you're within \(unit == .miles ? "0.5 miles" : "800 m") of a resort's runs or lifts."),
            InfoNote("figure.skiing.downhill", "Then tap Start to see yourself and friends who are tracking there."),
        ] : [
            InfoNote("figure.skiing.downhill", "Tap Start to draw the runs and lifts, with you and friends who are tracking here. Stop wipes them away."),
            InfoNote("bubble.left", "Hold to tell them your plan, or that you need help."),
            InfoNote("view.3d", "The mountain is drawn taller than it is, so slopes stand out. Elevations are real. Turn it with two fingers, or slide both up or down to tilt it. Tap 2D for a flat map."),
            InfoNote("snowflake", "The weather at the top left is this hour's forecast. If it has snow or rain, that falls on the 3D map too, and drifts with the wind."),
            InfoNote("moon.stars", "The app and its maps are dark from 5 PM to 7 AM, and light the rest of the day. A map goes by the clock at its resort. To keep them light or dark, hold Resorts and choose Day and night."),
            InfoNote("house.lodge.fill", "Small lodges are restaurants, cafés and bars near the runs. Tap one for its name. Opening hours aren't known.", color: Color(FoodLabel.orange)),
            InfoNote("location.fill", "The map zooms back to you after 5 seconds. Tap to turn that off."),
            InfoNote("stop.circle", "Tracking ends when you leave the resort."),
        ], isOnMap: entry != nil) {
            if let entry, let map = TrailMaps.map(for: entry) {
                Divider()
                TrailMapLegend(map: map)
            }
        }
        .font(.title3)
    }

    private func check() {
        locator.requestLocation(precise: true)
        look()
    }

    private func look() {
        // While a new location is on its way, an old or rough one can't tell.
        guard let fix = locator.location, !locator.isLocating || (isExact(fix) && -fix.timestamp.timeIntervalSinceNow < 60) else { return }
        found = TrailMaps.resort(at: fix.coordinate, within: Self.nearMeters)?.entry
        hasLooked = true
    }

    private func isExact(_ fix: CLLocation) -> Bool { fix.horizontalAccuracy >= 0 && fix.horizontalAccuracy <= 200 }

    @ViewBuilder
    private var noResort: some View {
        if let message = locator.errorMessage {
            ContentUnavailableView {
                Label("No Location", systemImage: "location.slash")
            } description: { Text(message) } actions: {
                if locator.isDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings") { openURL(url) }
                }
                Button("Try Again", action: check)
            }
        } else if !hasLooked {
            VStack(spacing: 12) {
                ProgressView()
                Text("Looking for a ski resort near you…").foregroundStyle(.secondary)
            }
        } else if let fix = locator.location, fix.horizontalAccuracy > 1_000 {
            ContentUnavailableView {
                Label("Location Too Rough", systemImage: "location.slash")
            } description: {
                Text("Turn on Precise Location for SkiFinder in Settings.")
            } actions: {
                if let url = URL(string: UIApplication.openSettingsURLString) { Button("Open Settings") { openURL(url) } }
                Button("Check Again", action: check).disabled(locator.isLocating)
            }
        } else {
            ContentUnavailableView {
                Label("No Resort Nearby", systemImage: "mountain.2")
            } description: {
                Text(nearest)
            } actions: {
                Button("Check Again", action: check).disabled(locator.isLocating)
            }
        }
    }

    private var nearest: String {
        guard let item = RankedResort.nearest(to: locator.location, in: resorts, pass: .all, count: 1).first else { return "" }
        return "The nearest is \(item.resort.name), \(item.distanceText(unit)) away."
    }

    /// Starts the tracker, then turns red and stops it.
    private var bubble: some View {
        Button { withAnimation(.snappy) { tracker.isOn.toggle() } } label: {
            VStack(spacing: 3) {
                Image(systemName: tracker.isOn ? "stop.fill" : "figure.skiing.downhill").font(.system(size: 26, weight: .semibold)).frame(height: 30)
                Text(tracker.isOn ? "Stop" : "Start").font(.system(size: 15, weight: .bold))
            }
            .foregroundStyle(.white)
            .frame(width: 84, height: 84)
            .background(tracker.isOn ? Color.red : Color.blue, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 3))
            .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact, trigger: tracker.isOn)
        .accessibilityLabel(tracker.isOn ? "Stop tracking" : "Start tracking")
    }
}
