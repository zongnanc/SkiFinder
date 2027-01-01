import SceneKit
import simd

/// Small chairs, cabins and tow bars that hang from the lifts and move along them: up on one side and down on the other.
/// The graphics chip moves them, so all it needs is how far they've come.
struct Chairs: @unchecked Sendable {
    /// The places of every cable, `samples` evenly spaced ones in a row, from the bottom to the top. Last comes how fast it runs, where a chairlift is 1.
    private(set) var cables: [SIMD4<Float>] = []
    private(set) var rows = 0
    static let samples = 512

    private var places: [SIMD3<Float>] = [], ups: [SIMD3<Float>] = [], tints: [SIMD3<Float>] = []
    /// The row of its cable and where it starts, the length of the whole round and its side, and how far to the side it is and how important.
    private var rides: [SIMD2<Float>] = [], rounds: [SIMD2<Float>] = [], spots: [SIMD2<Float>] = []
    private var corners: [UInt32] = []

    var geometry: SCNGeometry? {
        guard !corners.isEmpty else { return nil }
        return SCNGeometry(sources: [.init(places, .vertex), .init(ups, .normal), .init(tints, .color), .init(rides, .texcoord), .init(rounds, .texcoord), .init(spots, .texcoord)],
                           elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
    }

    init(_ paths: [Mountain.Path]) {
        struct Lift { let type: String, line: [Place], reached: [Double] }
        let lifts = paths.compactMap { path -> Lift? in
            guard case .lift(let type) = path.feature.kind, !path.feature.isArea, type != "magic_carpet", path.line.count > 1 else { return nil }
            // Up is where the mountain is higher.
            let line = path.line.first!.y <= path.line.last!.y ? path.line : path.line.reversed()
            var reached = [0.0]
            for (a, b) in zip(line, line.dropFirst()) { reached.append(reached.last! + distance(a, b)) }
            return reached.last! > (type == "rope_tow" ? 25 : 60) ? Lift(type: type, line: line, reached: reached) : nil
        }
        // Huge resorts get more room between chairs, so the map stays quick.
        let all = lifts.reduce(0) { $0 + 2 * $1.reached.last! }, least = all / 1100
        for lift in lifts {
            let long = lift.reached.last!, tow = Self.tow(lift.type)
            var i = 0
            for k in 0..<Self.samples {
                let at = long * Double(k) / Double(Self.samples - 1)
                while i < lift.line.count - 2, lift.reached[i + 1] < at { i += 1 }
                let t = max(0, min(1, (at - lift.reached[i]) / max(0.01, lift.reached[i + 1] - lift.reached[i])))
                cables.append(SIMD4(SIMD3<Float>(lift.line[i] + (lift.line[i + 1] - lift.line[i]) * t), tow == nil ? 1 : 0.6))
            }
            switch lift.type {
            case "cable_car", "funicular", "railway":
                // Two cars that pass each other halfway.
                for side in [-1.0, 1] { add(lift.type == "cable_car" ? .tram : .train, phase: side > 0 ? 0 : 0.5, round: 2 * long, side: side, apart: 4.5, rank: 0) }
            default:
                let kind = tow ?? (lift.type == "gondola" ? .cabin : .chair)
                let between: Double = switch kind { case .cabin: 84; case .handle: 13; case .tee, .jay, .plate: 32; default: 58 }
                let count = max(2, Int(2 * long / max(least, between)))
                for k in 0..<count {
                    // From far away only every second or fourth one shows.
                    let rank = k % 2 == 0 ? (k % 4 == 0 ? 0 : 0.4) : 0.8
                    add(lift.type == "mixed_lift" && k % 3 == 0 ? .cabin : kind, phase: Double(k) / Double(count), round: 2 * long, side: 0, apart: kind == .handle ? 1.3 : tow != nil ? 2.2 : 3.8, rank: rank)
                }
            }
            rows += 1
        }
    }

    private enum Kind { case chair, cabin, tee, jay, plate, handle, tram, train }

    /// What you hold on to or sit against on a lift that pulls you over the snow. Nil for the ones that carry you.
    private static func tow(_ type: String) -> Kind? {
        switch type {
        case "t-bar", "drag_lift": .tee
        case "j-bar": .jay
        case "platter": .plate
        case "rope_tow": .handle
        default: nil
        }
    }

    private static let steel = SIMD3<Float>(0.30, 0.32, 0.38), seat = SIMD3<Float>(0.13, 0.17, 0.27), red = SIMD3<Float>(0.87, 0.16, 0.17)
    private static let glass = SIMD3<Float>(0.16, 0.26, 0.38), roof = SIMD3<Float>(0.96, 0.97, 0.99)

    /// Bigger than they are, so you can see them. In meters: ahead, to the right, and up from the cable.
    private mutating func add(_ kind: Kind, phase: Double, round: Double, side: Double, apart: Double, rank: Double) {
        func box(_ x: ClosedRange<Double>, _ y: ClosedRange<Double>, _ z: ClosedRange<Double>, _ tint: SIMD3<Float>) {
            for axis in 0..<3 { for isHigh in [false, true] {
                var up = SIMD3<Float>()
                up[axis] = isHigh ? 1 : -1
                let first = UInt32(places.count), others = [0, 1, 2].filter { $0 != axis }
                for (u, v) in [(false, false), (true, false), (true, true), (false, true)] {
                    var isFar = [false, false, false]
                    isFar[axis] = isHigh
                    isFar[others[0]] = u
                    isFar[others[1]] = v
                    places.append(SIMD3(Float(isFar[0] ? x.upperBound : x.lowerBound), Float(isFar[1] ? y.upperBound : y.lowerBound), Float(isFar[2] ? z.upperBound : z.lowerBound)))
                    ups.append(up)
                    tints.append(tint)
                    rides.append(SIMD2(Float(rows), Float(phase)))
                    rounds.append(SIMD2(Float(round), Float(side)))
                    spots.append(SIMD2(Float(apart), Float(rank)))
                }
                corners += [first, first + 1, first + 2, first, first + 2, first + 3]
            } }
        }
        /// A cabin with a band of windows and a white roof.
        func cabin(_ long: Double, _ wide: Double, _ low: Double, _ high: Double) {
            let tall = high - low
            box(-long...long, -wide...wide, low...(low + tall * 0.42), Self.red)
            box(-(long * 0.96)...(long * 0.96), -(wide * 0.96)...(wide * 0.96), (low + tall * 0.42)...(high - tall * 0.16), Self.glass)
            for x in [-long, long - 0.35] { for y in [-wide, wide - 0.35] { box(x...(x + 0.35), y...(y + 0.35), (low + tall * 0.42)...(high - tall * 0.16), Self.red) } }
            box(-(long * 1.04)...(long * 1.04), -(wide * 1.04)...(wide * 1.04), (high - tall * 0.16)...high, Self.roof)
        }
        switch kind {
        case .chair:
            box(-0.2...0.2, -0.2...0.2, -3.4...0.4, Self.steel)
            box(-0.2...0.2, -2.5...2.5, -3.7...(-3.3), Self.steel)
            for y in [-2.5, 2.1] { box(-0.2...0.2, y...(y + 0.4), -6.2...(-3.7), Self.steel) }
            box(-0.9...1.3, -2.5...2.5, -6.7...(-6.1), Self.seat)
            box(-1.2...(-0.7), -2.5...2.5, -6.4...(-4.5), Self.seat)
        case .cabin:
            box(-0.2...0.2, -0.2...0.2, -2.6...0.4, Self.steel)
            cabin(2.3, 2.1, -7.6, -2.6)
        case .tee, .jay, .plate:
            box(-0.22...0.22, -0.22...0.22, -3.7...0.4, Self.steel)
            box(-0.45...0.45, -0.45...0.45, -0.9...0.1, Self.seat)   // where the line is wound up
            switch kind {
            case .tee: box(-0.35...0.35, -2.1...2.1, -4.3...(-3.6), Self.red)
            case .jay: box(-0.35...0.35, -0.3...2.1, -4.3...(-3.6), Self.red)
            default: box(-0.95...0.95, -0.95...0.95, -4.2...(-3.7), Self.red)
            }
        case .handle:
            box(-0.18...0.18, -0.18...0.18, -1.3...0.3, Self.steel)
            box(-0.3...0.3, -1.1...1.1, -1.8...(-1.2), Self.red)
        case .tram:
            box(-0.3...0.3, -0.3...0.3, -3.4...0.4, Self.steel)
            box(-2.6...2.6, -0.3...0.3, -0.1...0.5, Self.steel)
            cabin(4.8, 2.9, -9.6, -3.4)
        case .train:
            cabin(6.0, 2.4, -0.6, 4.6)
        }
    }
}
