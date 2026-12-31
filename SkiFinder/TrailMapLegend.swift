import SwiftUI

/// What the colors mean, where the data comes from, and what the map can't tell you.
struct TrailMapLegend: View {
    let map: TrailMap
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(TrailStyle.legend(for: map), id: \.self) { style in
                HStack(spacing: 8) {
                    Capsule().fill(Color(style.color)).frame(width: 26, height: 5)
                        .overlay(Capsule().stroke(.white.opacity(0.8), lineWidth: 0.5))
                    Text(style.title).font(.callout)
                }
            }
            if map.elevation != nil {
                HStack(spacing: 8) {
                    Capsule().fill(Color(red: 0.5, green: 0.33, blue: 0.17)).frame(width: 26, height: 1.5)
                    Text("Elevation, every \(unit.height(value: unit.contourInterval))").font(.callout)
                }
            }
            Text("Runs and lifts are drawn by OpenStreetMap volunteers. The map doesn't know about closures or hazards, so follow the resort's signs and ski patrol.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Link("© OpenStreetMap contributors, via OpenSkiMap", destination: URL(string: "https://openskimap.org")!)
                .font(.caption)
            Link("Terrain heights: Mapzen Terrain Tiles and its sources", destination: URL(string: "https://github.com/tilezen/joerd/blob/master/docs/attribution.md")!)
                .font(.caption)
        }
        .padding()
        .frame(width: 290)
    }
}

/// Name and rating of the run or lift you tapped.
struct TrailFeatureLabel: View {
    let feature: TrailFeature
    let convention: String
    /// Pass the terrain to show how high the run or lift is.
    var elevation: TrailElevation?
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles

    var body: some View {
        HStack(spacing: 10) {
            Capsule().fill(Color(TrailStyle(feature.kind, convention: convention).color))
                .frame(width: 6, height: 30)
                .overlay(Capsule().stroke(.white.opacity(0.8), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 1) {
                Text(feature.title).font(.headline)
                Text(feature.subtitle(convention: convention)).font(.caption).foregroundStyle(.secondary)
                if let range = elevation?.range(of: feature) {
                    let top = Int(unit.heightValue(range.upperBound).rounded()), base = Int(unit.heightValue(range.lowerBound).rounded())
                    Text("Top \(unit.height(value: top)) · Bottom \(unit.height(value: base))").font(.caption.monospacedDigit())
                    Text("\(unit.height(value: top - base)) \(feature.isLift ? "rise" : "drop")").font(.caption.monospacedDigit())
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
