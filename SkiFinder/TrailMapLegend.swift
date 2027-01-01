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
            if !map.food.isEmpty {
                HStack(spacing: 8) {
                    Image(platform: FoodLabel.image)
                    Text("Restaurant, café or bar").font(.callout)
                }
            }
            Text("Runs, lifts and places to eat are drawn by OpenStreetMap volunteers. The map doesn't know about opening hours, closures or hazards, so follow the resort's signs and ski patrol.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CreditLink("© OpenStreetMap contributors, via OpenSkiMap", "https://openskimap.org")
            CreditLink("Terrain heights: Mapzen Terrain Tiles and its sources", "https://github.com/tilezen/joerd/blob/master/docs/attribution.md")
        }
        .padding()
        .frame(width: 290)
    }
}

private extension Image {
    init(platform image: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}

/// Where data comes from, small and tappable.
struct CreditLink: View {
    let title: String
    let address: String

    init(_ title: String, _ address: String) {
        self.title = title
        self.address = address
    }

    var body: some View {
        if let url = URL(string: address) {
            Link(destination: url) {
                Text(title).font(.caption).foregroundStyle(Color.accentColor)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Gray, or dark and bolder right on a map.
struct SmallPrint: ViewModifier {
    /// Nil for gray.
    let ink: Color?

    func body(content: Content) -> some View {
        content.fontWeight(ink == nil ? nil : .medium).foregroundStyle(ink?.opacity(0.85) ?? .secondary)
    }
}

/// Name and rating of the run or lift you tapped.
struct TrailFeatureLabel: View {
    let feature: TrailFeature
    let convention: String
    /// Pass the terrain to show how high the run or lift is.
    var elevation: TrailElevation?
    /// For print right on a map, where gray can't be read.
    var ink: Color?
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles

    var body: some View {
        HStack(spacing: 10) {
            Capsule().fill(Color(TrailStyle(feature.kind, convention: convention).color))
                .frame(width: 6, height: 30)
                .overlay(Capsule().stroke(.white.opacity(0.8), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 1) {
                Text(feature.title).font(.headline)
                Text(feature.subtitle(convention: convention)).font(.caption).modifier(SmallPrint(ink: ink))
                if let range = elevation?.range(of: feature), feature.points.count == 1 {
                    Text("Elevation \(unit.height(meters: range.lowerBound))").font(.caption.monospacedDigit())
                } else if let range = elevation?.range(of: feature) {
                    let top = Int(unit.heightValue(range.upperBound).rounded()), base = Int(unit.heightValue(range.lowerBound).rounded())
                    Text("Top \(unit.height(value: top)) · Bottom \(unit.height(value: base))").font(.caption.monospacedDigit())
                    Text("\(unit.height(value: top - base)) \(feature.isLift ? "rise" : "drop")").font(.caption.monospacedDigit())
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
