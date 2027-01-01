import MapKit
import SceneKit
import simd

/// Where the runs are: smooth snow without trees.
struct Slopes: Sendable {
    let columns: Int, rows: Int
    /// How much each spot is a run, from 0 to 255, seen from above.
    let smooth: [UInt8]
    /// Where no trees stand. A bit more than the runs, and below the lifts.
    private let clear: [UInt8]
    private let scale: Double, wide: Double, deep: Double

    /// `clearings` are places with room around them.
    init(_ paths: [Mountain.Path], _ ground: Ground, clearings: [Place]) {
        let long = max(ground.wide, ground.deep), pixels = max(1024, min(4096, long / 2.5))
        let scale = pixels / long, wide = ground.wide, deep = ground.deep
        let columns = max(1, Int((wide * scale).rounded())), rows = max(1, Int((deep * scale).rounded()))
        func draw(_ clearings: [Place] = [], _ half: (TrailFeature) -> Double?) -> [UInt8] {
            var all = [UInt8](repeating: 0, count: columns * rows)
            all.withUnsafeMutableBytes { bytes in
                guard let c = CGContext(data: bytes.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                c.translateBy(x: 0, y: Double(rows))
                c.scaleBy(x: scale, y: -scale)
                c.translateBy(x: wide / 2, y: deep / 2)
                c.setLineCap(.round)
                c.setLineJoin(.round)
                c.setFillColor(gray: 1, alpha: 1)
                c.setStrokeColor(gray: 1, alpha: 1)
                for p in clearings { c.fillEllipse(in: CGRect(x: p.x - 24, y: p.z - 24, width: 48, height: 48)) }
                for path in paths {
                    guard let half = half(path.feature), path.line.count > 1 else { continue }
                    c.addLines(between: path.line.map { CGPoint(x: $0.x, y: $0.z) })
                    if path.feature.isArea { c.closePath(); c.fillPath() } else { c.setLineWidth(2 * half); c.strokePath() }
                }
            }
            return all
        }
        /// Meters to each side of the line on the map.
        func half(_ feature: TrailFeature) -> Double? {
            switch feature.kind {
            case .lift, .food: return nil
            case .connection: return 7
            case .park: return 18
            case .run: return feature.isGladed ? nil : 14
            }
        }
        smooth = draw([], half)
        // Runs through the trees keep their trees, with just enough room to ski.
        clear = draw(clearings) { $0.isLift ? 9 : $0.isGladed ? ($0.isArea ? nil : 4) : half($0).map { $0 + 5 } }
        (self.columns, self.rows, self.scale, self.wide, self.deep) = (columns, rows, scale, wide, deep)
    }

    func isClear(_ x: Double, _ z: Double) -> Bool {
        let c = Int((x + wide / 2) * scale), r = Int((z + deep / 2) * scale)
        return c >= 0 && r >= 0 && c < columns && r < rows && clear[r * columns + c] > 100
    }
}

/// Small trees in 3D, standing where the aerial photo shows forest.
struct Forest: @unchecked Sendable {
    /// Trees that stand together. Those you can't see aren't drawn.
    let tiles: [SCNNode]
    /// How thick the forest is, from 0 to 255, seen from above.
    let thick: [UInt8]
    let columns: Int, rows: Int

    private static let most = 45_000.0, closest = 12.5
    /// Points around a branch, in two rings with a tip each.
    static let points = 5

    init?(_ photo: CGImage, _ ground: Ground, _ slopes: Slopes) {
        let long = max(ground.wide, ground.deep), scale = min(1500, long / 8, Double(max(photo.width, photo.height))) / long
        let w = Int((ground.wide * scale).rounded()), h = Int((ground.deep * scale).rounded())
        guard w > 8, h > 8 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let isRead = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let c = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(photo, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard isRead else { return nil }
        let isTree = Self.trees(pixels, w, h)
        let soft = Self.blurred(isTree.map { $0 ? 255 : 0 }, w, h)
        thick = soft.map { UInt8(max(0, min(255, $0))) }
        (columns, rows) = (w, h)

        // As dense as it can be without getting slow.
        func spot(_ x: Double, _ z: Double) -> Int { min(h - 1, max(0, Int((z + ground.deep / 2) * scale))) * w + min(w - 1, max(0, Int((x + ground.wide / 2) * scale))) }
        var wooded = 0.0
        for r in stride(from: 0, to: h, by: 3) { for c in stride(from: 0, to: w, by: 3) where isTree[r * w + c] {
            let x = (Double(c) + 0.5) / scale - ground.wide / 2, z = (Double(r) + 0.5) / scale - ground.deep / 2
            if !slopes.isClear(x, z), ground.contains(x, z) { wooded += 9 / scale / scale }
        } }
        let gap = max(Self.closest, (wooded / Self.most).squareRoot())
        var state: UInt64 = 20_261_231
        /// The same trees every time.
        func chance() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var n = state
            n = (n ^ (n >> 30)) &* 0xBF58_476D_1CE4_E5B9
            n = (n ^ (n >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((n ^ (n >> 31)) >> 11) / Double(1 << 53)
        }
        struct Tree { let root: SIMD3<Float>, tall: Float, rank: Float }
        let side = max(600, long / 9), across = Int(ground.wide / side) + 1
        var groups: [Int: [Tree]] = [:]
        for r in 0..<Int(ground.deep / gap) { for c in 0..<Int(ground.wide / gap) {
            let x = (Double(c) + 0.1 + 0.8 * chance()) * gap - ground.wide / 2, z = (Double(r) + 0.1 + 0.8 * chance()) * gap - ground.deep / 2
            let size = chance(), rank = chance()
            guard isTree[spot(x, z)], !slopes.isClear(x, z), ground.contains(x, z, less: 8) else { continue }
            let tall = min(26, gap * 0.95) * (0.7 + 0.6 * size)
            let tile = Int((z + ground.deep / 2) / side) * across + Int((x + ground.wide / 2) / side)
            groups[tile, default: []].append(Tree(root: SIMD3(Float(x), Float(ground.height(x, z)), Float(z)), tall: Float(tall), rank: Float(rank)))
        } }
        let n = UInt32(Self.points)
        tiles = groups.values.map { trees in
            var values: [Float] = [], corners: [UInt32] = []
            values.reserveCapacity(trees.count * 2 * Int(n + 1) * 7)
            corners.reserveCapacity(trees.count * 2 * Int(n) * 3)
            var low = trees[0].root, high = low
            for tree in trees {
                low = simd_min(low, tree.root)
                high = simd_max(high, tree.root)
                let first = UInt32(values.count / 7)
                // The shader makes the shape from the number of each corner.
                for k in 0..<(2 * (n + 1)) { values += [tree.root.x, tree.root.y, tree.root.z, Float(k), tree.rank, tree.tall, 0] }
                for ring in [first, first + n + 1] { for k in 0..<n { corners += [ring + k, ring + (k + 1) % n, ring + n] } }
            }
            let data = values.withUnsafeBytes { Data($0) }, count = values.count / 7
            func source(_ semantic: SCNGeometrySource.Semantic, _ parts: Int, _ offset: Int) -> SCNGeometrySource {
                SCNGeometrySource(data: data, semantic: semantic, vectorCount: count, usesFloatComponents: true, componentsPerVector: parts, bytesPerComponent: 4, dataOffset: offset * 4, dataStride: 28)
            }
            let node = SCNNode(geometry: SCNGeometry(sources: [source(.vertex, 3, 0), source(.texcoord, 2, 3), source(.texcoord, 2, 5)],
                                                     elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)]))
            node.boundingBox = (SCNVector3(low - 60), SCNVector3(high + 60))
            return node
        }
    }

    /// Dark and green is forest. So is rough, orange ground in photos from the autumn. Lakes, rock, grass and roofs aren't.
    private static func trees(_ pixels: [UInt8], _ w: Int, _ h: Int) -> [Bool] {
        let count = w * h
        var red = [Float](repeating: 0, count: count), green = red, blue = red, light = red, square = red, shades = [Int](repeating: 0, count: 256)
        for i in 0..<count {
            let r = Float(pixels[i * 4]), g = Float(pixels[i * 4 + 1]), b = Float(pixels[i * 4 + 2]), l = 0.30 * r + 0.59 * g + 0.11 * b
            red[i] = r; green[i] = g; blue[i] = b; light[i] = l; square[i] = l * l
            shades[min(255, Int(l))] += 1
        }
        // The brightness that best splits the photo into dark and bright parts.
        let sum = shades.enumerated().reduce(0.0) { $0 + Double($1.offset * $1.element) }
        var dark = 0.0, darkSum = 0.0, best = (0.0, 85)
        for t in 0..<256 {
            dark += Double(shades[t])
            darkSum += Double(t * shades[t])
            let bright = Double(count) - dark
            guard dark > 0, bright > 0 else { continue }
            let apart = darkSum / dark - (sum - darkSum) / bright, worth = dark * bright * apart * apart
            if worth > best.0 { best = (worth, t) }
        }
        let limit = Float(min(112, max(62, best.1)))
        red = blurred(red, w, h); green = blurred(green, w, h); blue = blurred(blue, w, h)
        let mean = blurred(light, w, h)
        square = blurred(square, w, h)
        return (0..<count).map { i in
            let r = red[i], g = green[i], b = blue[i], rough = max(0, square[i] - mean[i] * mean[i]).squareRoot()
            if light[i] < limit, 2 * g - r - b > 1.5, g >= r - 4, b < g - 1 || rough > 5 { return true }
            return rough > 13 && mean[i] < 150 && r - b > 22 && r > g + 4
        }
    }

    /// The average of 5 by 5 spots around each one.
    private static func blurred(_ values: [Float], _ w: Int, _ h: Int) -> [Float] {
        var half = values, all = values
        for (from, lines, long, next, line) in [(0, h, w, 1, w), (1, w, h, w, 1)] {
            for l in 0..<lines {
                var sum: Float = 0
                for i in -2..<long {
                    if i + 2 < long { sum += from == 0 ? values[l * line + (i + 2) * next] : half[l * line + (i + 2) * next] }
                    if i - 3 >= 0 { sum -= from == 0 ? values[l * line + (i - 3) * next] : half[l * line + (i - 3) * next] }
                    guard i >= 0 else { continue }
                    let mean = sum / Float(min(long - 1, i + 2) - max(0, i - 2) + 1)
                    if from == 0 { half[l * line + i * next] = mean } else { all[l * line + i * next] = mean }
                }
            }
        }
        return all
    }
}

/// A few small jumps, rails and boxes in the terrain parks.
struct Park {
    private var places: [SIMD3<Float>] = [], ups: [SIMD3<Float>] = [], tints: [SIMD3<Float>] = [], spots: [SIMD2<Float>] = [], roots: [SIMD2<Float>] = [], depths: [SIMD2<Float>] = []
    private let ground: Ground

    var geometry: SCNGeometry? {
        guard !places.isEmpty else { return nil }
        return SCNGeometry(sources: [.init(places, .vertex), .init(ups, .normal), .init(tints, .color), .init(spots, .texcoord), .init(roots, .texcoord), .init(depths, .texcoord)],
                           elements: [SCNGeometryElement(indices: (0..<UInt32(places.count)).map { $0 }, primitiveType: .triangles)])
    }

    /// Parks are often mapped as ordinary runs that are only called a park.
    private static func isPark(_ feature: TrailFeature) -> Bool {
        if feature.isLift { return false }
        if feature.kind == .park { return true }
        guard let name = feature.name?.lowercased() else { return false }
        return ["terrain park", "snowpark", "snow park", "fun park", "funpark", "half pipe", "halfpipe", "half-pipe", "superpipe", "slopestyle"].contains(where: name.contains)
    }

    init(_ paths: [Mountain.Path], _ ground: Ground) {
        self.ground = ground
        var taken: [Place] = [], number = 0
        func add(_ p: Place, _ way: Place, room: (Place) -> Bool) {
            guard !taken.contains(where: { hypot($0.x - p.x, $0.z - p.z) < 34 }) else { return }
            taken.append(p)
            let kinds: [Kind] = [.jump, .rail, .box, .jump, .rainbow, .rail]
            var kind = kinds[number % kinds.count]
            // Jumps need space to land.
            if kind == .jump, !room(p + way * 20) || !room(p - way * 14) { kind = .box }
            put(kind, p, way)
            number += 1
        }
        for path in paths where Self.isPark(path.feature) {
            guard number < 220 else { break }
            if path.feature.isArea {
                let low = path.line.reduce(Place(.infinity, 0, .infinity)) { simd_min($0, $1) }, high = path.line.reduce(Place(-.infinity, 0, -.infinity)) { simd_max($0, $1) }
                func isIn(_ p: Place) -> Bool {
                    var isInside = false, a = path.line[path.line.count - 1]
                    for b in path.line {
                        if (a.z > p.z) != (b.z > p.z), p.x < (b.x - a.x) * (p.z - a.z) / (b.z - a.z) + a.x { isInside.toggle() }
                        a = b
                    }
                    return isInside
                }
                let gap = max(12, max(high.x - low.x, high.z - low.z) / 40)
                var free: [Place] = []
                for x in stride(from: low.x + gap / 2, to: high.x, by: gap) { for z in stride(from: low.z + gap / 2, to: high.z, by: gap) {
                    let p = Place(x, ground.height(x, z), z)
                    if isIn(p), isIn(p + Place(7, 0, 0)), isIn(p - Place(7, 0, 0)), isIn(p + Place(0, 0, 7)), isIn(p - Place(0, 0, 7)) { free.append(p) }
                } }
                // From the top down.
                free.sort { $0.y > $1.y }
                var mine: [Place] = []
                for p in free where mine.count < 12 && !mine.contains(where: { hypot($0.x - p.x, $0.z - p.z) < 46 }) {
                    let up = ground.up(p.x, p.z), steep = hypot(up.x, up.z)
                    guard steep > 0.01 else { continue }
                    mine.append(p)
                    add(p, Place(up.x / steep, 0, up.z / steep), room: isIn)
                }
            } else {
                // Down the run, a little to the left and right.
                let line = (path.line.first!.y >= path.line.last!.y ? path.line : path.line.reversed())
                var gone = 0.0, next = 24.0, side = 5.0
                let long = zip(line, line.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.z - $1.0.z) }
                let gap = max(46, long / 12)
                for (a, b) in zip(line, line.dropFirst()) {
                    let piece = hypot(b.x - a.x, b.z - a.z)
                    guard piece > 0.01 else { continue }
                    let way = Place((b.x - a.x) / piece, 0, (b.z - a.z) / piece)
                    while next <= gone + piece, next < long - 16 {
                        let p = a + way * (next - gone) + Place(-way.z, 0, way.x) * side
                        add(p, way) { _ in true }
                        next += gap
                        side = -side
                    }
                    gone += piece
                }
            }
        }
    }

    private enum Kind { case jump, rail, box, rainbow }

    private static let snow = SIMD3<Float>(0.95, 0.98, 1.0), ice = SIMD3<Float>(0.72, 0.83, 0.95), paint = SIMD3<Float>(0.10, 0.45, 0.95)
    private static let red = SIMD3<Float>(0.90, 0.16, 0.18), yellow = SIMD3<Float>(0.98, 0.76, 0.10), orange = SIMD3<Float>(0.97, 0.48, 0.08), steel = SIMD3<Float>(0.45, 0.50, 0.58)

    private mutating func put(_ kind: Kind, _ p: Place, _ way: Place) {
        let root = Place(p.x, ground.height(p.x, p.z), p.z), up = ground.up(p.x, p.z)
        let along = normalize(way - up * dot(way, up)), right = cross(along, up)
        var all: [(place: Place, up: Place, tint: SIMD3<Float>)] = []
        // One corner: meters along, to the right and up from the snow.
        func at(_ x: Double, _ y: Double, _ z: Double) -> Place { root + along * x + right * y + up * z }
        func face(_ a: Place, _ b: Place, _ c: Place, _ d: Place, _ tint: SIMD3<Float>) {
            var n: Place = cross(b - a, c - a)
            if length(n) < 1e-6 { n = cross(c - a, d - a) }
            guard length(n) > 1e-6 else { return }
            n = normalize(n)
            let middle: Place = (a + b + c + d) / 4
            if dot(n, middle - root - up * 0.4) < 0 { n = -n }
            for p in [a, b, c, a, c, d] { all.append((p, n, tint)) }
        }
        /// A shape as wide everywhere, from its outline seen from the side.
        func solid(_ outline: [(Double, Double)], _ half: Double, _ top: SIMD3<Float>, _ side: SIMD3<Float>) {
            for (a, b) in zip(outline, outline.dropFirst()) {
                face(at(a.0, -half, a.1), at(b.0, -half, b.1), at(b.0, half, b.1), at(a.0, half, a.1), top)
                for y in [-half, half] { face(at(a.0, y, -0.6), at(b.0, y, -0.6), at(b.0, y, b.1), at(a.0, y, a.1), side) }
            }
        }
        func bar(_ x0: Double, _ x1: Double, _ half: Double, _ low: Double, _ high: Double, _ top: SIMD3<Float>, _ side: SIMD3<Float>) {
            face(at(x0, -half, high), at(x1, -half, high), at(x1, half, high), at(x0, half, high), top)
            for y in [-half, half] { face(at(x0, y, low), at(x1, y, low), at(x1, y, high), at(x0, y, high), side) }
            for x in [x0, x1] { face(at(x, -half, low), at(x, half, low), at(x, half, high), at(x, -half, high), side) }
        }
        switch kind {
        case .jump:
            solid([(-13, 0), (-9, 0.5), (-5, 1.6), (-2, 3.2), (-0.4, 4.4), (0, 4.4), (0.3, 0)], 4.5, Self.snow, Self.ice)
            solid([(-1.3, 3.95), (-0.35, 4.62), (0.05, 4.62)], 4.55, Self.paint, Self.paint)
            solid([(7, 0), (9, 2.6), (12, 2.8), (17, 1.5), (23, 0)], 5.5, Self.snow, Self.ice)
        case .rail:
            bar(-7, 7, 0.45, 1.3, 1.9, Self.red, Self.red)
            for x in [-5.5, 0, 5.5] { bar(x - 0.3, x + 0.3, 0.3, -0.5, 1.3, Self.steel, Self.steel) }
        case .box:
            bar(-6.5, 6.5, 1.5, -0.5, 1.5, Self.snow, Self.orange)
        case .rainbow:
            for k in 0..<8 {
                let a = Double(k) / 8 * .pi, b = Double(k + 1) / 8 * .pi
                let x0 = -7.5 * cos(a), z0 = 3.4 * sin(a), x1 = -7.5 * cos(b), z1 = 3.4 * sin(b)
                face(at(x0, -0.5, z0 + 0.7), at(x1, -0.5, z1 + 0.7), at(x1, 0.5, z1 + 0.7), at(x0, 0.5, z0 + 0.7), Self.yellow)
                for y in [-0.5, 0.5] { face(at(x0, y, z0), at(x1, y, z1), at(x1, y, z1 + 0.7), at(x0, y, z0 + 0.7), Self.yellow) }
            }
        }
        let spot = ground.spot(root)
        for (place, normal, tint) in all {
            places.append(SIMD3<Float>(place))
            ups.append(SIMD3<Float>(normal))
            tints.append(tint)
            spots.append(spot)
            roots.append(SIMD2(Float(root.x), Float(root.z)))
            depths.append(SIMD2(Float(root.y), 0))
        }
    }
}
