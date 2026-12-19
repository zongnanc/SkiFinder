import SwiftUI
import CoreLocation
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var locator: LocationManager
    @EnvironmentObject private var forecasts: ForecastStore
    @State private var resorts: [Resort] = ResortStore.load()
    @State private var usingCustomList = ResortStore.isUsingCustomList
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @AppStorage("resultCount") private var resultCount = 15
    @State private var showImporter = false
    @State private var importError: String?
    @State private var forecastResort: Resort?
    @AppStorage("passFilter") private var pass: PassFilter = .all
    @Environment(\.openURL) private var openURL

    private var nearest: [RankedResort] {
        RankedResort.nearest(to: locator.location, in: resorts, pass: pass, count: resultCount)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .onAppear { locator.requestLocation() }
        .sheet(item: $forecastResort) { resort in
            ForecastView(resort: resort, imperial: unit == .miles)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                do {
                    resorts = try ResortStore.importList(from: url)
                    usingCustomList = true
                    importError = nil
                } catch {
                    importError = "That file isn't a valid resort list: \(error.localizedDescription)"
                }
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "mountain.2.fill")
                .font(.largeTitle)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Nearest Ski Resorts").font(.title2.bold())
                Text(locationSummary).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            QualityLegend(fontSize: 10)
            Picker("Pass", selection: $pass) {
                ForEach(PassFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Show all resorts, or only Ikon or Epic Pass resorts")
            Picker("Units", selection: $unit) {
                ForEach(DistanceUnit.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 90)
            Button {
                locator.requestLocation()
            } label: {
                Label("Refresh", systemImage: "location.circle")
            }
            .disabled(locator.isLocating)
            .help("Get my current location again")
        }
        .padding()
    }

    @ViewBuilder
    private var content: some View {
        if let message = locator.errorMessage, locator.location == nil {
            VStack(spacing: 12) {
                Image(systemName: "location.slash").font(.system(size: 40)).foregroundStyle(.secondary)
                Text(message).multilineTextAlignment(.center).frame(maxWidth: 360)
                if locator.isDenied {
                    Button("Open Location Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                            openURL(url)
                        }
                    }
                }
                Button("Try Again") { locator.requestLocation() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if locator.location == nil {
            VStack(spacing: 12) {
                ProgressView()
                Text("Finding your location…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if resorts.isEmpty {
            Text("The resort list is empty.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(nearest) { item in
                ResortRow(rank: item.rank, resort: item.resort, distance: unit.format(meters: item.meters),
                          days: forecasts.days(for: item.resort), imperial: unit == .miles,
                          onForecast: { forecastResort = item.resort })
                    .task(id: item.resort.id) { await forecasts.load(item.resort) }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(usingCustomList ? "Your resort list · \(resorts.count) resorts"
                                 : "Starter list · \(resorts.count) resorts · data © OpenSkiMap contributors (ODbL)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let importError {
                Text(importError).font(.caption).foregroundStyle(.red).lineLimit(1)
            }
            Spacer()
            Stepper("Show \(resultCount)", value: $resultCount, in: 5...50, step: 5)
                .font(.caption)
                .fixedSize()
            Button("Import List…") { showImporter = true }
                .help("Replace the starter list with your own JSON file")
            if usingCustomList {
                Button("Use Starter List") {
                    resorts = ResortStore.resetToBundled()
                    usingCustomList = false
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var locationSummary: String {
        if locator.isLocating && locator.location == nil { return "Locating…" }
        guard let loc = locator.location else { return "Location not available yet" }
        let accuracy = DistanceUnit.kilometers.format(meters: loc.horizontalAccuracy)
        return String(format: "You're near %.3f, %.3f (±%@)", loc.coordinate.latitude, loc.coordinate.longitude, accuracy)
    }
}

struct ResortRow: View {
    let rank: Int
    let resort: Resort
    let distance: String
    let days: [ForecastDay]?
    let imperial: Bool
    let onForecast: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("\(rank)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(resort.name).font(.headline)
                    PassBadges(resort: resort)
                }
                Text("\(resort.region), \(resort.country)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            ForecastStrip(days: days, imperial: imperial)
                .onTapGesture(perform: onForecast)
            Text(distance).font(.body.monospacedDigit())
                .frame(minWidth: 56, alignment: .trailing)
            Button(action: onForecast) {
                Image(systemName: "cloud.snow")
            }
            .buttonStyle(.borderless)
            .help("14-day snow and weather forecast")
            MapButton(resort: resort)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onForecast)
    }
}

/// Map button: a click opens the preferred maps app, the arrow offers both.
struct MapButton: View {
    let resort: Resort
    @AppStorage("mapsApp") private var mapsApp: MapsApp = .apple
    @Environment(\.openURL) private var openURL

    var body: some View {
        Menu {
            ForEach(MapsApp.allCases) { app in
                Button("Open in \(app.title)") { open(app) }
            }
            Divider()
            Picker("Map button opens", selection: $mapsApp) {
                ForEach(MapsApp.allCases) { Text($0.title).tag($0) }
            }
        } label: {
            Image(systemName: "map")
        } primaryAction: {
            open(mapsApp)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Open in \(mapsApp.title) (arrow for more)")
    }

    private func open(_ app: MapsApp) {
        if let url = app.url(for: resort) { openURL(url) }
    }
}
