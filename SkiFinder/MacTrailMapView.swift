import SwiftUI

/// Trail map window. The Mac shows the map only; the ski tracker is on the iPhone.
struct MacTrailMapView: View {
    let resort: Resort
    @State private var map: TrailMap?
    @State private var loaded = false
    @State private var selection: TrailFeature?
    @State private var satellite = false
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @State private var following = false
    @State private var fit = 0
    @State private var showLegend = false

    var body: some View {
        Group {
            if let map {
                TrailMapCanvas(map: map, satellite: satellite, unit: unit, selection: $selection, following: $following, fitRequest: fit)
                    .overlay(alignment: .bottomLeading) {
                        if let selection {
                            TrailFeatureLabel(feature: selection, convention: map.convention, elevation: map.elevation)
                                .padding(10)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                                .padding(.leading, 12).padding(.bottom, 34)
                        }
                    }
                    .toolbar {
                        Picker("Map style", selection: $satellite) {
                            Text("Snow").tag(false)
                            Text("Satellite").tag(true)
                        }
                        .pickerStyle(.segmented)
                        Button { fit += 1 } label: { Label("Show Whole Resort", systemImage: "arrow.up.left.and.arrow.down.right") }
                            .help("Show the whole resort")
                        Button { showLegend.toggle() } label: { Label("Legend", systemImage: "info.circle") }
                            .help("Colors and map data")
                            .popover(isPresented: $showLegend) { TrailMapLegend(map: map) }
                    }
            } else if loaded {
                Text("There's no trail map for \(resort.name) yet.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.clear   // onAppear needs something on screen
            }
        }
        .navigationTitle(resort.name)
        .onAppear {
            map = TrailMaps.entry(for: resort).flatMap(TrailMaps.map)
            loaded = true
        }
    }
}
