import Foundation
import MapKit

/// Terrain heights around one resort, bundled with the app so they work without a signal.
/// Built by tools/build_elevation.py, which also describes the file format.
struct TrailElevation: Sendable {
    /// The first height's place and the distance between heights, in map points.
    let x: Double, y: Double, step: Double
    let columns: Int, rows: Int
    /// Meters above sea level, row by row from the north west.
    let heights: [Int16]

    init?(data: Data) {
        guard data.count > 28 else { return nil }
        func double(_ at: Int) -> Double {
            Double(bitPattern: (0..<8).reduce(0) { $0 | UInt64(data[data.startIndex + at + $1]) << (8 * $1) })
        }
        func short(_ at: Int) -> Int { Int(data[data.startIndex + at]) | Int(data[data.startIndex + at + 1]) << 8 }
        let world = MKMapSize.world.width
        x = double(0) * world
        y = double(8) * world
        step = double(16) * world
        columns = short(24)
        rows = short(26)
        let count = columns * rows, width = columns
        guard columns > 1, rows > 1, step > 0,
              let raw = try? (data.dropFirst(28) as NSData).decompressed(using: .zlib) as Data, raw.count == count * 2 else { return nil }
        var all = [Int16](repeating: 0, count: count)
        raw.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            all.withUnsafeMutableBufferPointer { out in
                for i in 0..<count {
                    let code = Int(bytes[i]) | Int(bytes[count + i]) << 8
                    let difference = code & 1 == 1 ? -(code + 1) / 2 : code / 2
                    let hasLeft = i % width > 0, hasAbove = i >= width
                    let left = hasLeft ? Int(out[i - 1]) : 0
                    let above = hasAbove ? Int(out[i - width]) : 0
                    let corner = hasLeft && hasAbove ? Int(out[i - width - 1]) : 0
                    out[i] = Int16(truncatingIfNeeded: difference + left + above - corner)
                }
            }
        }
        heights = all
    }

    /// Meters above sea level, or nil outside the resort's terrain.
    func height(at p: MKMapPoint) -> Double? {
        let c = (p.x - x) / step, r = (p.y - y) / step
        guard c >= 0, r >= 0, c < Double(columns - 1), r < Double(rows - 1) else { return nil }
        let i = Int(r) * columns + Int(c), u = c - floor(c), v = r - floor(r)
        let top = Double(heights[i]) * (1 - u) + Double(heights[i + 1]) * u
        let bottom = Double(heights[i + columns]) * (1 - u) + Double(heights[i + columns + 1]) * u
        return top * (1 - v) + bottom * v
    }

    /// The lowest and highest ground along a run or lift.
    func range(of feature: TrailFeature) -> ClosedRange<Double>? {
        let all = feature.points.compactMap(height)
        guard let low = all.min(), let high = all.max() else { return nil }
        return low...high
    }
}

extension DistanceUnit {
    /// Between two elevation lines, in feet or meters.
    var contourInterval: Int { self == .miles ? 100 : 25 }
    /// Every this many lines there's a stronger one with its height on it.
    var contoursPerIndex: Int { self == .miles ? 5 : 4 }

    func heightValue(_ meters: Double) -> Double { self == .miles ? meters / 0.3048 : meters }

    func height(meters: Double) -> String { height(value: Int(heightValue(meters).rounded())) }
    func height(value: Int) -> String { "\(value.formatted()) \(self == .miles ? "ft" : "m")" }
}

/// Lines of equal height, traced from the terrain with marching squares.
struct TrailContours: Sendable {
    struct Line: Sendable {
        /// Feet or meters above sea level.
        let height: Int
        /// 0 for ordinary lines, 1 for the stronger ones, 2 for every second one of those.
        let rank: Int
        /// 0 near the runs, then 1 and 2 as the lines fade out.
        let fade: Int
        let points: [MKMapPoint]
        let box: MKMapRect
    }
    struct Label: Sendable {
        let height: Int
        let rank: Int
        let point: MKMapPoint
    }

    let lines: [Line]
    let labels: [Label]
    let box: MKMapRect

    /// `near` are points along the runs and lifts. Terrain farther than about a kilometer from them stays empty.
    init(_ ground: TrailElevation, unit: DistanceUnit, near: [[MKMapPoint]]) {
        let columns = ground.columns, rows = ground.rows
        let middle = MKMapPoint(x: ground.x, y: ground.y + Double(rows) * ground.step / 2).coordinate.latitude
        let meters = MKMetersPerMapPointAtLatitude(middle)
        let away = Self.distances(ground, near: near)
        let limits = [450, 800, 1150].map { Float($0 / meters / ground.step) }
        let values = ground.heights.map { Float(unit.heightValue(Double($0))) }
        let interval = Float(unit.contourInterval)
        // Steeper than any cliff: a hole in the source data, so no lines there.
        let steepest = Float(unit.heightValue(110))

        // Each crossing point sits on a grid edge: 2i is the edge to the right of height i, 2i + 1 the one below it.
        var pieces: [Int: [(Int, Int)]] = [:]
        values.withUnsafeBufferPointer { h in
            for r in 0..<(rows - 1) {
                for c in 0..<(columns - 1) {
                    let i = r * columns + c
                    guard away[i] <= limits[2] else { continue }
                    let a = h[i], b = h[i + 1], d = h[i + columns], e = h[i + columns + 1]
                    let low = min(a, b, d, e), high = max(a, b, d, e)
                    guard high - low < steepest else { continue }
                    var level = Int((low / interval).rounded(.down)) + 1
                    while Float(level) * interval <= high {
                        let v = Float(level) * interval
                        let top = 2 * i, left = 2 * i + 1, bottom = 2 * (i + columns), right = 2 * (i + 1) + 1
                        let up = (a >= v, b >= v, d >= v, e >= v)
                        let crossed = [up.0 != up.1 ? top : -1, up.1 != up.3 ? right : -1, up.2 != up.3 ? bottom : -1, up.0 != up.2 ? left : -1].filter { $0 >= 0 }
                        if crossed.count == 2 {
                            pieces[level, default: []].append((crossed[0], crossed[1]))
                        } else if crossed.count == 4 {
                            // A saddle: the height in the middle decides which corners belong together.
                            let joined = ((a + b + d + e) / 4 >= v) == up.0
                            pieces[level, default: []].append(joined ? (top, right) : (top, left))
                            pieces[level, default: []].append(joined ? (left, bottom) : (right, bottom))
                        }
                        level += 1
                    }
                }
            }
        }

        var lines: [Line] = [], labels: [Label] = []
        for (level, segments) in pieces {
            let v = Float(level) * interval
            let per = unit.contoursPerIndex
            let rank = level % per != 0 ? 0 : level % (per * 2) != 0 ? 1 : 2
            func point(_ edge: Int) -> MKMapPoint {
                let i = edge / 2, j = edge % 2 == 0 ? i + 1 : i + columns
                let t = Double((v - values[i]) / (values[j] - values[i]))
                let c = Double(i % columns), r = Double(i / columns)
                return MKMapPoint(x: ground.x + (c + (edge % 2 == 0 ? t : 0)) * ground.step,
                                  y: ground.y + (r + (edge % 2 == 0 ? 0 : t)) * ground.step)
            }
            func fade(_ edge: Int) -> Int { away[edge / 2] <= limits[0] ? 0 : away[edge / 2] <= limits[1] ? 1 : 2 }

            for chain in Self.chains(segments) {
                var part = [point(chain[0])]
                var tone = fade(chain[0])
                let spacing = (rank == 0 ? 350 : 700) / meters
                var run = spacing / 2
                func finish() {
                    guard part.count > 1 else { return }
                    let xs = part.map(\.x), ys = part.map(\.y)
                    let box = MKMapRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                    lines.append(Line(height: level * unit.contourInterval, rank: rank, fade: tone, points: part, box: box))
                }
                for edge in chain.dropFirst() {
                    let p = point(edge)
                    run += hypot(p.x - part.last!.x, p.y - part.last!.y)
                    part.append(p)
                    let next = fade(edge)
                    if next == 0, run >= spacing {
                        labels.append(Label(height: level * unit.contourInterval, rank: rank, point: p))
                        run = 0
                    }
                    if next != tone {
                        finish()
                        part = [p]
                        tone = next
                    }
                }
                finish()
            }
        }
        self.lines = lines
        self.labels = labels
        box = MKMapRect(x: ground.x, y: ground.y, width: Double(columns) * ground.step, height: Double(rows) * ground.step)
    }

    /// Joins pieces that share an end into long lines.
    private static func chains(_ segments: [(Int, Int)]) -> [[Int]] {
        var ends: [Int: (Int, Int)] = [:]   // up to two pieces meet at each edge
        ends.reserveCapacity(segments.count)
        for (i, s) in segments.enumerated() {
            for e in [s.0, s.1] { if let known = ends[e] { ends[e] = (known.0, i) } else { ends[e] = (i, -1) } }
        }
        var used = [Bool](repeating: false, count: segments.count)
        func walk(from start: Int) -> [Int] {
            var line: [Int] = [], at = start
            while let pair = ends[at] {
                guard let i = [pair.0, pair.1].first(where: { $0 >= 0 && !used[$0] }) else { break }
                used[i] = true
                at = segments[i].0 == at ? segments[i].1 : segments[i].0
                line.append(at)
            }
            return line
        }
        var all: [[Int]] = []
        for i in segments.indices where !used[i] {
            used[i] = true
            all.append(Array(walk(from: segments[i].0).reversed()) + [segments[i].0, segments[i].1] + walk(from: segments[i].1))
        }
        return all
    }

    /// Distance from every height to the nearest run or lift, in grid steps.
    private static func distances(_ ground: TrailElevation, near: [[MKMapPoint]]) -> [Float] {
        let columns = ground.columns, rows = ground.rows
        var d = [Float](repeating: .greatestFiniteMagnitude, count: columns * rows)
        for line in near {
            for (a, b) in zip(line, line.dropFirst()) {
                let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / ground.step))
                for k in 0...n {
                    let t = Double(k) / Double(n)
                    let c = Int(((a.x + (b.x - a.x) * t - ground.x) / ground.step).rounded())
                    let r = Int(((a.y + (b.y - a.y) * t - ground.y) / ground.step).rounded())
                    if c >= 0, r >= 0, c < columns, r < rows { d[r * columns + c] = 0 }
                }
            }
        }
        let slant = Float(2).squareRoot()
        d.withUnsafeMutableBufferPointer { d in
            for r in 0..<rows { for c in 0..<columns {
                let i = r * columns + c
                if c > 0 { d[i] = min(d[i], d[i - 1] + 1) }
                if r > 0 {
                    d[i] = min(d[i], d[i - columns] + 1)
                    if c > 0 { d[i] = min(d[i], d[i - columns - 1] + slant) }
                    if c < columns - 1 { d[i] = min(d[i], d[i - columns + 1] + slant) }
                }
            } }
            for r in (0..<rows).reversed() { for c in (0..<columns).reversed() {
                let i = r * columns + c
                if c < columns - 1 { d[i] = min(d[i], d[i + 1] + 1) }
                if r < rows - 1 {
                    d[i] = min(d[i], d[i + columns] + 1)
                    if c > 0 { d[i] = min(d[i], d[i + columns - 1] + slant) }
                    if c < columns - 1 { d[i] = min(d[i], d[i + columns + 1] + slant) }
                }
            } }
        }
        return d
    }
}

/// Draws the elevation lines. The fine ones appear as you zoom in.
final class ContourOverlay: NSObject, MKOverlay {
    let contours: TrailContours
    /// Lighter lines, for dark snow.
    var isNight = false
    var boundingMapRect: MKMapRect { contours.box }
    var coordinate: CLLocationCoordinate2D { MKMapPoint(x: contours.box.midX, y: contours.box.midY).coordinate }

    init(_ contours: TrailContours) {
        self.contours = contours
    }
}

final class ContourRenderer: MKOverlayRenderer {
    /// Meters per point on screen from which only every second strong line is drawn.
    static let farOut = 18.0
    /// Closer than this, the fine lines have their heights on them too.
    static let closeUp = 2.0

    static func lowestRank(metersPerPoint: Double) -> Int { metersPerPoint < 5 ? 0 : metersPerPoint < farOut ? 1 : 2 }

    static func color(strong: Bool, fade: Int, soft: Double = 1, isNight: Bool = false) -> PlatformColor {
        (isNight ? PlatformColor(red: 0.58, green: 0.52, blue: 0.54, alpha: 1) : PlatformColor(red: 0.50, green: 0.33, blue: 0.17, alpha: 1))
            .withAlphaComponent((strong ? 0.95 : 0.7) * [1, 0.6, 0.28][fade] * soft * (isNight ? 0.55 : 1))
    }

    static func width(strong: Bool) -> CGFloat { strong ? 1.5 : 0.8 }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? ContourOverlay else { return }
        let latitude = overlay.coordinate.latitude
        let metersPerPoint = MKMetersPerMapPointAtLatitude(latitude) / Double(zoomScale)
        let lowest = Self.lowestRank(metersPerPoint: metersPerPoint)
        let edge = 4 / Double(zoomScale)
        let area = mapRect.insetBy(dx: -edge, dy: -edge)
        let lines = overlay.contours.lines.filter { $0.rank >= lowest && $0.box.insetBy(dx: -1, dy: -1).intersects(area) }
        context.setLineJoin(.round)
        #if os(macOS)
        let soft = 1.0
        #else
        let soft = Calm.ground(Calm.at(metersPerPoint))
        #endif
        for strong in [false, true] {
            for fade in 0...2 {
                let path = CGMutablePath()
                for line in lines where (line.rank > 0) == strong && line.fade == fade {
                    path.addLines(between: line.points.map(point))
                }
                guard !path.isEmpty else { continue }
                context.addPath(path)
                context.setStrokeColor(Self.color(strong: strong, fade: fade, soft: soft, isNight: overlay.isNight).cgColor)
                context.setLineWidth(Self.width(strong: strong) * soft / zoomScale)
                context.strokePath()
            }
        }
    }
}
