import SwiftUI

struct ForecastView: View {
    let resort: Resort
    let imperial: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var days: [ForecastDay] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(resort.name).font(.title2.bold())
                        if resort.isIkon { IkonBadge() }
                    }
                    Text("14-day mountain forecast · \(resort.region), \(resort.country)")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            Group {
                if loading {
                    ProgressView("Loading forecast…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error {
                    VStack(spacing: 10) {
                        Image(systemName: "cloud.slash").font(.system(size: 36)).foregroundStyle(.secondary)
                        Text(error).multilineTextAlignment(.center)
                        Button("Try Again") { Task { await load() } }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            summary
                            Divider()
                            ForEach(days) { day in
                                ForecastRow(day: day, imperial: imperial)
                                Divider()
                            }
                        }
                    }
                }
            }
            Divider()
            Text("Weather data by Open-Meteo.com (CC BY 4.0). Snow depth is a model estimate near the base, not the resort's reported base.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal).padding(.vertical, 8)
        }
        .frame(width: 780, height: 560)
        .task { await load() }
    }

    private var summary: some View {
        let total = days.reduce(0) { $0 + $1.snowfallCm }
        let (label, color) = SnowQuality.label(depthM: days.first?.snowDepthM, freshCm: days.first?.snowfallCm ?? 0)
        return HStack(spacing: 24) {
            stat("14-day snowfall", Units.snow(cm: total, imperial: imperial))
            stat("Base depth now", days.first?.snowDepthM.map { Units.depth(m: $0, imperial: imperial) } ?? "—")
            VStack(alignment: .leading, spacing: 2) {
                Text("Conditions").font(.caption).foregroundStyle(.secondary)
                Text(label).font(.title3.bold()).foregroundStyle(color)
            }
            Spacer()
        }
        .padding()
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit())
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            days = try await ForecastService.forecast(for: resort)
        } catch {
            self.error = "Couldn't load the forecast. \(error.localizedDescription)"
        }
        loading = false
    }
}

struct ForecastRow: View {
    let day: ForecastDay
    let imperial: Bool

    var body: some View {
        let (quality, color) = SnowQuality.label(depthM: day.snowDepthM, freshCm: day.snowfallCm)
        HStack(spacing: 14) {
            VStack(alignment: .leading) {
                Text(day.date, format: .dateTime.weekday(.abbreviated)).font(.headline)
                Text(day.date, format: .dateTime.month(.abbreviated).day()).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 56, alignment: .leading)

            WeatherSymbol.image(for: day.weatherCode)
                .font(.title2)
                .frame(width: 32)

            column("Temp", "\(Units.temp(c: day.highC, imperial: imperial)) / \(Units.temp(c: day.lowC, imperial: imperial))", width: 92)
            column("Precip", "\(day.precipChance)%", width: 52)
            column("Snow", Units.snow(cm: day.snowfallCm, imperial: imperial), width: 60, highlight: day.snowfallCm >= 1)
            column("Wind", "\(Units.compass(day.windDirection)) \(Units.speed(kmh: day.windKmh, imperial: imperial))", width: 84)
            column("Gusts", Units.speed(kmh: day.gustKmh, imperial: imperial), width: 64, warn: day.gustKmh >= 60)
            column("Depth", day.snowDepthM.map { Units.depth(m: $0, imperial: imperial) } ?? "—", width: 56)
            Text(quality)
                .font(.caption.bold())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(color.opacity(0.18), in: Capsule())
                .foregroundStyle(color)
            Spacer(minLength: 0)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func column(_ title: String, _ value: String, width: CGFloat, highlight: Bool = false, warn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value)
                .font(.callout.monospacedDigit().weight(highlight || warn ? .semibold : .regular))
                .lineLimit(1)
                .foregroundStyle(warn ? .orange : highlight ? .blue : .primary)
        }
        .frame(width: width, alignment: .leading)
    }
}
