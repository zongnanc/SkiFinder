import SceneKit
import simd

/// Magic carpets: a flat belt lying on the snow that slowly slides up the hill, with a low rail on each side.
struct Carpets: @unchecked Sendable {
    private var places: [SIMD3<Float>] = [], rights: [SIMD3<Float>] = []
    /// The place on the map, how far across and how high, how far along and which part it is, and which way is up.
    private var spots: [SIMD2<Float>] = [], shapes: [SIMD2<Float>] = [], parts: [SIMD2<Float>] = [], ups: [SIMD2<Float>] = []
    private var corners: [UInt32] = []

    var geometry: SCNGeometry? {
        guard !corners.isEmpty else { return nil }
        return SCNGeometry(sources: [.init(places, .vertex), .init(rights, .normal), .init(spots, .texcoord), .init(shapes, .texcoord), .init(parts, .texcoord), .init(ups, .texcoord)],
                           elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
    }

    private enum Part: Float { case belt, rail, side }

    init(_ paths: [Mountain.Path], _ ground: Ground) {
        // From one side to the other, in halves of the belt, and up from the line, which is a little above the snow.
        let strips: [(Part, (Double, Double), (Double, Double))] = [
            (.side, (-1.08, -0.4), (-1.08, -0.04)), (.rail, (-1.08, -0.04), (-1, -0.04)), (.side, (-1, -0.04), (-1, -0.1)),
            (.belt, (-1, -0.1), (1, -0.1)),
            (.side, (1, -0.1), (1, -0.04)), (.rail, (1, -0.04), (1.08, -0.04)), (.side, (1.08, -0.04), (1.08, -0.4)),
        ]
        for path in paths where path.feature.isCarpet && path.line.count > 1 {
            // Up is where the mountain is higher.
            var line = path.line.first!.y <= path.line.last!.y ? path.line : path.line.reversed()
            guard distance(line.first!, line.last!) > 1 else { continue }
            // At both ends the belt turns down into the snow.
            line.insert(line[0] - normalize(line[1] - line[0]) * 1.8, at: 0)
            line.append(line[line.count - 1] + normalize(line[line.count - 1] - line[line.count - 2]) * 1.8)
            var along = 0.0
            let crossings = line.indices.map { i -> (place: Place, right: Place, up: Place, along: Double, drop: Double) in
                if i > 0 { along += distance(line[i - 1], line[i]) }
                let ahead = normalize(line[min(i + 1, line.count - 1)] - line[max(i - 1, 0)])
                var right = cross(ahead, ground.up(line[i].x, line[i].z))
                right = length(right) > 0.01 ? normalize(right) : Place(1, 0, 0)
                return (line[i], right, normalize(cross(right, ahead)), along, i == 0 || i == line.count - 1 ? 0.25 : 0)
            }
            for (part, a, b) in strips {
                let first = UInt32(places.count)
                for (i, c) in crossings.enumerated() {
                    for (across, high) in [a, b] {
                        places.append(SIMD3<Float>(c.place))
                        rights.append(SIMD3<Float>(c.right))
                        spots.append(ground.spot(c.place))
                        shapes.append(SIMD2(Float(across), Float(high - c.drop)))
                        parts.append(SIMD2(Float(c.along), part.rawValue))
                        ups.append(SIMD2(Float(c.up.x), Float(c.up.z)))
                    }
                    if i > 0 {
                        let n = first + UInt32(i) * 2
                        corners += [n - 2, n - 1, n, n, n - 1, n + 1]
                    }
                }
            }
        }
    }
}
