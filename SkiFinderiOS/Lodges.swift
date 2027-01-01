import MapKit
import SceneKit
import simd

/// A small mountain lodge in 3D for each restaurant, cafe and bar: snow on the roof, lights in the windows, and a terrace down the slope.
struct Lodges: @unchecked Sendable {
    struct Lodge {
        /// What's in it. Places right next to each other share one.
        var food: [TrailFeature]
        let root: Place
        /// It goes away when lodges get this many times bigger than they are, because it would run into a more important one.
        let limit: Double
    }
    private(set) var all: [Lodge] = []

    /// Meters across in the plan below.
    static let wide = 30.0
    /// Up close a lodge is a little lower than the trees around it. From far away it's bigger than it is, like everything else, so you can see it. The same as in the shader.
    static func scale(away: Double) -> Double { 0.7 * pow(1 + pow(away / 1300, 2.7), 1 / 3) }

    private var places: [SIMD3<Float>] = [], ups: [SIMD3<Float>] = [], tints: [SIMD3<Float>] = []
    /// Where it stands on the map, how high and its limit, and its number.
    private var roots: [SIMD2<Float>] = [], limits: [SIMD2<Float>] = [], numbers: [SIMD2<Float>] = []

    var geometry: SCNGeometry? {
        guard !places.isEmpty else { return nil }
        return SCNGeometry(sources: [.init(places, .vertex), .init(ups, .normal), .init(tints, .color), .init(roots, .texcoord), .init(limits, .texcoord), .init(numbers, .texcoord)],
                           elements: [SCNGeometryElement(indices: (0..<UInt32(places.count)).map { $0 }, primitiveType: .triangles)])
    }

    /// `bearing` is where you look in the usual view.
    init(_ food: [TrailFeature], _ ground: Ground, bearing: Double) {
        // Toward you, and a little to the side, so you see two walls.
        let turn = (bearing - 28) * .pi / 180, viewer = Place(-sin(turn), 0, cos(turn))
        func rank(_ f: TrailFeature) -> Int { (f.kind == .food(.restaurant) ? 0 : 2) + (f.name == nil ? 1 : 0) }
        for f in food.sorted(by: { (rank($0), $0.id) < (rank($1), $1.id) }) {
            let root = ground.place(f.points[0])
            guard ground.contains(root.x, root.z, less: 12) else { continue }
            let near = all.indices.map { (i: $0, gap: hypot(all[$0].root.x - root.x, all[$0].root.z - root.z)) }.min { $0.gap < $1.gap }
            if let near, near.gap < Self.wide * 1.15 { all[near.i].food.append(f); continue }
            all.append(Lodge(food: [f], root: root, limit: near.map { $0.gap / Self.wide } ?? 1e5))
            build(all.count - 1, ground, viewer, isLarge: f.kind == .food(.restaurant))
        }
    }

    private static let snow = SIMD3<Float>(0.97, 0.985, 1.0), timber = SIMD3<Float>(0.50, 0.28, 0.14), dark = SIMD3<Float>(0.27, 0.15, 0.08), stone = SIMD3<Float>(0.60, 0.57, 0.55)
    private static let deck = SIMD3<Float>(0.76, 0.55, 0.34), frame = SIMD3<Float>(0.98, 0.95, 0.88), door = SIMD3<Float>(0.62, 0.12, 0.12)
    /// More than 1 means it shines by itself.
    private static let light = SIMD3<Float>(1.5, 0.80, 0.34)
    private static let red = SIMD3<Float>(0.90, 0.17, 0.18), yellow = SIMD3<Float>(1.0, 0.76, 0.16)

    /// In meters: x down the slope, where the front is, y to the side, and z up from the floor.
    private mutating func build(_ number: Int, _ ground: Ground, _ viewer: Place, isLarge: Bool) {
        let lodge = all[number], root = lodge.root, up = ground.up(root.x, root.z)
        // On gentle ground the front is where you usually see it.
        let front = Place(up.x, 0, up.z) + viewer * 0.45, way = length(front) > 0.02 ? normalize(front) : viewer, right = Place(-way.z, 0, way.x)
        func land(_ x: Double, _ y: Double) -> Double { let p = root + way * x + right * y; return ground.height(p.x, p.z) - root.y }
        // The back stands a little in the slope, and stone walls carry the front.
        let corners = [(-7.0, -11.0), (-7, 11), (7, -11), (7, 11), (17, -9), (17, 9)].map { land($0.0, $0.1) }
        let floor = max(0.3, corners.max()! - 3), base = corners.min()! - floor - 2

        func quad(_ a: Place, _ b: Place, _ c: Place, _ d: Place, _ out: Place, _ tint: SIMD3<Float>) {
            var n: Place = cross(b - a, c - a)
            if length(n) < 1e-6 { n = cross(c - a, d - a) }
            guard length(n) > 1e-6 else { return }
            n = normalize(n)
            if dot(n, out) < 0 { n = -n }
            let normal = SIMD3<Float>(way * n.x + right * n.y + Place(0, 1, 0) * n.z)
            for p in [a, b, c, a, c, d] {
                places.append(SIMD3<Float>(way * p.x + right * p.y + Place(0, p.z + floor, 0)))
                ups.append(normal)
                tints.append(tint)
                roots.append(SIMD2(Float(root.x), Float(root.z)))
                limits.append(SIMD2(Float(root.y), Float(lodge.limit)))
                numbers.append(SIMD2(Float(number), 0))
            }
        }
        func box(_ x: ClosedRange<Double>, _ y: ClosedRange<Double>, _ z: ClosedRange<Double>, _ tint: SIMD3<Float>, top: SIMD3<Float>? = nil) {
            let (a, b, c, d, e, f) = (x.lowerBound, x.upperBound, y.lowerBound, y.upperBound, z.lowerBound, z.upperBound)
            quad(Place(a, c, f), Place(b, c, f), Place(b, d, f), Place(a, d, f), Place(0, 0, 1), top ?? tint)
            for (s, sign) in [(a, -1.0), (b, 1)] { quad(Place(s, c, e), Place(s, d, e), Place(s, d, f), Place(s, c, f), Place(sign, 0, 0), tint) }
            for (s, sign) in [(c, -1.0), (d, 1)] { quad(Place(a, s, e), Place(b, s, e), Place(b, s, f), Place(a, s, f), Place(0, sign, 0), tint) }
        }
        /// A lit window with a light frame. On the front, or on a side with `side` -1 or 1.
        func window(_ at: Double, _ half: Double, _ low: Double, _ high: Double, wall: Double, side: Double = 0, _ tint: SIMD3<Float> = Lodges.light) {
            for (grow, off, color) in [(0.3, 0.06, Self.frame), (0, 0.14, tint)] {
                let a = at - half - grow, b = at + half + grow, l = low - grow, h = high + grow
                if side == 0 { quad(Place(wall + off, a, l), Place(wall + off, b, l), Place(wall + off, b, h), Place(wall + off, a, h), Place(1, 0, 0), color) } else {
                    let y = wall + off * side
                    quad(Place(a, y, l), Place(b, y, l), Place(b, y, h), Place(a, y, h), Place(0, side, 0), color)
                }
            }
        }
        /// Two slopes of thick snow on dark boards. The ridge goes along x, or along y if it's turned.
        func roof(_ along: ClosedRange<Double>, middle: Double, half: Double, ridge: Double, eave: Double, isTurned: Bool = false) {
            func at(_ u: Double, _ v: Double, _ z: Double) -> Place { isTurned ? Place(v, u, z) : Place(u, v, z) }
            for s in [-1.0, 1] {
                for (high, low, tint) in [(1.1, 0.0, Self.snow), (0, -0.8, Self.dark)] {
                    let (a, b, e) = (along.lowerBound, along.upperBound, middle + s * half)
                    quad(at(a, middle, ridge + high), at(b, middle, ridge + high), at(b, e, eave + high), at(a, e, eave + high), at(0, s, 1.5), tint)
                    quad(at(a, e, eave + low), at(b, e, eave + low), at(b, e, eave + high), at(a, e, eave + high), at(0, s, 0), tint)
                    for (u, sign) in [(a, -1.0), (b, 1)] { quad(at(u, middle, ridge + low), at(u, e, eave + low), at(u, e, eave + high), at(u, middle, ridge + high), at(sign, 0, 0), tint) }
                }
            }
        }
        /// Triangles below the roof.
        func gable(_ wall: Double, _ sign: Double, half: Double, low: Double, high: Double, middle: Double = 0, isTurned: Bool = false) {
            func at(_ v: Double, _ z: Double) -> Place { isTurned ? Place(middle + v, wall, z) : Place(wall, middle + v, z) }
            quad(at(-half, low), at(half, low), at(0, high), at(0, high), isTurned ? Place(0, sign, 0) : Place(sign, 0, 0), Self.timber)
        }

        // The house.
        box(-7...7, -11...11, base...3.4, Self.stone)
        box(-7...7, -11...11, 3.4...7.2, Self.timber)
        for (x, sign) in [(-7.0, -1.0), (7, 1)] { gable(x, sign, half: 11, low: 7.2, high: 14) }
        roof(-8.8...9.4, middle: 0, half: 13.4, ridge: 14.2, eave: 5.9)
        for y in [-8.2, -4.8, 4.8, 8.2] { window(y, 1.1, 0.9, 2.7, wall: 7) }
        window(0, 1.5, 0, 2.7, wall: 7, Self.door)
        for y in [-7.6, -2.6, 2.6, 7.6] { window(y, 1.3, 4.7, 6.7, wall: 7) }
        window(0, 1.4, 8.8, 11, wall: 7)
        for side in [-1.0, 1] { for x in [-4.2, 0, 4.2] {
            window(x, 1.1, 4.6, 6.3, wall: 11 * side, side: side)
            if side < 0 || !isLarge { window(x, 1.1, 0.9, 2.6, wall: 11 * side, side: side) }
        } }
        // A balcony, and a chimney with snow on it.
        box(7...9.3, -10...10, 3.5...3.9, Self.deck)
        box(9.1...9.3, -10...10, 4.5...4.85, Self.dark)
        for y in stride(from: -9.9, through: 9.9, by: 3.3) { box(9.1...9.3, (y - 0.12)...(y + 0.12), 3.9...4.5, Self.dark) }
        box(-4.6...(-2.2), 4...6.4, 8...17.2, Self.stone)
        box(-4.9...(-1.9), 3.7...6.7, 17.2...18, Self.snow)
        // The terrace, with sunshades.
        box(7...17, -9.5...9.5, base...0.1, Self.stone, top: Self.deck)
        for (y, tint) in [(-6.0, Self.red), (0, Self.yellow), (6, Self.red)] {
            box(12.9...13.1, (y - 0.1)...(y + 0.1), 0.1...4, Self.dark)
            for k in 0..<8 {
                let a = Double(k) * .pi / 4, b = a + .pi / 4, tip = Place(13, y, 4.9)
                quad(Place(13 + 2.5 * cos(a), y + 2.5 * sin(a), 3.5), Place(13 + 2.5 * cos(b), y + 2.5 * sin(b), 3.5), tip, tip, Place(cos(a), sin(a), 2), k % 2 == 0 ? tint : Self.frame)
            }
        }
        if isLarge {
            // A lower wing with its own roof.
            box(-6...3, 11...18, base...2, Self.stone)
            box(-6...3, 11...18, 2...4.4, Self.timber)
            gable(18, 1, half: 4.5, low: 4.4, high: 8, middle: -1.5, isTurned: true)
            roof(10.5...19.4, middle: -1.5, half: 6, ridge: 8.2, eave: 3.6, isTurned: true)
            for y in [13.0, 16.1] { window(y, 1, 1, 2.9, wall: 3) }
            window(-1.5, 1.5, 1, 3.2, wall: 18, side: 1)
        }
    }
}
