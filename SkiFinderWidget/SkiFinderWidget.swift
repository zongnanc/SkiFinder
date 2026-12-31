import WidgetKit
import SwiftUI
import CoreLocation

// MARK: - Data

struct WidgetResort: Identifiable {
    let resort: Resort
    let meters: Double
    let days: [ForecastDay]
    var id: String { resort.id }
}

struct SkiEntry: TimelineEntry {
    let date: Date
    let resorts: [WidgetResort]
    let message: String?
}

/// Gets one location fix for the widget, falling back to the last one it saw.
/// CLLocationManager needs a run loop, so it lives on the main actor; a timeout keeps the widget from hanging.
@MainActor
final class WidgetLocator: NSObject, CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var continuation: CheckedContinuation<CLLocation?, Never>?
    private static let latKey = "lastLat", lonKey = "lastLon"

    static var cached: CLLocation? {
        let d = UserDefaults.standard
        guard d.object(forKey: latKey) != nil else { return nil }
        return CLLocation(latitude: d.double(forKey: latKey), longitude: d.double(forKey: lonKey))
    }

    func current() async -> CLLocation? {
        let manager = CLLocationManager()
        self.manager = manager
        let status = manager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return Self.cached }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        let fix: CLLocation? = await withCheckedContinuation { c in
            continuation = c
            manager.requestLocation()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                self.finish(nil)
            }
        }
        if let fix {
            UserDefaults.standard.set(fix.coordinate.latitude, forKey: Self.latKey)
            UserDefaults.standard.set(fix.coordinate.longitude, forKey: Self.lonKey)
            return fix
        }
        return Self.cached
    }

    private func finish(_ location: CLLocation?) {
        continuation?.resume(returning: location)
        continuation = nil
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let last = locations.last
        Task { @MainActor in self.finish(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> SkiEntry { SkiEntry.sample }

    func getSnapshot(in context: Context, completion: @escaping (SkiEntry) -> Void) {
        if context.isPreview { completion(.sample); return }
        Task { completion(await load()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SkiEntry>) -> Void) {
        Task {
            let entry = await load()
            let next = Calendar.current.date(byAdding: .hour, value: entry.message == nil ? 1 : 0, to: .now)!
                .addingTimeInterval(entry.message == nil ? 0 : 15 * 60)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    private func load() async -> SkiEntry {
        let locator = await WidgetLocator()
        guard let here = await locator.current() else {
            return SkiEntry(date: .now, resorts: [], message: "Open SkiFinder once and allow location.")
        }
        let nearest = RankedResort.nearest(to: here, in: ResortStore.load(), pass: .all, count: 5)
        let results = await withTaskGroup(of: WidgetResort?.self) { group in
            for item in nearest {
                group.addTask {
                    guard let days = try? await ForecastService.forecast(for: item.resort) else { return nil }
                    return WidgetResort(resort: item.resort, meters: item.meters ?? 0, days: days)
                }
            }
            var out: [WidgetResort] = []
            for await r in group { if let r { out.append(r) } }
            return out.sorted { $0.meters < $1.meters }
        }
        if results.isEmpty {
            return SkiEntry(date: .now, resorts: [], message: "Couldn't load the forecast. Will retry soon.")
        }
        return SkiEntry(date: .now, resorts: results, message: nil)
    }
}

// MARK: - Views

struct SkiWidgetView: View {
    let entry: SkiEntry
    @Environment(\.widgetFamily) private var family
    private let imperial = Locale.current.measurementSystem != .metric

    var body: some View {
        if let message = entry.message {
            VStack(spacing: 6) {
                Image(systemName: "mountain.2.fill").font(.title2).foregroundStyle(.blue)
                Text(message).font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: family == .systemLarge ? 6 : 2) {
                header
                if let first = entry.resorts.first {
                    dayHeader(first.days)
                }
                ForEach(entry.resorts.prefix(5)) { r in
                    row(r)
                    if family == .systemLarge && r.id != entry.resorts.prefix(5).last?.id {
                        Divider()
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Image(systemName: "mountain.2.fill").foregroundStyle(.blue)
            Text("Nearest Resorts").font(.caption.bold())
            Spacer()
            QualityLegend(fontSize: 8)
        }
    }

    private func dayHeader(_ days: [ForecastDay]) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            ForEach(days.prefix(7)) { d in
                Text(Calendar.current.isDateInToday(d.date) ? "Now" : d.date.formatted(.dateTime.weekday(.narrow)))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: cellWidth)
            }
        }
    }

    private func miniBadge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 7, weight: .heavy))
            .padding(.horizontal, 3).padding(.vertical, 1)
            .background(color, in: RoundedRectangle(cornerRadius: 2))
            .foregroundStyle(.white)
    }

    private var cellWidth: CGFloat { family == .systemLarge ? 26 : 22 }

    private func row(_ r: WidgetResort) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    Text(r.resort.name)
                        .font(.system(size: family == .systemLarge ? 13 : 11, weight: .semibold))
                        .lineLimit(1)
                    if r.resort.isIkon { miniBadge("IKON", Color(red: 0, green: 0.2, blue: 0.4)) }
                    if r.resort.isEpic { miniBadge("EPIC", Color(red: 0.13, green: 0.13, blue: 0.16)) }
                }
                if family == .systemLarge {
                    Text((imperial ? DistanceUnit.miles : .kilometers).format(meters: r.meters))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 2)
            HStack(spacing: 0) {
            ForEach(r.days.prefix(7)) { d in
                let q = QualityKey(day: d)
                VStack(spacing: 0) {
                    if family == .systemLarge {
                        WeatherSymbol.image(for: d.weatherCode).font(.system(size: 12)).frame(height: 15)
                    }
                    let snowy = d.snowfallCm >= (imperial ? 1.27 : 0.5)
                    if snowy {
                        Text(Units.snow(cm: d.snowfallCm, imperial: imperial))
                            .font(.system(size: family == .systemLarge ? 10 : 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(q.color)
                            .minimumScaleFactor(0.7)
                    } else {
                        Circle().fill(q.color.opacity(0.8)).frame(width: 4, height: 4).frame(height: 11)
                    }
                }
                .frame(width: cellWidth)
            }
            }
        }
    }
}

struct SkiFinderWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkiFinderNearest", provider: Provider()) { entry in
            SkiWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Nearest Ski Resorts")
        .description("Your 5 closest resorts with 7 days of snowfall.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

@main
struct SkiFinderWidgetBundle: WidgetBundle {
    var body: some Widget { SkiFinderWidget() }
}

extension SkiEntry {
    static var sample: SkiEntry {
        let names = ["Alpental", "The Summit at Snoqualmie", "Stevens Pass", "Crystal Mountain", "White Pass"]
        let snow: [[Double]] = [[23, 10, 15, 10, 0, 0, 22], [15, 12, 15, 10, 0, 0, 22], [20, 12, 12, 3, 0, 0, 12], [10, 8, 33, 3, 0, 0, 33], [33, 15, 23, 5, 0, 0, 30]]
        let resorts = names.enumerated().map { i, n in
            WidgetResort(
                resort: Resort(name: n, region: "Washington", country: "USA", latitude: 47, longitude: -121, ikon: i != 2 && i != 4),
                meters: Double(58_000 + i * 15_000),
                days: (0..<7).map { d in
                    ForecastDay(date: Calendar.current.date(byAdding: .day, value: d, to: .now)!, weatherCode: snow[i][d] > 0 ? 73 : 3,
                                highC: -2, lowC: -8, snowfallCm: snow[i][d], precipChance: 80, windKmh: 15, gustKmh: 30,
                                windDirection: 270, snowDepthM: 1.0)
                })
        }
        return SkiEntry(date: .now, resorts: resorts, message: nil)
    }
}

