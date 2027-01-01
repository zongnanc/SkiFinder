import Foundation
import CoreLocation

/// One ski resort. Coordinates are approximate base-area locations.
struct Resort: Identifiable, Codable, Hashable {
    let name: String
    let region: String
    let country: String
    let latitude: Double
    let longitude: Double
    /// True when the resort is on the Ikon Pass. Optional so older lists still load.
    var ikon: Bool? = nil
    /// True when the resort is on the Epic Pass.
    var epic: Bool? = nil
    /// Such as "America/Denver".
    var timeZone: String? = nil

    var isIkon: Bool { ikon ?? false }
    var isEpic: Bool { epic ?? false }

    var id: String { "\(name)|\(latitude)|\(longitude)" }
    var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
    /// The resort's own clock. In a list without time zones, about right from how far east it is.
    var clock: TimeZone { timeZone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: Int((longitude / 15).rounded()) * 3600) ?? .current }
}

/// Loads the resort list. A list the user imported (saved in Application Support)
/// wins over the starter list bundled with the app.
enum ResortStore {
    static var customListURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SkiFinder", isDirectory: true)
            .appendingPathComponent("resorts.json")
    }

    static var isUsingCustomList: Bool {
        FileManager.default.fileExists(atPath: customListURL.path)
    }

    static func load() -> [Resort] {
        if let custom = try? decode(from: customListURL) { return custom }
        guard let url = Bundle.main.url(forResource: "resorts", withExtension: "json") else { return [] }
        return (try? decode(from: url)) ?? []
    }

    /// Validates the file, then copies it in as the custom list.
    static func importList(from url: URL) throws -> [Resort] {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let resorts = try decode(from: url)
        let dir = customListURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(resorts)
        try data.write(to: customListURL, options: .atomic)
        return resorts
    }

    static func resetToBundled() -> [Resort] {
        try? FileManager.default.removeItem(at: customListURL)
        return load()
    }

    private static func decode(from url: URL) throws -> [Resort] {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([Resort].self, from: data)
    }
}

/// Which maps service the map button opens.
enum MapsApp: String, CaseIterable, Identifiable {
    case apple, google
    var id: String { rawValue }
    var title: String { self == .apple ? "Apple Maps" : "Google Maps" }

    func url(for resort: Resort) -> URL? {
        switch self {
        case .apple:
            var c = URLComponents(string: "https://maps.apple.com/")!
            c.queryItems = [
                URLQueryItem(name: "ll", value: "\(resort.latitude),\(resort.longitude)"),
                URLQueryItem(name: "q", value: resort.name),
            ]
            return c.url
        case .google:
            var c = URLComponents(string: "https://www.google.com/maps/search/")!
            c.queryItems = [
                URLQueryItem(name: "api", value: "1"),
                URLQueryItem(name: "query", value: "\(resort.name), \(resort.region)"),
            ]
            return c.url
        }
    }
}

enum DistanceUnit: String, CaseIterable, Identifiable {
    case kilometers = "km"
    case miles = "mi"
    var id: String { rawValue }

    func format(meters: Double) -> String {
        let value = self == .kilometers ? meters / 1000 : meters / 1609.344
        return value < 10
            ? String(format: "%.1f %@", value, rawValue)
            : String(format: "%.0f %@", value, rawValue)
    }
}

struct RankedResort: Identifiable {
    let rank: Int
    let resort: Resort
    /// Nil when the location isn't known yet (search still works without it).
    let meters: Double?
    var id: String { resort.id }

    func distanceText(_ unit: DistanceUnit) -> String {
        meters.map { unit.format(meters: $0) } ?? "–"
    }

    static func nearest(to here: CLLocation?, in resorts: [Resort], pass: PassFilter, count: Int) -> [RankedResort] {
        guard let here else { return [] }
        let sorted = resorts
            .filter { pass.includes($0) }
            .map { (resort: $0, meters: here.distance(from: $0.location)) }
            .sorted { $0.meters < $1.meters }
            .prefix(count)
        return sorted.enumerated().map { index, item in
            RankedResort(rank: index + 1, resort: item.resort, meters: item.meters)
        }
    }

    /// Searches the whole list by name, region or country. Name matches come first,
    /// then nearest first (or alphabetical while the location is unknown).
    static func search(_ query: ResortQuery, near here: CLLocation?, in resorts: [Resort],
                       pass: PassFilter, count: Int = .max) -> [RankedResort] {
        let hits = resorts
            .filter { pass.includes($0) }
            .compactMap { resort in
                query.match(resort).map { (resort: resort, match: $0, meters: here?.distance(from: resort.location)) }
            }
            .sorted { a, b in
                if a.match != b.match { return a.match < b.match }
                if let x = a.meters, let y = b.meters { return x < y }
                return a.resort.name.localizedStandardCompare(b.resort.name) == .orderedAscending
            }
            .prefix(count)
        return hits.enumerated().map { index, item in
            RankedResort(rank: index + 1, resort: item.resort, meters: item.meters)
        }
    }
}

/// What someone typed in the search bar. Ignores case, accents and punctuation, so
/// "kitzbuhel" finds Kitzbühel and "mount hood" finds Mt. Hood.
struct ResortQuery {
    enum Match: Int, Comparable {
        case name, place
        static func < (a: Match, b: Match) -> Bool { a.rawValue < b.rawValue }
    }

    private let words: [String]
    private let joined: String

    init(_ text: String) {
        words = Self.words(in: text, splitApostrophes: false)
        joined = words.joined()
    }

    var isEmpty: Bool { words.isEmpty }

    func match(_ resort: Resort) -> Match? {
        guard !isEmpty else { return nil }
        let entry = Self.entry(for: resort)
        if allWordsStart(in: entry.name) { return .name }
        // "snow bird" finds Snowbird, and "bowl" finds Skibowl.
        if joined.count >= 3, entry.joinedName.contains(joined) { return .name }
        return allWordsStart(in: entry.name + entry.place) ? .place : nil
    }

    /// A resort's searchable words, kept so that typing stays fast.
    private final class Entry {
        let name: [String], joinedName: String, place: [String]
        init(_ resort: Resort) {
            name = ResortQuery.searchWords(for: resort.name)
            joinedName = ResortQuery.words(in: resort.name, splitApostrophes: false).joined()
            place = ResortQuery.searchWords(for: "\(resort.region) \(resort.country)")
        }
    }

    private static let entries = NSCache<NSString, Entry>()

    private static func entry(for resort: Resort) -> Entry {
        let key = "\(resort.id)|\(resort.region)|\(resort.country)" as NSString
        if let known = entries.object(forKey: key) { return known }
        let new = Entry(resort)
        entries.setObject(new, forKey: key)
        return new
    }

    private func allWordsStart(in candidates: [String]) -> Bool {
        words.allSatisfy { word in candidates.contains { $0.hasPrefix(word) } }
    }

    private static let sameMeaning = ["mt": "mount", "mount": "mt", "st": "saint", "saint": "st", "ste": "sainte"]

    private static func searchWords(for text: String) -> [String] {
        let base = words(in: text, splitApostrophes: false) + words(in: text, splitApostrophes: true)
        return base + base.compactMap { sameMeaning[$0] }
    }

    private static func words(in text: String, splitApostrophes: Bool) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "['’‘]", with: splitApostrophes ? " " : "", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}

/// Which resorts to list: all of them, or only one season pass.
enum PassFilter: String, CaseIterable, Identifiable {
    case all, ikon, epic
    var id: String { rawValue }
    var title: String {
        switch self { case .all: "All"; case .ikon: "Ikon"; case .epic: "Epic" }
    }
    func includes(_ r: Resort) -> Bool {
        switch self { case .all: true; case .ikon: r.isIkon; case .epic: r.isEpic }
    }
}
