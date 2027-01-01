import SwiftUI

struct PhoneForecastView: View {
    let resort: Resort
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @AppStorage("mapsApp") private var mapsApp: MapsApp = .apple
    @EnvironmentObject private var forecasts: ForecastStore
    @Environment(\.openURL) private var openURL

    private var imperial: Bool { unit == .miles }
    private var days: [ForecastDay]? { forecasts.days(for: resort) }

    var body: some View {
        List {
            if let entry = TrailMaps.entry(for: resort) {
                Section {
                    NavigationLink(value: entry) { Label("Resort Map", systemImage: "figure.skiing.downhill").font(.headline) }
                }
            }
            if let days, !days.isEmpty {
                Section {
                    let total = days.reduce(0) { $0 + $1.snowfallCm }
                    let (label, color) = SnowQuality.label(depthM: days.first?.snowDepthM, freshCm: days.first?.snowfallCm ?? 0)
                    HStack {
                        stat("14-day snow", Units.snow(cm: total, imperial: imperial))
                        Spacer()
                        stat("Base now", days.first?.snowDepthM.map { Units.depth(m: $0, imperial: imperial) } ?? "—")
                        Spacer()
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Conditions").font(.caption).foregroundStyle(.secondary)
                            Text(label).font(.headline).foregroundStyle(color)
                        }
                    }
                }
                Section {
                    ForEach(days) { day in PhoneDayRow(day: day, imperial: imperial) }
                } header: {
                    HStack {
                        Text("14-day forecast")
                        Spacer()
                        InfoButton(title: "Forecast", notes: [
                            InfoNote("ruler", "Snow depth is a model estimate near the base, not the resort's reported base."),
                            InfoNote("snowflake", "The colors show the snow at the resort:"),
                        ] + InfoNote.snowColors) { DataCredits(resorts: false) }
                    }
                }
                Section {
                    ForEach(MapsApp.allCases) { app in
                        Button {
                            if let url = app.url(for: resort) { openURL(url) }
                        } label: {
                            Label("Open in \(app.title)", systemImage: "map")
                        }
                    }
                }
            } else {
                HStack { Spacer(); ProgressView("Loading forecast…"); Spacer() }
            }
        }
        .navigationTitle(resort.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if resort.isIkon || resort.isEpic { ToolbarItem(placement: .topBarTrailing) { PassBadges(resort: resort) } }
        }
        .task { await forecasts.load(resort) }
        .refreshable { await forecasts.load(resort) }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
        }
    }
}

struct PhoneDayRow: View {
    let day: ForecastDay
    let imperial: Bool

    var body: some View {
        let (quality, color) = SnowQuality.label(depthM: day.snowDepthM, freshCm: day.snowfallCm)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                WeatherSymbol.image(for: day.weatherCode)
                    .font(.title2)
                    .frame(width: 34)
                VStack(alignment: .leading) {
                    Text(day.date, format: .dateTime.weekday(.wide)).font(.headline)
                    Text(day.date, format: .dateTime.month(.abbreviated).day()).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(quality)
                    .font(.caption.bold())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(color.opacity(0.18), in: Capsule())
                    .foregroundStyle(color)
            }
            HStack(spacing: 0) {
                cell("Temp", "\(Units.temp(c: day.highC, imperial: imperial))/\(Units.temp(c: day.lowC, imperial: imperial))")
                cell("Precip", "\(day.precipChance)%")
                cell("Snow", Units.snow(cm: day.snowfallCm, imperial: imperial), tint: day.snowfallCm >= 1 ? .blue : nil)
                cell("Wind", "\(Units.compass(day.windDirection)) \(Units.speed(kmh: day.windKmh, imperial: imperial))")
                cell("Depth", day.snowDepthM.map { Units.depth(m: $0, imperial: imperial) } ?? "—")
            }
            if day.gustKmh >= 60 {
                Label("Gusts to \(Units.speed(kmh: day.gustKmh, imperial: imperial)), lifts may close", systemImage: "wind")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 4)
    }

    private func cell(_ title: String, _ value: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.monospacedDigit().weight(tint == nil ? .regular : .semibold))
                .foregroundStyle(tint ?? .primary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
