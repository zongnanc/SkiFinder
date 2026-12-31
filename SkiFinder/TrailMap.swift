import Foundation
import CoreLocation
import MapKit

/// A run or a lift on a trail map.
struct TrailFeature: Identifiable {
    enum Difficulty: String, Codable {
        case novice, easy, intermediate, advanced, expert, freeride, extreme
    }
    enum Kind: Equatable {
        case run(Difficulty?)
        case park
        case connection
        case lift(String)
    }

    let id: Int
    let name: String?
    let kind: Kind
    /// True when the points outline an area instead of following a line.
    let isArea: Bool
    let isGladed: Bool
    let points: [MKMapPoint]

    var isLift: Bool { if case .lift = kind { return true } else { return false } }

    /// Map points from `p` to this feature. Zero inside an area.
    func distance(to p: MKMapPoint) -> Double {
        guard var a = isArea ? points.last : points.first else { return .infinity }
        var best = Double.infinity
        var inside = false
        for b in points {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
            best = min(best, hypot(p.x - a.x - t * dx, p.y - a.y - t * dy))
            if isArea, (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            a = b
        }
        return inside ? 0 : best
    }
}

/// The runs and lifts of one resort, bundled with the app so it works without a signal.
/// Built by tools/build_maps.py from OpenSkiMap data (ODbL).
final class TrailMap {
    let features: [TrailFeature]
    /// The compass direction that puts the top of the mountain at the top of the screen.
    let bearing: Double
    /// Europe and Japan color their runs differently from North America.
    let convention: String
    /// Terrain heights, for the elevation lines.
    fileprivate(set) var elevation: TrailElevation?

    private struct File: Decodable {
        struct Run: Decodable { let n: String?; let d: TrailFeature.Difficulty?; let u: String?; let g: Int?; let a: Int?; let p: String }
        struct Lift: Decodable { let n: String?; let t: String; let a: Int?; let p: String }
        let convention: String?
        let bearing: Double
        let runs: [Run]
        let lifts: [Lift]
    }

    init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        var all: [TrailFeature] = []
        for r in file.runs {
            let kind: TrailFeature.Kind = r.u == "park" ? .park : r.u == "connection" ? .connection : .run(r.d)
            all.append(TrailFeature(id: all.count, name: r.n, kind: kind, isArea: r.a == 1, isGladed: r.g == 1, points: Self.decode(r.p)))
        }
        for l in file.lifts {
            all.append(TrailFeature(id: all.count, name: l.n, kind: .lift(l.t), isArea: l.a == 1, isGladed: false, points: Self.decode(l.p)))
        }
        features = all
        bearing = file.bearing
        convention = file.convention ?? "north_america"
    }

    /// The closest run or lift, and how many meters away it is.
    func nearest(to here: CLLocationCoordinate2D, where include: (TrailFeature) -> Bool = { _ in true }) -> (feature: TrailFeature, meters: Double)? {
        let p = MKMapPoint(here)
        let scale = MKMetersPerMapPointAtLatitude(here.latitude)
        return features.lazy.filter(include)
            .map { (feature: $0, meters: $0.distance(to: p) * scale) }
            .min { $0.meters < $1.meters }
    }

    /// Google's encoded polyline format.
    private static func decode(_ text: String) -> [MKMapPoint] {
        var points: [MKMapPoint] = []
        var lat = 0, lon = 0, value = 0, shift = 0, isLat = true
        for byte in text.utf8 {
            let bits = Int(byte) - 63
            value |= (bits & 0x1f) << shift
            shift += 5
            guard bits < 0x20 else { continue }
            let delta = value & 1 == 1 ? ~(value >> 1) : value >> 1
            if isLat { lat += delta } else {
                lon += delta
                points.append(MKMapPoint(CLLocationCoordinate2D(latitude: Double(lat) / 1e5, longitude: Double(lon) / 1e5)))
            }
            isLat.toggle()
            value = 0
            shift = 0
        }
        return points
    }
}

/// Finds and loads the bundled trail maps.
@MainActor
enum TrailMaps {
    struct Entry: Decodable, Identifiable, Hashable {
        let name: String
        let file: String
        let latitude: Double
        let longitude: Double
        /// South, west, north, east.
        let box: [Double]
        var id: String { file }

        func contains(_ c: CLLocationCoordinate2D, margin meters: Double) -> Bool {
            let lat = meters / 110_574
            let lon = lat / max(0.1, cos(c.latitude * .pi / 180))
            return c.latitude > box[0] - lat && c.latitude < box[2] + lat
                && c.longitude > box[1] - lon && c.longitude < box[3] + lon
        }
    }

    static var folder = Bundle.main.url(forResource: "ResortMaps", withExtension: nil)

    static let entries: [Entry] = {
        guard let url = folder?.appendingPathComponent("index.json"), let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }()

    private static var loaded: [String: TrailMap] = [:]

    static func map(for entry: Entry) -> TrailMap? {
        if let known = loaded[entry.file] { return known }
        guard let url = folder?.appendingPathComponent(entry.file + ".json"),
              let data = try? Data(contentsOf: url), let map = try? TrailMap(data: data) else { return nil }
        map.elevation = (try? Data(contentsOf: url.deletingPathExtension().appendingPathExtension("elev"))).flatMap(TrailElevation.init)
        if loaded.count > 8 { loaded.removeAll() }
        loaded[entry.file] = map
        return map
    }

    /// Imported lists can have slightly different coordinates, so match on the name and roughly the place.
    static func entry(for resort: Resort) -> Entry? {
        entries.first {
            $0.name == resort.name
                && CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: resort.location) < 15_000
        }
    }

    /// The resort whose runs and lifts are closest, if any is within `meters`.
    static func resort(at here: CLLocationCoordinate2D, within meters: Double) -> (entry: Entry, meters: Double)? {
        entries.lazy
            .filter { $0.contains(here, margin: meters) }
            .compactMap { entry in map(for: entry)?.nearest(to: here).map { (entry: entry, meters: $0.meters) } }
            .filter { $0.meters <= meters }
            .min { $0.meters < $1.meters }
    }
}

/// Decides whether a series of locations is inside a ski resort. Getting in takes one good
/// location within 500 m of a run or lift, which covers the base area and parking.
/// Getting out takes three in a row beyond 800 m, so one bad GPS reading doesn't stop tracking.
@MainActor
struct ResortGate {
    static let enterMeters = 500.0
    static let exitMeters = 800.0
    static let worstAccuracy = 200.0

    private(set) var current: TrailMaps.Entry?
    private var misses = 0

    /// Returns false when the location shouldn't be used: too vague, or a sudden jump away.
    @discardableResult
    mutating func update(_ here: CLLocationCoordinate2D, accuracy: Double) -> Bool {
        guard accuracy >= 0, accuracy <= Self.worstAccuracy else { return false }
        if let now = current, let map = TrailMaps.map(for: now) {
            let away = map.nearest(to: here)?.meters ?? .infinity
            if away <= Self.enterMeters {
                misses = 0
                // Skied across to a connected resort, such as Alta to Snowbird.
                if away > 150, let next = TrailMaps.resort(at: here, within: 50) { current = next.entry }
                return true
            }
            if let next = TrailMaps.resort(at: here, within: Self.enterMeters) {
                current = next.entry
                misses = 0
                return true
            }
            if away <= Self.exitMeters { misses = 0; return true }
            misses += 1
            guard misses >= 3 else { return false }
            current = nil
            misses = 0
            return true
        }
        current = TrailMaps.resort(at: here, within: Self.enterMeters)?.entry
        misses = 0
        return true
    }
}
