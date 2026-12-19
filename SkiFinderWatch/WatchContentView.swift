import SwiftUI

struct WatchContentView: View {
    @EnvironmentObject private var locator: LocationManager
    @EnvironmentObject private var forecasts: ForecastStore
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @AppStorage("passFilter") private var pass: PassFilter = .all
    @State private var resorts: [Resort] = ResortStore.load()

    private var nearest: [RankedResort] {
        RankedResort.nearest(to: locator.location, in: resorts, pass: pass, count: 8)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let message = locator.errorMessage, locator.location == nil {
                    ScrollView {
                        VStack(spacing: 8) {
                            Image(systemName: "location.slash")
                            Text(message).font(.footnote).multilineTextAlignment(.center)
                            Button("Try Again") { locator.requestLocation() }
                        }
                    }
                } else if locator.location == nil {
                    ProgressView("Locating…")
                } else {
                    List {
                        Picker("Pass", selection: $pass) {
                            ForEach(PassFilter.allCases) { Text($0.title).tag($0) }
                        }
                        ForEach(nearest) { item in
                            NavigationLink(value: item.resort) {
                                WatchResortRow(item: item, unit: unit, days: forecasts.days(for: item.resort))
                            }
                            .task(id: item.resort.id) { await forecasts.load(item.resort) }
                        }
                    }
                }
            }
            .navigationTitle("Ski")
            .navigationDestination(for: Resort.self) { WatchForecastView(resort: $0) }
        }
        .onAppear { if locator.location == nil { locator.requestLocation() } }
    }
}

struct WatchResortRow: View {
    let item: RankedResort
    let unit: DistanceUnit
    let days: [ForecastDay]?

    var body: some View {
        let imperial = unit == .miles
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(item.resort.name).font(.headline).lineLimit(2)
                PassBadges(resort: item.resort)
            }
            HStack {
                Text(unit.format(meters: item.meters)).foregroundStyle(.secondary)
                Spacer()
                if let days, let today = days.first {
                    WeatherSymbol.image(for: today.weatherCode)
                    let week = days.reduce(0) { $0 + $1.snowfallCm }
                    Text("\(Units.snow(cm: week, imperial: imperial))/14d").foregroundStyle(.blue)
                }
            }
            .font(.caption2.monospacedDigit())
        }
    }
}

struct WatchForecastView: View {
    let resort: Resort
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @EnvironmentObject private var forecasts: ForecastStore

    var body: some View {
        let imperial = unit == .miles
        List {
            if let days = forecasts.days(for: resort) {
                let (label, color) = SnowQuality.label(depthM: days.first?.snowDepthM, freshCm: days.first?.snowfallCm ?? 0)
                VStack(alignment: .leading) {
                    Text(label).font(.headline).foregroundStyle(color)
                    Text("Base \(days.first?.snowDepthM.map { Units.depth(m: $0, imperial: imperial) } ?? "—")")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(days) { day in
                    HStack(spacing: 6) {
                        WeatherSymbol.image(for: day.weatherCode)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(day.date, format: .dateTime.weekday(.abbreviated)).font(.headline)
                            Text("\(Units.temp(c: day.highC, imperial: imperial))/\(Units.temp(c: day.lowC, imperial: imperial)) · \(day.precipChance)%")
                                .font(.caption2).foregroundStyle(.secondary)
                            Text("\(Units.compass(day.windDirection)) \(Units.speed(kmh: day.windKmh, imperial: imperial))")
                                .font(.caption2)
                                .foregroundStyle(day.gustKmh >= 60 ? .orange : .secondary)
                        }
                        Spacer()
                        Text(Units.snow(cm: day.snowfallCm, imperial: imperial))
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(day.snowfallCm >= 1 ? .blue : .secondary)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(resort.name)
        .task { await forecasts.load(resort) }
    }
}
