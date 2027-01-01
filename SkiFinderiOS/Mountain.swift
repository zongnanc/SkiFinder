import Foundation
import MapKit
import SceneKit
import simd

typealias Place = SIMD3<Double>

/// The ground of a resort in 3D, out to half a mile from its runs and lifts. One unit is one meter: x is east, y is up and z is south.
/// The lowest ground is at 0.
struct Ground: Sendable {
    /// Meters around the runs and lifts that still belong to the resort.
    static let margin = TrailMap.margin

    let columns: Int, rows: Int
    /// Meters between two heights.
    let step: Double
    /// Taller than they are, `stretch` times, so the mountain stands out.
    let heights: [Float]
    let stretch: Double
    /// Meters above sea level of the lowest ground.
    let base: Double
    let top: Double
    let box: MKMapRect
    /// For each height, how many meters away the nearest run or lift is.
    let reach: [Float]
    private let meters: Double

    /// The biggest resorts get fewer heights, so they turn smoothly too.
    private static let most = 170_000.0

    init(_ land: TrailElevation, around lines: [[MKMapPoint]]) {
        let points = lines.joined(), middle = MKMapPoint(x: land.x, y: land.y + Double(land.rows) * land.step / 2).coordinate.latitude
        // A little more than needed, for a clean cut.
        let room = (Self.margin + 90) / MKMetersPerMapPointAtLatitude(middle)
        func cut(_ values: [Double], from start: Double, _ count: Int) -> (Int, Int) {
            let low = Int((((values.min() ?? start) - room - start) / land.step).rounded(.down)), high = Int((((values.max() ?? start) + room - start) / land.step).rounded(.up))
            return (max(0, min(count - 2, low)), max(1, min(count - 1, high)))
        }
        let (west, east) = cut(points.map(\.x), from: land.x, land.columns), (north, south) = cut(points.map(\.y), from: land.y, land.rows)
        let across = east - west + 1, down = south - north + 1
        let skip = max(1, Int((Double(across * down) / Self.most).squareRoot().rounded(.up)))
        let columns = (across - 1) / skip + 1, rows = (down - 1) / skip + 1
        self.columns = columns
        self.rows = rows
        box = MKMapRect(x: land.x + Double(west) * land.step, y: land.y + Double(north) * land.step,
                        width: Double((columns - 1) * skip) * land.step, height: Double((rows - 1) * skip) * land.step)
        meters = MKMetersPerMapPointAtLatitude(MKMapPoint(x: box.midX, y: box.midY).coordinate.latitude)
        step = Double(skip) * land.step * meters
        var raw = [Float](repeating: 0, count: columns * rows)
        for r in 0..<rows { for c in 0..<columns { raw[r * columns + c] = Float(land.heights[(north + r * skip) * land.columns + west + c * skip]) } }
        // The data has whole meters, which would show as steps on gentle slopes.
        for (near, count) in [(1, columns), (columns, rows)] {
            var next = raw
            for i in raw.indices {
                let at = near == 1 ? i % columns : i / columns
                if at > 0, at < count - 1 { next[i] = (raw[i - near] + 2 * raw[i] + raw[i + near]) / 4 }
            }
            raw = next
        }
        let low = raw.min() ?? 0
        base = Double(low)
        let reach = Self.reach(lines, box, Double(skip) * land.step, columns, rows, step)
        self.reach = reach
        // Low and wide resorts get more of it than steep ones, which stay steeper.
        let here = reach.indices.filter { reach[$0] <= Float(Self.margin) }
        let levels = here.map { raw[$0] }, tall = Double((levels.max() ?? 0) - (levels.min() ?? 0)), wide = Double(here.count).squareRoot() * step
        let stretch = max(1.5, min(2.6, 0.85 / max(0.01, tall / max(1, wide)).squareRoot()))
        self.stretch = stretch
        heights = raw.map { ($0 - low) * Float(stretch) }
        top = Double((raw.max() ?? 0) - low) * stretch
    }

    /// Passes the nearest spot on a run or lift on from height to height, which is as good as exact.
    private static func reach(_ lines: [[MKMapPoint]], _ box: MKMapRect, _ gap: Double, _ columns: Int, _ rows: Int, _ step: Double) -> [Float] {
        var xs: [Float] = [], ys: [Float] = []
        var near = [Int32](repeating: -1, count: columns * rows), best = [Float](repeating: .infinity, count: columns * rows)
        func sow(_ x: Double, _ y: Double) {
            let c = (x - box.minX) / gap, r = (y - box.minY) / gap, i = Int(c.rounded()), j = Int(r.rounded())
            guard i >= 0, j >= 0, i < columns, j < rows else { return }
            xs.append(Float(c))
            ys.append(Float(r))
            let u = Float(c) - Float(i), v = Float(r) - Float(j), d = u * u + v * v
            if d < best[j * columns + i] { best[j * columns + i] = d; near[j * columns + i] = Int32(xs.count - 1) }
        }
        for line in lines {
            for (a, b) in zip(line, line.dropFirst()) {
                let pieces = max(1, Int(hypot(b.x - a.x, b.y - a.y) / (gap * 0.6)))
                for k in 0...pieces { let t = Double(k) / Double(pieces); sow(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t) }
            }
        }
        near.withUnsafeMutableBufferPointer { near in
            best.withUnsafeMutableBufferPointer { best in
                func ask(_ c: Int, _ r: Int, _ dc: Int, _ dr: Int) {
                    let c2 = c + dc, r2 = r + dr
                    guard c2 >= 0, r2 >= 0, c2 < columns, r2 < rows else { return }
                    let seed = near[r2 * columns + c2]
                    guard seed >= 0 else { return }
                    let u = xs[Int(seed)] - Float(c), v = ys[Int(seed)] - Float(r), d = u * u + v * v
                    if d < best[r * columns + c] { best[r * columns + c] = d; near[r * columns + c] = seed }
                }
                for r in 0..<rows {
                    for c in 0..<columns { ask(c, r, -1, 0); ask(c, r, 0, -1); ask(c, r, -1, -1); ask(c, r, 1, -1) }
                    for c in (0..<columns).reversed() { ask(c, r, 1, 0) }
                }
                for r in (0..<rows).reversed() {
                    for c in (0..<columns).reversed() { ask(c, r, 1, 0); ask(c, r, 0, 1); ask(c, r, 1, 1); ask(c, r, -1, 1) }
                    for c in 0..<columns { ask(c, r, -1, 0) }
                }
            }
        }
        let limit = Float(margin)
        var reach = best.map { $0.squareRoot() * Float(step) }
        // No holes: ground that's far from every run but has the resort all around it stays.
        var isOutside = [Bool](repeating: false, count: reach.count), open: [Int] = []
        func leave(_ i: Int) { if !isOutside[i], reach[i] > limit { isOutside[i] = true; open.append(i) } }
        for i in reach.indices where i % columns == 0 || i % columns == columns - 1 || i < columns || i >= columns * (rows - 1) {
            reach[i] = max(reach[i], limit + 1)
            leave(i)
        }
        while let i = open.popLast() {
            if i % columns > 0 { leave(i - 1) }
            if i % columns < columns - 1 { leave(i + 1) }
            if i >= columns { leave(i - columns) }
            if i < columns * (rows - 1) { leave(i + columns) }
        }
        for i in reach.indices where !isOutside[i] { reach[i] = min(reach[i], limit - 1) }
        return reach
    }

    var wide: Double { Double(columns - 1) * step }
    var deep: Double { Double(rows - 1) * step }

    func height(_ x: Double, _ z: Double) -> Double { between(heights, x, z) }

    private func between(_ values: [Float], _ x: Double, _ z: Double) -> Double {
        let c = max(0, min(Double(columns) - 1.001, (x + wide / 2) / step)), r = max(0, min(Double(rows) - 1.001, (z + deep / 2) / step))
        let i = Int(r) * columns + Int(c), u = c - floor(c), v = r - floor(r)
        return (Double(values[i]) * (1 - u) + Double(values[i + 1]) * u) * (1 - v)
            + (Double(values[i + columns]) * (1 - u) + Double(values[i + columns + 1]) * u) * v
    }

    /// Whether this is within half a mile of a run or lift, or `less` meters inside that.
    func contains(_ x: Double, _ z: Double, less: Double = 0) -> Bool {
        abs(x) <= wide / 2 && abs(z) <= deep / 2 && between(reach, x, z) <= Self.margin - less
    }

    /// The closest place that still belongs to the resort.
    func inside(_ x: Double, _ z: Double) -> (x: Double, z: Double) {
        var x = max(-wide / 2, min(wide / 2, x)), z = max(-deep / 2, min(deep / 2, z))
        for _ in 0..<8 {
            let over = between(reach, x, z) - Self.margin
            guard over > 0 else { break }
            let dx = between(reach, x + step, z) - between(reach, x - step, z), dz = between(reach, x, z + step) - between(reach, x, z - step), steep = hypot(dx, dz)
            guard steep > 0.01 else { break }
            x -= dx / steep * (over + 2)
            z -= dz / steep * (over + 2)
        }
        return (x, z)
    }

    /// The direction straight up from the snow.
    func up(_ x: Double, _ z: Double) -> Place {
        normalize(Place(height(x - step, z) - height(x + step, z), 2 * step, height(x, z - step) - height(x, z + step)))
    }

    /// On the ground, or `up` meters above it.
    func place(_ p: MKMapPoint, up: Double = 0) -> Place {
        let x = (p.x - box.midX) * meters, z = (p.y - box.midY) * meters
        return Place(x, height(x, z) + up, z)
    }

    func mapPoint(_ x: Double, _ z: Double) -> MKMapPoint { MKMapPoint(x: box.midX + x / meters, y: box.midY + z / meters) }

    /// Where a place is on pictures of the whole ground, from 0 to 1.
    func spot(_ p: Place) -> SIMD2<Float> { SIMD2(Float(p.x / wide + 0.5), Float(p.z / deep + 0.5)) }

    /// Whether the mountain is between the eye and a place.
    func hides(_ p: Place, from eye: Place, rise: Double) -> Bool {
        let way = eye - p, far = length(way)
        guard far > 1 else { return false }
        for i in 1...56 {
            // Small steps first, because what hides something is often right in front of it.
            let t = pow(Double(i) / 56, 2), q = p + way * t
            if q.y > top * rise { return false }
            if far * t > 12, height(q.x, q.z) * rise > q.y + 3, contains(q.x, q.z) { return true }
        }
        return false
    }
}

/// Everything about a resort that its 3D model is made of.
struct Mountain: @unchecked Sendable {
    /// Lines that always face you, as wide as on the flat map.
    struct Ribbons {
        var places: [SIMD3<Float>] = []
        var ways: [SIMD3<Float>] = []
        var spots: [SIMD2<Float>] = []
        var sides: [SIMD2<Float>] = []
        var tints: [SIMD3<Float>] = []
        var corners: [UInt32] = []

        mutating func add(_ line: [Place], _ color: UIColor, on ground: Ground) {
            guard line.count > 1 else { return }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: nil)
            let first = UInt32(places.count)
            for i in line.indices {
                let way = line[min(i + 1, line.count - 1)] - line[max(i - 1, 0)], long = length(way)
                for side in [Float(-1), 1] {
                    places.append(SIMD3(line[i]))
                    ways.append(long > 0 ? SIMD3(way / long) : SIMD3(1, 0, 0))
                    spots.append(ground.spot(line[i]))
                    sides.append(SIMD2(side, 0))
                    tints.append(SIMD3(Float(r), Float(g), Float(b)))
                }
                if i > 0 {
                    let n = first + UInt32(i) * 2
                    corners += [n - 2, n - 1, n, n, n - 1, n + 1]
                }
            }
        }

        var geometry: SCNGeometry? {
            guard !corners.isEmpty else { return nil }
            return SCNGeometry(sources: [.init(places, .vertex), .init(ways, .normal), .init(spots, .texcoord), .init(sides, .texcoord), .init(tints, .color)],
                               elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
        }
    }

    /// A run or lift, for finding what was tapped.
    struct Path {
        let feature: TrailFeature
        let line: [Place]
    }

    let ground: Ground
    let paths: [Path]
    private(set) var runs = Ribbons(), lifts = Ribbons(), towers = Ribbons()
    /// A few hundred places all over the resort, for showing all of it.
    let outline: [Place]
    let heightLabels: [TrailContours.Label]
    private let normals: [SIMD3<Float>]
    /// For each height how strongly elevation lines show there, and its feet or meters above sea level.
    private let land: [SIMD2<Float>]
    let slopes: Slopes
    let park: SCNGeometry?
    let chairs: Chairs
    let carpets: Carpets
    let lodges: Lodges

    init?(_ features: [TrailFeature], food: [TrailFeature], _ elevation: TrailElevation, bearing: Double, convention: String, unit: DistanceUnit) {
        let ground = Ground(elevation, around: features.map(\.points))
        guard ground.columns > 2, ground.rows > 2, !features.isEmpty else { return nil }
        self.ground = ground
        var paths: [Path] = []
        for f in features where f.points.count > 1 {
            let color = TrailStyle(f.kind, convention: convention).color
            guard !f.isArea else { paths.append(Path(feature: f, line: Self.onGround(f.points + f.points.prefix(1), ground))); continue }
            if case .lift(let type) = f.kind {
                let (cable, posts) = Self.cable(f.points, type, ground)
                // Carpets lie on the snow as a belt instead.
                if type != "magic_carpet" { lifts.add(cable, color, on: ground) }
                for post in posts { towers.add(post, UIColor(red: 0.42, green: 0.38, blue: 0.50, alpha: 1), on: ground) }
                paths.append(Path(feature: f, line: cable))
            } else {
                let line = Self.onGround(f.points, ground)
                runs.add(line, color, on: ground)
                paths.append(Path(feature: f, line: line))
            }
        }
        self.paths = paths
        let all = paths.flatMap(\.line)
        // With the outermost ones in every direction.
        let ends = (0..<48).compactMap { i -> Place? in
            let way = Place(cos(Double(i) * .pi / 24), 0, sin(Double(i) * .pi / 24))
            return all.max { dot($0, way) < dot($1, way) }
        }
        outline = ends + stride(from: 0, to: all.count, by: max(1, all.count / 400)).map { all[$0] }
        heightLabels = TrailContours(elevation, unit: unit, near: features.map(\.points)).labels

        let columns = ground.columns, rows = ground.rows, h = ground.heights
        var normals = [SIMD3<Float>](repeating: SIMD3(0, 1, 0), count: h.count)
        for r in 0..<rows { for c in 0..<columns {
            let i = r * columns + c
            let left = h[c > 0 ? i - 1 : i], right = h[c < columns - 1 ? i + 1 : i], back = h[r > 0 ? i - columns : i], front = h[r < rows - 1 ? i + columns : i]
            normals[i] = simd_normalize(SIMD3(left - right, 2 * Float(ground.step), back - front))
        } }
        self.normals = normals
        land = zip(ground.reach, h).map { SIMD2(max(0, min(1, (1150 - $0) / 800)), Float(unit.heightValue(Double($1) / ground.stretch + ground.base))) }
        lodges = Lodges(food, ground, bearing: bearing)
        slopes = Slopes(paths, ground, clearings: lodges.all.map(\.root))
        park = Park(paths, ground).geometry
        chairs = Chairs(paths)
        carpets = Carpets(paths, ground)
    }

    /// Follows the ground closely.
    private static func onGround(_ points: [MKMapPoint], _ ground: Ground) -> [Place] {
        var line: [Place] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let p = ground.place(a), q = ground.place(b), pieces = max(1, Int(hypot(q.x - p.x, q.z - p.z) / (ground.step * 0.6)))
            for i in 0..<pieces {
                let t = Double(i) / Double(pieces), x = p.x + (q.x - p.x) * t, z = p.z + (q.z - p.z) * t
                line.append(Place(x, ground.height(x, z) + 1, z))
            }
        }
        if let end = points.last { line.append(ground.place(end, up: 1)) }
        return line
    }

    /// A lift's cable in the air, and the towers that hold it.
    private static func cable(_ points: [MKMapPoint], _ type: String, _ ground: Ground) -> (cable: [Place], towers: [[Place]]) {
        let line = onGround(points, ground)
        let up: Double
        switch type {
        case "magic_carpet", "funicular", "railway": return (line, [])
        case "rope_tow": up = 3
        case "platter", "t-bar", "j-bar", "drag_lift": up = 5
        case "gondola", "cable_car", "mixed_lift": up = 16
        default: up = 11
        }
        var reached = [0.0]
        for (a, b) in zip(line, line.dropFirst()) { reached.append(reached.last! + hypot(b.x - a.x, b.z - a.z)) }
        var held: [Int] = [0]
        if type == "cable_car" {
            // Trams hang free across valleys, so their cable only touches where the ground pushes it up.
            for i in line.indices.dropFirst() {
                while held.count > 1 {
                    let a = held[held.count - 2], b = held[held.count - 1]
                    let slope = (line[i].y - line[a].y) / max(reached[i] - reached[a], 0.01)
                    guard line[b].y <= line[a].y + slope * (reached[b] - reached[a]) else { break }
                    held.removeLast()
                }
                held.append(i)
            }
        } else {
            for i in line.indices.dropFirst() where reached[i] - reached[held.last!] >= 110 { held.append(i) }
            if held.last! != line.count - 1 { held.append(line.count - 1) }
        }
        var cable: [Place] = []
        for (a, b) in zip(held, held.dropFirst()) {
            for i in a..<b {
                let t = (reached[i] - reached[a]) / max(reached[b] - reached[a], 0.01)
                cable.append(Place(line[i].x, max(line[i].y + 3, line[a].y + up + (line[b].y - line[a].y) * t), line[i].z))
            }
        }
        cable.append(line.last! + Place(0, up, 0))
        // Ends of a tram are stations, and neighbors on a ridge need only one tower.
        var towers: [[Place]] = [], last = -1000.0
        for i in held where reached[i] - last > 60 || i == line.count - 1 {
            last = reached[i]
            towers.append([line[i] - Place(0, 4, 0), line[i] + Place(0, up, 0)])
        }
        return (cable, towers)
    }

    // MARK: Shapes

    /// The ground, cut off along a smooth edge half a mile around the runs and lifts, and the cut sides down to below its lowest place.
    func model() -> (ground: SCNGeometry, sides: SCNGeometry) {
        let columns = ground.columns, rows = ground.rows, limit = Float(Ground.margin), reach = ground.reach
        var places: [SIMD3<Float>] = [], ups: [SIMD3<Float>] = [], spots: [SIMD2<Float>] = [], lands: [SIMD2<Float>] = [], corners: [UInt32] = []
        var known = [UInt32](repeating: .max, count: columns * rows)
        func place(_ i: Int) -> SIMD3<Float> {
            SIMD3(Float(Double(i % columns) * ground.step - ground.wide / 2), ground.heights[i], Float(Double(i / columns) * ground.step - ground.deep / 2))
        }
        func add(_ p: SIMD3<Float>, _ up: SIMD3<Float>, _ land: SIMD2<Float>) -> UInt32 {
            places.append(p)
            ups.append(up)
            spots.append(SIMD2(p.x / Float(ground.wide) + 0.5, p.z / Float(ground.deep) + 0.5))
            lands.append(land)
            return UInt32(places.count - 1)
        }
        func corner(_ i: Int) -> UInt32 {
            if known[i] == .max { known[i] = add(place(i), normals[i], land[i]) }
            return known[i]
        }
        let bottom = -Float(max(60, ground.top * 0.08))
        var walls: [SIMD3<Float>] = [], sides: [SIMD2<Float>] = [], wallCorners: [UInt32] = []
        for r in 0..<(rows - 1) { for c in 0..<(columns - 1) {
            let i = r * columns + c, around = (i, i + 1, i + columns + 1, i + columns)
            let isIn = (reach[around.0] <= limit, reach[around.1] <= limit, reach[around.2] <= limit, reach[around.3] <= limit)
            if isIn == (false, false, false, false) { continue }
            if isIn == (true, true, true, true) {
                let a = corner(around.0), b = corner(around.1), e = corner(around.2), d = corner(around.3)
                corners += [a, d, b, b, d, e]
                continue
            }
            // Goes around the square, and turns where the edge crosses it.
            let ring = [around.0, around.1, around.2, around.3]
            var shape: [UInt32] = [], cuts: [(at: UInt32, isLeaving: Bool)] = []
            for k in 0..<4 {
                let a = ring[k], b = ring[(k + 1) % 4], isHere = reach[a] <= limit
                if isHere { shape.append(corner(a)) }
                if isHere != (reach[b] <= limit) {
                    let t = (limit - reach[a]) / (reach[b] - reach[a])
                    let n = add(simd_mix(place(a), place(b), SIMD3(repeating: t)), simd_normalize(simd_mix(normals[a], normals[b], SIMD3(repeating: t))), simd_mix(land[a], land[b], SIMD2(repeating: t)))
                    shape.append(n)
                    cuts.append((n, isHere))
                }
            }
            for k in 1..<(shape.count - 1) { corners += [shape[0], shape[k + 1], shape[k]] }
            for k in cuts.indices where cuts[k].isLeaving {
                let a = places[Int(cuts[k].at)], b = places[Int(cuts[(k + 1) % cuts.count].at)], way = b - a, long = max(simd_length(SIMD2(way.x, way.z)), 0.01)
                let n = UInt32(walls.count), light = 0.94 + 0.06 * (way.x - way.z * 0.5) / long
                walls += [a, SIMD3(a.x, bottom, a.z), b, SIMD3(b.x, bottom, b.z)]
                sides += [SIMD2(light, 0), SIMD2(light, 1), SIMD2(light, 0), SIMD2(light, 1)]
                wallCorners += [n, n + 1, n + 2, n + 2, n + 1, n + 3]
            }
        } }
        return (SCNGeometry(sources: [.init(places, .vertex), .init(ups, .normal), .init(spots, .texcoord), .init(lands, .texcoord)],
                            elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)]),
                SCNGeometry(sources: [.init(walls, .vertex), .init(sides, .texcoord)], elements: [SCNGeometryElement(indices: wallCorners, primitiveType: .triangles)]))
    }

    /// The light tint of runs that are mapped as areas, seen from above.
    func areas(_ convention: String) -> CGImage? {
        let areas = paths.filter(\.feature.isArea)
        guard !areas.isEmpty else { return nil }
        let scale = 2048 / max(ground.wide, ground.deep), size = CGSize(width: (ground.wide * scale).rounded(), height: (ground.deep * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let c = context.cgContext
            for area in areas {
                let color = TrailStyle(area.feature.kind, convention: convention).color
                c.addLines(between: area.line.map { let s = ground.spot($0); return CGPoint(x: Double(s.x) * size.width, y: Double(s.y) * size.height) })
                c.closePath()
                c.setFillColor(color.withAlphaComponent(0.13).cgColor)
                c.fillPath()
            }
        }.cgImage
    }

    /// How high a lift's cable is here.
    func cable(at p: Place) -> Double? {
        var best = (40.0 * 40, nil as Double?)
        for path in paths where path.feature.isLift && !path.feature.isArea {
            for q in path.line {
                let away = (q.x - p.x) * (q.x - p.x) + (q.z - p.z) * (q.z - p.z)
                if away < best.0 { best = (away, q.y) }
            }
        }
        return best.1
    }
}

extension SCNGeometrySource {
    convenience init(_ values: [SIMD3<Float>], _ semantic: Semantic) { self.init(packed: values, semantic, 3) }
    convenience init(_ values: [SIMD2<Float>], _ semantic: Semantic) { self.init(packed: values, semantic, 2) }

    private convenience init<V>(packed values: [V], _ semantic: Semantic, _ count: Int) {
        self.init(data: values.withUnsafeBytes { Data($0) }, semantic: semantic, vectorCount: values.count, usesFloatComponents: true,
                  componentsPerVector: count, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<V>.stride)
    }
}

/// Where you look at the mountain from.
struct Eye: Equatable {
    /// The place in the middle of the screen.
    var x = 0.0, z = 0.0
    /// Meters from there.
    var away = 1000.0
    /// The compass direction you look in.
    var heading = 0.0
    /// 0 is straight down, and 90 would be level with the ground.
    var tilt = 0.0

    /// Part of the way to another view. Zooms evenly and turns the short way.
    func going(to b: Eye, _ t: Double) -> Eye {
        let turn = (b.heading - heading).remainder(dividingBy: 360)
        // Zooming in, most of the sideways way happens while still far away.
        let zoom = b.away / away, part = abs(zoom - 1) < 0.01 ? t : (1 - pow(zoom, t)) / (1 - zoom)
        let side = t + (min(1, max(0, part)) - t) * 0.6
        return Eye(x: x + (b.x - x) * side, z: z + (b.z - z) * side, away: away * pow(zoom, t), heading: heading + turn * t, tilt: tilt + (b.tilt - tilt) * t)
    }
}

/// The camera for an `Eye`, on a screen of this size.
struct Lens {
    /// Degrees from the top to the bottom of the screen.
    static let view = 42.0

    let size: CGSize
    let position: Place, right: Place, up: Place, forward: Place
    /// Points on screen for something as wide as it is far away.
    let focal: Double

    /// `target` is the place in the middle of the part of the screen that isn't covered. `covered` is how much more of it
    /// is at the bottom than at the top.
    init(_ eye: Eye, target: Place, size: CGSize, covered: Double, above ground: (Double, Double) -> Double) {
        self.size = size
        focal = size.height / 2 / tan(Self.view / 2 * .pi / 180)
        let h = eye.heading * .pi / 180, t = eye.tilt * .pi / 180
        let ahead = Place(sin(h), 0, -cos(h)), sky = Place(0, 1, 0)
        var position = target + eye.away * (cos(t) * sky - sin(t) * ahead)
        var tilt = t
        // Never inside the mountain.
        let lowest = ground(position.x, position.z) + max(12, eye.away * 0.06)
        if position.y < lowest {
            position.y = lowest
            tilt = atan2(eye.away * sin(t), position.y - target.y)
        }
        // Looks a bit lower, so the target ends up above the bar. Or higher, for a bar at the top.
        tilt -= atan(covered / 2 / focal)
        self.position = position
        right = Place(cos(h), 0, sin(h))
        forward = sin(tilt) * ahead - cos(tilt) * sky
        up = cos(tilt) * ahead + sin(tilt) * sky
    }

    var transform: simd_float4x4 {
        func column(_ v: Place, _ w: Float) -> SIMD4<Float> { SIMD4(SIMD3<Float>(v), w) }
        return simd_float4x4(column(right, 0), column(up, 0), column(-forward, 0), column(position, 1))
    }

    /// Nil behind you.
    func screen(_ p: Place) -> CGPoint? {
        let way = p - position, far = dot(way, forward)
        guard far > 1 else { return nil }
        return CGPoint(x: size.width / 2 + dot(way, right) / far * focal, y: size.height / 2 - dot(way, up) / far * focal)
    }

    /// The direction of a point on screen.
    func ray(_ p: CGPoint) -> Place { normalize(forward * focal + right * (p.x - size.width / 2) + up * (size.height / 2 - p.y)) }

    /// Where a point on screen meets the height of the target. Not much farther away than the target, because level views go on forever.
    func level(_ p: CGPoint, at y: Double, within limit: Double) -> Place? {
        let way = ray(p)
        guard way.y < -0.02 else { return nil }
        let far = (y - position.y) / way.y
        return far > 0 && far < limit ? position + way * far : nil
    }
}
