import Foundation
import MapKit

/// How an avatar gets from one known position to the next. Yours arrives every second and a friend's every 15 to 60 seconds,
/// so in between the avatar glides, along the run or lift where it can, instead of jumping.
struct Glide {
    struct Spot {
        let place: MKMapPoint
        /// Degrees from north, or nil while standing still.
        let course: Double?
        let isOnLift: Bool
    }

    /// The way to go, and whether each piece of it is a lift.
    private struct Way {
        var points: [MKMapPoint]
        var lifts: [Bool]
    }

    let end: MKMapPoint
    /// In meters.
    let length: Double
    private let way: Way
    /// Map points from the start to each point.
    private let reached: [Double]
    /// How far beside the line it starts and ends.
    private let shifts: (from: MKMapPoint, to: MKMapPoint)
    private let start: TimeInterval
    private let duration: TimeInterval

    /// Straight there.
    init(from a: MKMapPoint, to b: MKMapPoint, at start: TimeInterval, lasting duration: TimeInterval) {
        self.init(Way(points: [a, b], lifts: [false]), from: a, to: b, at: start, lasting: duration)
    }

    /// Along the runs and lifts for a friend, from where the avatar is now to the latest news, which is `gap` seconds newer than the last.
    init(from a: MKMapPoint, _ leaving: SkiActivity?, to b: MKMapPoint, _ arriving: SkiActivity?, on map: TrailMap, at start: TimeInterval, gap: TimeInterval) {
        // After standing still or losing the signal the gap says little. A bit longer than the gap, because news can be late.
        let isLate = gap > 75
        let duration = max(1, isLate ? 30 : gap) * 1.15
        let meters = MKMetersPerMapPointAtLatitude(b.coordinate.latitude)
        let straight = a.distance(to: b)
        // 80 km/h, in meters per second, or 45 after a long silence. Faster than that is an old position catching up.
        let fastest = isLate ? 12.0 : 22
        guard straight / duration <= fastest else {
            self.init(from: a, to: b, at: start, lasting: 1)
            return
        }
        let middle = MKMapPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        var way = Way(points: [a, middle, b], lifts: [leaving == .lift, arriving == .lift])
        if straight > 8, let found = Self.way(from: a, onLift: leaving == .lift, to: b, onLift: arriving == .lift, on: map),
           found.length * meters <= min(fastest * duration, straight * 3 + 80) { way = found.way }
        self.init(way, from: a, to: b, at: start, lasting: duration)
    }

    private init(_ way: Way, from a: MKMapPoint, to b: MKMapPoint, at start: TimeInterval, lasting duration: TimeInterval) {
        self.way = way
        self.start = start
        self.duration = duration
        end = b
        var sum = 0.0
        reached = [0] + zip(way.points, way.points.dropFirst()).map { sum += hypot($1.x - $0.x, $1.y - $0.y); return sum }
        length = sum * MKMetersPerMapPointAtLatitude(b.coordinate.latitude)
        let first = way.points.first!, last = way.points.last!
        shifts = (MKMapPoint(x: a.x - first.x, y: a.y - first.y), MKMapPoint(x: b.x - last.x, y: b.y - last.y))
    }

    func isOver(_ now: TimeInterval) -> Bool { now >= start + duration }

    func spot(_ now: TimeInterval) -> Spot {
        let t = duration > 0 ? max(0, min(1, (now - start) / duration)) : 1
        let gone = t * reached.last!
        let i = max(0, min(way.lifts.count - 1, (reached.firstIndex { $0 >= gone } ?? way.lifts.count) - 1))
        let a = way.points[i], b = way.points[i + 1], piece = reached[i + 1] - reached[i]
        let part = piece > 0 ? (gone - reached[i]) / piece : 0
        let place = t >= 1 ? end : MKMapPoint(x: a.x + (b.x - a.x) * part + shifts.from.x * (1 - t) + shifts.to.x * t,
                                              y: a.y + (b.y - a.y) * part + shifts.from.y * (1 - t) + shifts.to.y * t)
        return Spot(place: place, course: piece > 0 && length > 5 ? atan2(b.x - a.x, a.y - b.y) * 180 / .pi : nil, isOnLift: way.lifts[i])
    }

    // MARK: Finding the way

    /// A run or lift, with the map points from its start to each of its points.
    private struct Line {
        let feature: TrailFeature
        let reached: [Double]

        init(_ feature: TrailFeature) {
            self.feature = feature
            var sum = 0.0
            reached = [0] + zip(feature.points, feature.points.dropFirst()).map { sum += hypot($1.x - $0.x, $1.y - $0.y); return sum }
        }

        /// The closest place on the line: how far along it is, and how far away.
        func closest(to p: MKMapPoint) -> (along: Double, away: Double) {
            var best = (along: 0.0, away: Double.infinity)
            for i in 0..<(feature.points.count - 1) {
                let a = feature.points[i], b = feature.points[i + 1], piece = reached[i + 1] - reached[i]
                guard piece > 0 else { continue }
                let t = max(0, min(1, ((p.x - a.x) * (b.x - a.x) + (p.y - a.y) * (b.y - a.y)) / (piece * piece)))
                let away = hypot(p.x - a.x - t * (b.x - a.x), p.y - a.y - t * (b.y - a.y))
                if away < best.away { best = (reached[i] + t * piece, away) }
            }
            return best
        }

        func point(_ along: Double) -> MKMapPoint {
            let i = max(0, min(feature.points.count - 2, (reached.firstIndex { $0 >= along } ?? reached.count) - 1))
            let a = feature.points[i], b = feature.points[i + 1], piece = reached[i + 1] - reached[i]
            let t = piece > 0 ? (along - reached[i]) / piece : 0
            return MKMapPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }

        /// The line between two places on it, in the order given.
        func piece(_ from: Double, _ to: Double) -> [MKMapPoint] {
            let low = min(from, to), high = max(from, to)
            let between = zip(feature.points, reached).filter { $0.1 > low && $0.1 < high }.map(\.0)
            return [point(from)] + (from <= to ? between : between.reversed()) + [point(to)]
        }
    }

    /// The shortest way along one line, or along two that meet. Lifts only go up, and only from the bottom to the top.
    private static func way(from a: MKMapPoint, onLift leaving: Bool, to b: MKMapPoint, onLift arriving: Bool, on map: TrailMap) -> (way: Way, length: Double)? {
        let meter = MKMapPointsPerMeterAtLatitude(b.coordinate.latitude)
        func near(_ p: MKMapPoint, _ isLift: Bool) -> [(line: Line, along: Double)] {
            map.features.filter { $0.isLift == isLift && !$0.isArea && $0.points.count > 1 && $0.distance(to: p) < 30 * meter }.map { feature in
                let line = Line(feature)
                return (line, line.closest(to: p).along)
            }
        }
        let ends = near(b, arriving)
        guard !ends.isEmpty else { return nil }
        var best: (way: Way, length: Double)?
        for (first, from) in near(a, leaving) {
            for (second, to) in ends {
                if first.feature.id == second.feature.id {
                    let length = abs(to - from)
                    guard !leaving || to >= from, length < best?.length ?? .infinity else { continue }
                    let points = first.piece(from, to)
                    best = (Way(points: points, lifts: points.dropFirst().map { _ in leaving }), length)
                    continue
                }
                for (off, on) in meetings(first, second, within: (leaving || arriving ? 60 : 25) * meter) {
                    let p = first.point(off), q = second.point(on)
                    let length = abs(off - from) + hypot(q.x - p.x, q.y - p.y) + abs(to - on)
                    guard !leaving || off >= from, !arriving || to >= on, length < best?.length ?? .infinity else { continue }
                    let one = first.piece(from, off), two = second.piece(on, to)
                    best = (Way(points: one + two, lifts: one.dropFirst().map { _ in leaving } + [false] + two.dropFirst().map { _ in arriving }), length)
                }
            }
        }
        return best
    }

    /// Where you can change from one line to the other, as places along both.
    private static func meetings(_ a: Line, _ b: Line, within limit: Double) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        if a.feature.isLift, b.feature.isLift {
            out = [(a.reached.last!, 0)]
        } else if a.feature.isLift {
            out = [(a.reached.last!, b.closest(to: a.feature.points.last!).along)]
        } else if b.feature.isLift {
            out = [(a.closest(to: b.feature.points[0]).along, 0)]
        } else {
            out = zip(a.feature.points, a.reached).map { ($1, b.closest(to: $0).along) } + zip(b.feature.points, b.reached).map { (a.closest(to: $0).along, $1) }
        }
        return out.filter { off, on in
            let p = a.point(off), q = b.point(on)
            return hypot(p.x - q.x, p.y - q.y) < limit
        }
    }
}
