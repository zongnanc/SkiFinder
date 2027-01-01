import Foundation
import CoreLocation
import MapKit

/// What a skier is up to. Friends get to see it too, so the names are part of what's stored in iCloud.
enum SkiActivity: String {
    case riding, lift, stopped
}

/// Tells riding, taking a lift and standing still apart from a series of locations.
struct SkiActivityDetector {
    /// Following a lift line for this long puts you on it.
    static let liftAfter: TimeInterval = 4
    static let stoppedAfter: TimeInterval = 10

    /// Nil until there's enough to tell.
    private(set) var activity: SkiActivity?

    private var recent: [CLLocation] = []
    private var anchor: CLLocation?
    private var movedAt: Date?
    private var movingSince: Date?
    private(set) var ridingLift: TrailFeature?
    private var candidate: (lift: TrailFeature, since: Date)?
    private var offSince: Date?
    private var downSince: Date?
    private var topSince: Date?

    mutating func add(_ fix: CLLocation, on map: TrailMap?) {
        let now = fix.timestamp
        if let last = recent.last, now <= last.timestamp { return }
        // After a gap, such as a tunnel, old movement says nothing.
        if let last = recent.last, now.timeIntervalSince(last.timestamp) > 15 { recent = []; movingSince = nil; candidate = nil; offSince = nil; downSince = nil; topSince = nil }
        recent.append(fix)
        recent.removeAll { now.timeIntervalSince($0.timestamp) > 6 && $0 !== fix }
        if anchor == nil { anchor = fix; movedAt = now }

        let start = recent.first!, span = now.timeIntervalSince(start.timestamp)
        // Standing still, the position drifts but the GPS speed stays near zero, so the lower one counts.
        let speeds = recent.map(\.speed).filter { $0 >= 0 }
        let pace = span >= 2 ? min(fix.distance(from: start) / span, speeds.isEmpty ? .infinity : speeds.reduce(0, +) / Double(speeds.count)) : 0

        // Moving, by the GPS speed or by getting well away from where you stood.
        if (fix.speed >= 0 ? fix.speed : pace) >= 0.9 {
            if movingSince == nil { movingSince = now }
        } else { movingSince = nil }
        let away = pace >= 0.4 && fix.distance(from: anchor!) > max(15, min(fix.horizontalAccuracy, 30))
        let moving = away || movingSince.map { now.timeIntervalSince($0) >= 1.5 } == true
        if moving { anchor = fix; movedAt = now }

        followLift(fix, from: start, span: span, pace: pace, on: map)
        if ridingLift != nil { activity = .lift }
        // Off the lift is off, also when you stand still right after.
        else if moving || activity == .lift { activity = .riding }
        tick(now)
    }

    /// Call every second, because no new locations may come while you stand still.
    mutating func tick(_ now: Date) {
        guard let movedAt, now.timeIntervalSince(movedAt) >= Self.stoppedAfter else { return }
        // A lift that pauses halfway keeps you on it. At the top or bottom you've got off.
        if let lift = ridingLift, let here = recent.last, let a = lift.points.first, let b = lift.points.last {
            let p = MKMapPoint(here.coordinate)
            if min(p.distance(to: a), p.distance(to: b)) > 40 { return }
        }
        ridingLift = nil
        activity = .stopped
    }

    private mutating func followLift(_ fix: CLLocation, from start: CLLocation, span: TimeInterval, pace: Double, on map: TrailMap?) {
        guard let map, fix.horizontalAccuracy <= 50, span >= 2 else { return }
        let now = fix.timestamp
        let close = max(15, min(fix.horizontalAccuracy, 25))

        if let lift = ridingLift {
            // Past the top of the line, or turning off it there. Twice in a row, because one position can be wrong.
            let past = Self.past(lift, fix, from: recent.last { now.timeIntervalSince($0.timestamp) >= 2 } ?? start)
            if past > 0 {
                if past > 1 || topSince.map({ now.timeIntervalSince($0) >= 1 }) == true {
                    candidate = nil; offSince = nil; downSince = nil; topSince = nil
                    // Some lifts are mapped in parts, and gondolas can go on from a middle station.
                    ridingLift = map.features.first { Self.goesOn($0, after: lift) && Self.follows($0, fix, from: start, pace: pace, within: close) }
                    return
                }
                if topSince == nil { topSince = now }
            } else { topSince = nil }
            // Turned around, so skiing down. The last three seconds are enough to see that.
            let back = recent.last { now.timeIntervalSince($0.timestamp) >= 3 } ?? start
            if pace >= 1, fix.distance(from: back) >= 6, let along = Self.along(lift, from: back, to: fix), along < -0.5 {
                if let downSince, now.timeIntervalSince(downSince) >= 1 { ridingLift = nil; candidate = nil; offSince = nil; self.downSince = nil; return }
                if downSince == nil { downSince = now }
            } else { downSince = nil }
            if Self.follows(lift, fix, from: start, pace: pace, within: 40, along: 0.5) {
                offSince = nil
                anchor = fix; movedAt = now
            } else if pace >= 1 || Self.meters(lift, fix) > 40 {
                if let offSince, now.timeIntervalSince(offSince) >= 3 { ridingLift = nil; candidate = nil; self.offSince = nil }
                else if offSince == nil { offSince = now }
            }
            return
        }
        if let candidate, !Self.isAtTop(candidate.lift, fix), Self.follows(candidate.lift, fix, from: start, pace: pace, within: close) {
            if now.timeIntervalSince(candidate.since) >= Self.liftAfter {
                ridingLift = candidate.lift
                anchor = fix; movedAt = now; offSince = nil
            }
            return
        }
        candidate = map.features.filter { $0.isLift && !$0.isArea && !Self.isAtTop($0, fix) && Self.follows($0, fix, from: start, pace: pace, within: close) }
            .min { Self.meters($0, fix) < Self.meters($1, fix) }
            .map { ($0, start.timestamp) }
    }

    /// Above 0 when you've left the lift at its top, and above 1 when there's no doubt.
    private static func past(_ lift: TrailFeature, _ fix: CLLocation, from back: CLLocation) -> Double {
        guard let here = place(fix, on: lift), here.left < topStretch(lift) else { return 0 }
        let doubt = max(5, min(fix.horizontalAccuracy * 0.7, 14))
        let out = max(-here.left / doubt, here.beside / (doubt * 1.6))
        if out > 1 { return out > 2 ? 2 : 1 }
        // Still close to the line, but heading somewhere else.
        guard fix.distance(from: back) >= doubt, let along = along(lift, from: back, to: fix), along < 0.6 else { return 0 }
        return 1
    }

    /// The last meters of a lift, where you get off.
    private static func topStretch(_ lift: TrailFeature) -> Double {
        min(25, zip(lift.points, lift.points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) } / 4)
    }

    private static func isAtTop(_ lift: TrailFeature, _ fix: CLLocation) -> Bool {
        place(fix, on: lift).map { $0.left < topStretch(lift) } ?? false
    }

    /// Whether `next` starts where `lift` ends and is really the same ride.
    private static func goesOn(_ next: TrailFeature, after lift: TrailFeature) -> Bool {
        guard next.isLift, !next.isArea, next.id != lift.id, let end = lift.points.last, let start = next.points.first, end.distance(to: start) < 40 else { return false }
        return (next.name != nil && next.name == lift.name) || (next.kind == lift.kind && next.kind == .lift("gondola"))
    }

    /// Meters left to the top along the line, negative once past it, and meters beside the line.
    private static func place(_ fix: CLLocation, on lift: TrailFeature) -> (left: Double, beside: Double)? {
        let p = MKMapPoint(fix.coordinate), points = lift.points
        guard points.count > 1 else { return nil }
        var best = Double.infinity, out: (left: Double, beside: Double)?, left = 0.0
        for i in stride(from: points.count - 2, through: 0, by: -1) {
            let a = points[i], b = points[i + 1], dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
            guard length > 0 else { continue }
            let free = ((p.x - a.x) * dx + (p.y - a.y) * dy) / (length * length)
            // Only the last piece goes on past its end.
            let t = max(0, i == points.count - 2 ? free : min(1, free))
            let d = hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
            if d < best { best = d; out = (left + (1 - t) * length, d) }
            left += length
        }
        let meters = MKMetersPerMapPointAtLatitude(fix.coordinate.latitude)
        return out.map { ($0.left * meters, $0.beside * meters) }
    }

    private static func meters(_ lift: TrailFeature, _ fix: CLLocation) -> Double {
        lift.distance(to: MKMapPoint(fix.coordinate)) * MKMetersPerMapPointAtLatitude(fix.coordinate.latitude)
    }

    /// Near the line from start to end of the last few seconds, going up the way the lift does.
    /// Going down is always riding, also right under a chairlift.
    private static func follows(_ lift: TrailFeature, _ fix: CLLocation, from start: CLLocation, pace: Double, within limit: Double, along least: Double = 0.85) -> Bool {
        guard pace >= 0.4, pace <= 13, meters(lift, fix) <= limit, meters(lift, start) <= limit else { return false }
        return (along(lift, from: start, to: fix) ?? 0) > least
    }

    /// 1 is straight up the lift's line, -1 straight down.
    private static func along(_ lift: TrailFeature, from start: CLLocation, to fix: CLLocation) -> Double? {
        let p = MKMapPoint(fix.coordinate), q = MKMapPoint(start.coordinate)
        let dx = p.x - q.x, dy = p.y - q.y
        guard let way = direction(of: lift, at: p), dx != 0 || dy != 0 else { return nil }
        return (dx * way.x + dy * way.y) / (hypot(dx, dy) * hypot(way.x, way.y))
    }

    private static func direction(of lift: TrailFeature, at p: MKMapPoint) -> (x: Double, y: Double)? {
        var best = Double.infinity, way: (Double, Double)?
        for (a, b) in zip(lift.points, lift.points.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
            guard length > 0 else { continue }
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
            let d = hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
            if d < best { best = d; way = (dx, dy) }
        }
        return way
    }
}
