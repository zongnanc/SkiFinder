import SwiftUI

/// One day of mountain weather from Open-Meteo (free, no API key).
struct ForecastDay: Identifiable {
    let date: Date
    let weatherCode: Int
    let highC: Double
    let lowC: Double
    let snowfallCm: Double
    let precipChance: Int
    let windKmh: Double
    let gustKmh: Double
    let windDirection: Double
    let snowDepthM: Double?
    var id: Date { date }
}

/// One hour of it, for what falls on the 3D map.
struct ForecastHour {
    let start: Date
    let snowfallCm: Double
    /// Rain and showers, without the snow.
    let rainMm: Double
    let tempC: Double
    let windKmh: Double
    let gustKmh: Double
    let windDirection: Double
    let weatherCode: Int

    // The forecast's smallest amounts are 0.07 cm of snow and 0.1 mm of rain.
    var hasSnow: Bool { snowfallCm >= 0.05 }
    var hasRain: Bool { rainMm >= 0.05 }

    func symbol(isNight: Bool) -> String {
        switch weatherCode {
        case 0 where isNight: "moon.stars.fill"
        case 1 where isNight, 2 where isNight: "cloud.moon.fill"
        default: WeatherSymbol.name(for: weatherCode)
        }
    }
}

enum ForecastError: LocalizedError {
    case badResponse
    var errorDescription: String? { "The forecast service sent an unexpected reply." }
}

enum ForecastService {
    /// Days of forecast to fetch (Open-Meteo allows up to 16).
    static let days = 14

    private struct Response: Decodable {
        struct Daily: Decodable {
            let time: [String]
            let weather_code: [Int?]
            let temperature_2m_max: [Double?]
            let temperature_2m_min: [Double?]
            let snowfall_sum: [Double?]
            let precipitation_probability_max: [Int?]
            let wind_speed_10m_max: [Double?]
            let wind_gusts_10m_max: [Double?]
            let wind_direction_10m_dominant: [Double?]
        }
        struct Hourly: Decodable {
            let time: [String]
            let snow_depth: [Double?]
        }
        let daily: Daily
        let hourly: Hourly
    }

    static func forecast(for resort: Resort) async throws -> [ForecastDay] {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(resort.latitude)),
            URLQueryItem(name: "longitude", value: String(resort.longitude)),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,snowfall_sum,precipitation_probability_max,wind_speed_10m_max,wind_gusts_10m_max,wind_direction_10m_dominant"),
            URLQueryItem(name: "hourly", value: "snow_depth"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: String(days)),
        ]
        let (data, response) = try await URLSession.shared.data(from: components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ForecastError.badResponse }
        let r = try JSONDecoder().decode(Response.self, from: data)

        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")

        // Snow depth is hourly only: use the 8 AM reading of each day (ski-morning conditions).
        var depthByDay: [String: Double] = [:]
        for (i, t) in r.hourly.time.enumerated() where t.hasSuffix("T08:00") {
            if let d = r.hourly.snow_depth[i] { depthByDay[String(t.prefix(10))] = d }
        }

        let d = r.daily
        return d.time.indices.compactMap { i in
            guard let date = dayFormatter.date(from: d.time[i]) else { return nil }
            return ForecastDay(
                date: date,
                weatherCode: d.weather_code[i] ?? 0,
                highC: d.temperature_2m_max[i] ?? 0,
                lowC: d.temperature_2m_min[i] ?? 0,
                snowfallCm: d.snowfall_sum[i] ?? 0,
                precipChance: d.precipitation_probability_max[i] ?? 0,
                windKmh: d.wind_speed_10m_max[i] ?? 0,
                gustKmh: d.wind_gusts_10m_max[i] ?? 0,
                windDirection: d.wind_direction_10m_dominant[i] ?? 0,
                snowDepthM: depthByDay[d.time[i]]
            )
        }
    }

    private struct Hours: Decodable {
        struct Hourly: Decodable {
            let time: [Double]
            let snowfall: [Double?]
            let rain: [Double?]
            let showers: [Double?]
            let temperature_2m: [Double?]
            let wind_speed_10m: [Double?]
            let wind_gusts_10m: [Double?]
            let wind_direction_10m: [Double?]
            let weather_code: [Int?]
        }
        let hourly: Hourly
    }

    /// Hour by hour, for at least the next 24 hours.
    static func hours(for resort: Resort) async throws -> [ForecastHour] {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(resort.latitude)),
            URLQueryItem(name: "longitude", value: String(resort.longitude)),
            URLQueryItem(name: "hourly", value: "snowfall,rain,showers,temperature_2m,wind_speed_10m,wind_gusts_10m,wind_direction_10m,weather_code"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
            URLQueryItem(name: "forecast_days", value: "3"),
        ]
        let (data, response) = try await URLSession.shared.data(from: components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ForecastError.badResponse }
        let h = try JSONDecoder().decode(Hours.self, from: data).hourly
        // Snow, rain, gusts and the kind of weather are for the hour that ends at each time. The rest is for the time itself.
        return h.time.indices.dropLast().map { i in
            ForecastHour(
                start: Date(timeIntervalSince1970: h.time[i]),
                snowfallCm: h.snowfall[i + 1] ?? 0,
                rainMm: (h.rain[i + 1] ?? 0) + (h.showers[i + 1] ?? 0),
                tempC: h.temperature_2m[i] ?? 0,
                windKmh: h.wind_speed_10m[i] ?? 0,
                gustKmh: h.wind_gusts_10m[i + 1] ?? 0,
                windDirection: h.wind_direction_10m[i] ?? 0,
                weatherCode: h.weather_code[i + 1] ?? 3
            )
        }
    }
}

/// Simple snow-quality rating from base depth plus fresh snow.
/// One color scale for snow quality, shared by the Mac app, iPhone app, Watch and widget.
enum QualityKey: CaseIterable {
    case powder, good, fair, poor

    init(depthM: Double?, freshCm: Double) {
        if freshCm >= 15 { self = .powder; return }
        guard let depth = depthM else { self = .fair; return }
        switch depth {
        case ..<0.5: self = .poor
        case ..<1.0: self = .fair
        default: self = .good
        }
    }

    init(day d: ForecastDay) { self.init(depthM: d.snowDepthM, freshCm: d.snowfallCm) }

    var title: String {
        switch self { case .powder: "Powder"; case .good: "Good"; case .fair: "Fair"; case .poor: "Thin" }
    }

    var color: Color {
        switch self {
        case .powder: Self.color((0.55, 0.25, 0.95), onBlack: (0.74, 0.53, 1.0))
        case .good: Self.color((0.10, 0.62, 0.30), onBlack: (0.25, 0.80, 0.45))
        case .fair: Self.color((0.85, 0.55, 0.0), onBlack: (1.0, 0.72, 0.20))
        case .poor: Self.color((0.88, 0.22, 0.18), onBlack: (1.0, 0.45, 0.40))
        }
    }

    /// Brighter at night, when the iPhone app is black.
    private static func color(_ day: (Double, Double, Double), onBlack night: (Double, Double, Double)) -> Color {
        #if os(iOS)
        Color(UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? night : day
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        Color(red: day.0, green: day.1, blue: day.2)
        #endif
    }
}

/// Small "• Powder • Good • Fair • Thin" key.
struct QualityLegend: View {
    var fontSize: CGFloat = 10
    var body: some View {
        HStack(spacing: fontSize * 0.8) {
            ForEach(QualityKey.allCases, id: \.self) { q in
                HStack(spacing: 3) {
                    Circle().fill(q.color).frame(width: fontSize * 0.6, height: fontSize * 0.6)
                    Text(q.title).font(.system(size: fontSize)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

enum SnowQuality {
    /// Detailed label, colored with the shared quality scale.
    static func label(depthM: Double?, freshCm: Double) -> (String, Color) {
        let color = QualityKey(depthM: depthM, freshCm: freshCm).color
        if freshCm >= 15 { return ("Powder day", color) }
        guard let depth = depthM else { return ("Unknown", .secondary) }
        switch depth {
        case ..<0.15: return ("Little snow", color)
        case ..<0.5: return ("Thin base", color)
        case ..<1.0: return ("Fair", color)
        case ..<1.5: return ("Good", color)
        default: return ("Deep base", color)
        }
    }
}

enum Units {
    static func temp(c: Double, imperial: Bool) -> String {
        let v = Int((imperial ? c * 9 / 5 + 32 : c).rounded())
        return "\(v)°\(imperial ? "F" : "C")"
    }
    static func snow(cm: Double, imperial: Bool) -> String {
        if imperial {
            let inches = cm / 2.54
            return inches < 0.5 ? "0\"" : String(format: "%.0f\"", inches)
        }
        return cm < 0.5 ? "0 cm" : String(format: "%.0f cm", cm)
    }
    static func depth(m: Double, imperial: Bool) -> String {
        imperial ? String(format: "%.0f\"", m * 39.37) : String(format: "%.0f cm", m * 100)
    }
    static func speed(kmh: Double, imperial: Bool) -> String {
        imperial ? String(format: "%.0f mph", kmh / 1.609) : String(format: "%.0f km/h", kmh)
    }
    static func compass(_ degrees: Double) -> String {
        let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return points[Int((degrees + 22.5).truncatingRemainder(dividingBy: 360) / 45) % 8]
    }
}

enum WeatherSymbol {
    /// Tinted icon that reads well in both light and dark mode.
    static func image(for code: Int) -> some View {
        Image(systemName: name(for: code))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(color(for: code))
    }

    static func color(for code: Int) -> Color {
        switch code {
        case 0, 1, 2: return .orange
        case 71...77, 85, 86: return .cyan
        case 51...67, 80...82: return .blue
        case 95...99: return .purple
        default: return .gray
        }
    }

    /// WMO weather codes → SF Symbols.
    static func name(for code: Int) -> String {
        switch code {
        case 0: return "sun.max.fill"
        case 1, 2: return "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }
}

struct IkonBadge: View {
    var body: some View {
        Text("IKON")
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .tracking(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(red: 0.0, green: 0.2, blue: 0.4), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(.white)
            .help("On the Ikon Pass (2026/27)")
    }
}

struct EpicBadge: View {
    var body: some View {
        Text("EPIC")
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .tracking(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(red: 0.13, green: 0.13, blue: 0.16), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.35), lineWidth: 0.5))
            .foregroundStyle(.white)
            .help("On the Epic Pass (2026/27)")
    }
}

/// IKON and/or EPIC badges for a resort.
struct PassBadges: View {
    let resort: Resort
    var body: some View {
        HStack(spacing: 3) {
            if resort.isIkon { IkonBadge() }
            if resort.isEpic { EpicBadge() }
        }
    }
}

/// Keeps forecasts in memory so the list can show a strip for each resort without refetching.
@MainActor
final class ForecastStore: ObservableObject {
    @Published private(set) var forecasts: [String: [ForecastDay]] = [:]
    private var inFlight: [String: Task<[ForecastDay]?, Never>] = [:]
    private var fetchedAt: [String: Date] = [:]
    @Published private var hours: [String: [ForecastHour]] = [:]
    private var hoursAt: [String: Date] = [:]

    func days(for resort: Resort) -> [ForecastDay]? { forecasts[resort.id] }

    func load(_ resort: Resort) async {
        let key = resort.id
        if let t = fetchedAt[key], Date().timeIntervalSince(t) < 30 * 60 { return }
        guard inFlight[key] == nil else { return }
        // Its own task, so a row that leaves the screen (say, while typing a search)
        // doesn't cancel a download that another list is about to show.
        let download = Task { try? await ForecastService.forecast(for: resort) }
        inFlight[key] = download
        defer { inFlight[key] = nil }
        if let days = await download.value {
            forecasts[key] = days
            fetchedAt[key] = Date()
        }
    }

    /// The hour that `time` is in. Nil until the hours are loaded.
    func hour(for resort: Resort, at time: Date) -> ForecastHour? {
        hours[resort.id]?.last { $0.start <= time && time < $0.start + 3600 }
    }

    /// New hours at most every half hour. Without a connection the last ones are good for a day or more.
    func loadHours(_ resort: Resort) async {
        if let t = hoursAt[resort.id], Date().timeIntervalSince(t) < 30 * 60 { return }
        guard let new = try? await ForecastService.hours(for: resort) else { return }
        hours[resort.id] = new
        hoursAt[resort.id] = Date()
    }
}

/// A one-line 14-day strip (a small gap separates the two weeks): weekday, icon, fresh snow. Hover a day for details.
struct ForecastStrip: View {
    let days: [ForecastDay]?
    let imperial: Bool

    var body: some View {
        HStack(spacing: 2) {
            if let days, !days.isEmpty {
                ForEach(days) { day in
                    VStack(spacing: 1) {
                        Text(day.date, format: .dateTime.weekday(.narrow))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                        WeatherSymbol.image(for: day.weatherCode)
                            .font(.system(size: 12))
                            .frame(height: 14)
                        let snowy = day.snowfallCm >= (imperial ? 1.27 : 0.5)
                        let q = QualityKey(day: day)
                        if snowy {
                            Text(Units.snow(cm: day.snowfallCm, imperial: imperial))
                                .font(.system(size: 9, weight: .bold).monospacedDigit())
                                .foregroundStyle(q.color)
                        } else {
                            Circle().fill(q.color.opacity(0.8)).frame(width: 4, height: 4).frame(height: 11)
                        }
                    }
                    .frame(width: 22)
                    .padding(.leading, day.id == days.dropFirst(7).first?.id ? 6 : 0)
                    .help(tooltip(day))
                }
            } else {
                ProgressView().controlSize(.small).frame(width: 22 * 14 + 6, height: 34)
            }
        }
    }

    private func tooltip(_ d: ForecastDay) -> String {
        let date = d.date.formatted(.dateTime.weekday(.wide).month().day())
        return "\(date): \(Units.temp(c: d.highC, imperial: imperial))/\(Units.temp(c: d.lowC, imperial: imperial)), "
            + "\(d.precipChance)% precip, snow \(Units.snow(cm: d.snowfallCm, imperial: imperial)), "
            + "wind \(Units.compass(d.windDirection)) \(Units.speed(kmh: d.windKmh, imperial: imperial)) "
            + "(gusts \(Units.speed(kmh: d.gustKmh, imperial: imperial)))"
            + (d.snowDepthM.map { ", base \(Units.depth(m: $0, imperial: imperial))" } ?? "")
    }
}
