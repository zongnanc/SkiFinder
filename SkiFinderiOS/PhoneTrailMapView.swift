import SwiftUI
import CoreLocation

struct PhoneTrailMapView: View {
    let entry: TrailMaps.Entry
    @EnvironmentObject private var tracker: SkiTracker
    @State private var map: TrailMap?
    @State private var failed = false
    @State private var selection: TrailFeature?
    @AppStorage("trailMapSatellite") private var satellite = false
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    /// Zoomed in on your position right now.
    @State private var following = false
    /// Whether the map returns to the close-up by itself after you've looked around.
    @State private var autoFocus = true
    @State private var refocus: Task<Void, Never>?
    @State private var fit = 0
    @State private var showLegend = false

    private var isHere: Bool { tracker.resort == entry }

    var body: some View {
        VStack(spacing: 0) {
            if let map {
                TrailMapCanvas(map: map, satellite: satellite, unit: unit, selection: $selection,
                               position: tracker.position, trail: tracker.trail, following: $following,
                               onHandsOff: refocusSoon, fitRequest: fit)
                    .ignoresSafeArea(edges: .horizontal)
                    .overlay(alignment: .bottomTrailing) { buttons }
                    .overlay(alignment: .bottomLeading) {
                        if let selection {
                            TrailFeatureLabel(feature: selection, convention: map.convention, elevation: map.elevation)
                                .padding(10)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                                .padding(.leading, 12).padding(.bottom, 34).padding(.trailing, 70)
                        }
                    }
            } else if failed {
                ContentUnavailableView("Map Unavailable", systemImage: "map", description: Text("This trail map couldn't be opened."))
            } else {
                Spacer()
            }
            Divider()
            SkiTrackerCard(convention: map?.convention ?? "north_america").padding()
        }
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showLegend = true } label: { Label("Legend", systemImage: "info.circle") }
                    .popover(isPresented: $showLegend) {
                        if let map { TrailMapLegend(map: map).presentationCompactAdaptation(.popover) }
                    }
            }
        }
        .onAppear {
            guard map == nil else { return }
            map = TrailMaps.map(for: entry)
            failed = map == nil
            following = isHere
        }
        .onChange(of: isHere) { _, here in
            refocus?.cancel()
            autoFocus = true
            following = here
        }
        .onDisappear { refocus?.cancel() }
    }

    /// Zooms back in on you 5 seconds after the last touch.
    private func refocusSoon() {
        refocus?.cancel()
        guard isHere, autoFocus else { return }
        refocus = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, isHere, autoFocus { following = true }
        }
    }

    private func toggleFocus() {
        refocus?.cancel()
        autoFocus = !(autoFocus && following)
        following = autoFocus
    }

    private var buttons: some View {
        VStack(spacing: 0) {
            button(satellite ? "Show snow map" : "Show satellite map", satellite ? "snowflake" : "globe.americas") { satellite.toggle() }
            Divider()
            button("Show whole resort", "arrow.up.left.and.arrow.down.right") { following = false; fit += 1; refocusSoon() }
            if isHere {
                Divider()
                button(autoFocus && following ? "Stop following me" : "Zoom in on me", autoFocus ? "location.fill" : "location", action: toggleFocus)
            }
        }
        .frame(width: 44)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        .padding(.trailing, 10).padding(.bottom, 34)
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 44, height: 44) }
            .accessibilityLabel(title)
    }
}

/// The ski tracker switch and what it's doing right now.
struct SkiTrackerCard: View {
    var convention = "north_america"
    @EnvironmentObject private var tracker: SkiTracker
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $tracker.isOn) {
                HStack(spacing: 10) {
                    Image(systemName: "figure.skiing.downhill").font(.title2).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ski tracker").font(.headline)
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if tracker.state == .needsPermission || tracker.state == .needsPreciseLocation,
               let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }.font(.callout).buttonStyle(.borderless)
            }
            if let fix = tracker.position {
                HStack {
                    if let run = tracker.nearby { TrailFeatureLabel(feature: run, convention: convention) }
                    else { Text("Between runs").font(.headline).foregroundStyle(.secondary) }
                    Spacer()
                    stat("Speed", fix.speed >= 0 ? Units.speed(kmh: fix.speed * 3.6, imperial: unit == .miles) : "–")
                    stat("Elevation", tracker.elevation.map(unit.height) ?? "–")
                }
            }
        }
    }

    private var status: String {
        switch tracker.state {
        case .off: "Off. Turn it on to mark your position while you're at a resort."
        case .needsPermission: "SkiFinder isn't allowed to use your location."
        case .needsPreciseLocation: "Turn on Precise Location for SkiFinder in Settings."
        case .checking: "Checking whether you're at a ski resort…"
        case .outside: "On, but not tracking. It starts when you're at a ski resort with SkiFinder open."
        case .tracking(let entry): "Tracking at \(entry.name)"
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value).font(.subheadline.weight(.semibold).monospacedDigit())
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.leading, 10)
    }
}
