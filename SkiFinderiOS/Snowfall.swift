import SceneKit
import simd

/// This hour's snow, rain and wind at a resort, as far as what falls on the 3D map needs them.
struct SkyWeather: Equatable {
    /// How many of the flakes and of the raindrops fall, from 0 to 1. Sometimes it's both.
    let snow: Double, rain: Double
    /// 1 usually. Flakes are small in deep cold, and big and wet around freezing. Drops are bigger in heavy rain.
    let flake: Double, drop: Double
    /// Meters per second toward the east and the south, near the ground.
    let wind: SIMD2<Double>
    /// How much stronger than that gusts get.
    let gusts: Double

    /// Nil in a dry hour.
    init?(_ hour: ForecastHour) {
        guard hour.hasSnow || hour.hasRain else { return nil }
        // From a few flakes to thick snow at 3 cm an hour, and from a drizzle to a downpour at 10 mm an hour.
        snow = hour.hasSnow ? min(1, 0.16 + 0.84 * pow(hour.snowfallCm / 3, 0.7)) : 0
        rain = hour.hasRain ? min(1, 0.20 + 0.80 * pow(hour.rainMm / 10, 0.7)) : 0
        let warmth = max(0, min(1, (hour.tempC + 14) / 14))
        flake = 0.85 + 0.3 * warmth + 0.15 * snow
        drop = 0.85 + 0.3 * rain
        // The forecast has the wind 10 meters up. It's about 70% of that near the snow.
        let speed = hour.windKmh / 3.6 * 0.7, from = hour.windDirection * .pi / 180
        wind = SIMD2(-sin(from), cos(from)) * speed
        gusts = max(0.25, min(1.3, hour.gustKmh / max(5, hour.windKmh) - 1))
    }
}

/// Snow and rain that fall over the 3D map and drift with the wind. Four sizes of flakes and of drops each fall by the laws of motion:
/// gravity pulls them down, and the air holds them back and carries them along. The graphics chip gives every one its own place,
/// so thousands of them cost about as much as one.
///
/// Real ones would be far too small on a whole mountain. These fall around a viewer 18 meters away, and keep that look at every zoom.
@MainActor
final class Snowfall {
    let node = SCNNode()
    private let flakes = Layer(most: 16000, falls: [0.7, 0.9, 1.15, 1.45], place: Snowfall.place, look: Snowfall.look)
    private let drops = Layer(most: 16000, falls: [4.5, 5.8, 7.1, 8.4], place: Snowfall.dropPlace, look: Snowfall.dropLook)
    private var weather: SkyWeather?
    /// From 0 by day to 1. On dark snow they need no blue edge to stand out.
    var night = 0.0 {
        didSet { for layer in [flakes, drops] { layer.material.setValue(night, forKey: "night") } }
    }
    private var seconds = Double.random(in: 0..<600)

    init() {
        for layer in [flakes, drops] {
            layer.material.setValue(night, forKey: "night")
            node.addChildNode(layer.node)
        }
    }

    func set(_ new: SkyWeather?) {
        guard weather != new else { return }
        // Starts with the wind it has, not from standing still.
        if weather == nil, let new { for layer in [flakes, drops] { layer.start(in: new.wind) } }
        weather = new
    }

    /// Moves everything on. `target` is the place in the middle of the map, and `part` is how much of the mountain has grown. True while it snows or rains.
    func move(_ passed: TimeInterval, _ lens: Lens, _ eye: Eye, target: Place, part: Double) -> Bool {
        guard !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { node.isHidden = true; return false }
        node.isHidden = false
        seconds += passed
        let air = weather.map(air)
        let snows = flakes.move(passed, lens, eye, target: target, part: part, amount: weather?.snow ?? 0, size: weather?.flake, air: air)
        let rains = drops.move(passed, lens, eye, target: target, part: part, amount: weather?.rain ?? 0, size: weather?.drop, air: air)
        // Every flutter repeats after this, so the number can stay small.
        if snows { flakes.material.setValue(seconds.truncatingRemainder(dividingBy: 64) * .pi / 32, forKey: "beat") }
        return snows || rains
    }

    /// The wind right now. Gusts come and go, and it turns a little.
    private func air(_ weather: SkyWeather) -> SIMD3<Double> {
        let t = seconds
        let gust = 0.5 * sin(t * 0.37) + 0.3 * sin(t * 0.83 + 1.7) + 0.2 * sin(t * 1.9 + 4.1)
        let strength = 1 + (gust > 0 ? gust * weather.gusts : gust * 0.5), turn = 0.16 * sin(t * 0.23 + 0.9) + 0.07 * sin(t * 0.71)
        let (x, z) = (weather.wind.x * strength, weather.wind.y * strength)
        let speed = (x * x + z * z).squareRoot()
        return SIMD3(x * cos(turn) - z * sin(turn), 0.09 * speed * sin(t * 1.13 + 2.2), x * sin(turn) + z * cos(turn))
    }

    /// All the flakes, or all the drops.
    @MainActor
    private final class Layer {
        let node: SCNNode, material = SCNMaterial()

        /// Meters between you and the middle of the map, as they see it, and how wide the block of air is that they fill. It repeats.
        private static let away = 18.0, side = 27.0

        private struct Size {
            /// Meters per second in still air.
            let falls: Double
            var speed = SIMD3<Double>()
            /// How far they've come, in parts of the block.
            var way = SIMD3<Double>()
        }
        private var sizes: [Size]
        private var shown = 0.0
        private var last: Place?

        init(most: Int, falls: [Double], place: String, look: String) {
            sizes = falls.map { Size(falls: $0) }
            var seeds: [SIMD3<Float>] = [], corners: [SIMD2<Float>] = [], kinds: [SIMD2<Float>] = [], turns: [SIMD2<Float>] = [], faces: [UInt32] = []
            for i in 0..<most {
                let seed = SIMD3<Float>.random(in: 0..<1), kind = SIMD2(Float(i) / Float(most), Float(i % 4)), turn = SIMD2<Float>.random(in: 0..<1), first = UInt32(seeds.count)
                for corner in [SIMD2<Float>(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)] {
                    seeds.append(seed)
                    corners.append(corner)
                    kinds.append(kind)
                    turns.append(turn)
                }
                faces += [first, first + 1, first + 2, first, first + 2, first + 3]
            }
            let shape = SCNGeometry(sources: [.init(seeds, .vertex), .init(corners, .texcoord), .init(kinds, .texcoord), .init(turns, .texcoord)],
                                    elements: [SCNGeometryElement(indices: faces, primitiveType: .triangles)])
            material.lightingModel = .constant
            material.isDoubleSided = true
            material.blendMode = .alpha
            material.writesToDepthBuffer = false
            material.shaderModifiers = [.geometry: place, .fragment: look]
            shape.materials = [material]
            node = SCNNode(geometry: shape)
            // Its corners only have a place in the block, and the shader puts them around you.
            node.boundingBox = (SCNVector3(-1e5, -1e5, -1e5), SCNVector3(1e5, 1e5, 1e5))
            node.renderingOrder = 12
            node.castsShadow = false
            node.isHidden = true
        }

        func start(in wind: SIMD2<Double>) {
            for i in sizes.indices { sizes[i].speed = SIMD3(wind.x, -sizes[i].falls, wind.y) }
        }

        /// True while any of them fall.
        func move(_ passed: TimeInterval, _ lens: Lens, _ eye: Eye, target: Place, part: Double, amount: Double, size: Double?, air: SIMD3<Double>?) -> Bool {
            shown += (amount - shown) * (1 - exp(-passed / 0.8))
            if amount == 0, shown < 0.005 { shown = 0 }
            guard shown > 0 else { node.isHidden = true; last = nil; return false }
            node.isHidden = false
            if let air { blow(passed, air) }

            // The block is around what you see, a little in front of the middle of the map.
            let scale = eye.away / Self.away, wide = Self.side * scale
            let center = lens.position + lens.forward * (eye.away * 0.66)
            // They stay where they are in the air when you move the map. On a long flight they come along, or they'd only flicker.
            var moved = last.map { (target - $0) / wide } ?? Place()
            let far = length(moved)
            if far > 0.03 { moved *= 0.03 / far }
            last = target
            let lead = (center - target) / wide
            for i in sizes.indices {
                var way = sizes[i].way + sizes[i].speed * passed / Self.side - moved
                way -= floor(way)
                sizes[i].way = way
                var start = way - lead
                start -= floor(start)
                material.setValue(SCNVector3(start), forKey: "way\(i)")
                material.setValue(SCNVector3(sizes[i].speed * scale), forKey: "speed\(i)")
            }
            material.setValue(SCNVector3(center - Place(repeating: wide / 2)), forKey: "corner")
            material.setValue(wide, forKey: "wide")
            material.setValue(eye.away, forKey: "focus")
            material.setValue(0.5 / lens.focal, forKey: "perPoint")
            material.setValue(shown * part, forKey: "amount")
            if let size { material.setValue(size, forKey: "size") }
            return true
        }

        /// Gravity and air for each size.
        private func blow(_ passed: TimeInterval, _ air: SIMD3<Double>) {
            let gravity = 9.81
            for i in sizes.indices {
                // Air holds them back by the square of their speed through it, just enough to fall at `falls` when it's calm.
                let drag = gravity * length(sizes[i].speed - air) / (sizes[i].falls * sizes[i].falls) * passed
                sizes[i].speed = (sizes[i].speed + drag * air - SIMD3(0, gravity * passed, 0)) / (1 + drag)
            }
        }
    }

    private static let inputs = """
    #pragma arguments
    float3 way0;
    float3 way1;
    float3 way2;
    float3 way3;
    float3 speed0;
    float3 speed1;
    float3 speed2;
    float3 speed3;
    float3 corner;
    float wide;
    float focus;
    float perPoint;
    float amount;
    float size;

    """

    /// Where it is in the block, and how fast it goes.
    private static let start = """
    #pragma body
    float2 tip = _geometry.texcoords[0];
    float rank = _geometry.texcoords[1].x, kind = _geometry.texcoords[1].y;
    float3 q = fract(_geometry.position.xyz + (kind < 0.5 ? way0 : (kind < 1.5 ? way1 : (kind < 2.5 ? way2 : way3))));
    float3 speed = kind < 0.5 ? speed0 : (kind < 1.5 ? speed1 : (kind < 2.5 ? speed2 : speed3));

    """

    private static let place = inputs + """
    float beat;
    #pragma varyings
    float2 part;
    float points;
    float shows;

    """ + start + """
    float2 turn = _geometry.texcoords[2];
    // Eddies carry neighbors along together, and every flake flutters by itself.
    float3 eddy = sin(float3(q.y * 2.0 + q.z, q.z * 2.0 + q.x, q.x * 2.0 + q.y) * 6.2832 + beat * float3(7.0, 5.0, 6.0));
    float3 flutter = sin(beat * floor(float3(20.0, 26.0, 23.0) + turn.x * 14.0) + turn.yxy * 40.0);
    float3 at = q + eddy * float3(0.013, 0.006, 0.013) + flutter * float3(0.0035, 0.0015, 0.0035);
    float4 v = scn_node.modelViewTransform * float4(corner + at * wide, 1.0);
    float away = -v.z / focus;
    // Fades out before the block ends, and close to your eye.
    float3 side = abs(at - 0.5) * 2.0;
    float shows = (1.0 - smoothstep(0.86, 0.98, max(side.x, max(side.y, side.z)))) * smoothstep(0.10, 0.22, away) * clamp((amount - rank) * 40.0, 0.0, 1.0);
    float points = clamp((1.0 + 0.21 * kind) * size / max(away, 0.05), 0.8, 3.4);
    // They tumble, so their picture turns and narrows.
    float spin = beat * floor(turn.y * 24.0 - 12.0) + turn.x * 6.2832, lean = 0.62 + 0.38 * cos(beat * floor(9.0 + turn.x * 12.0) + turn.y * 40.0);
    float2 flat = float2(tip.x, tip.y * lean);
    flat = float2(flat.x * cos(spin) - flat.y * sin(spin), flat.x * sin(spin) + flat.y * cos(spin));
    // Like in a photo, fast flakes leave a short streak.
    float2 rush = (scn_node.modelViewTransform * float4(speed * 0.005, 0.0)).xy;
    v.xy += (flat * points * 1.5 * max(-v.z, 0.0) * perPoint + rush * sign(dot(flat, rush)) * 0.5) * (shows > 0.0 ? 1.0 : 0.0);
    _geometry.position = scn_node.inverseModelViewTransform * v;
    out.part = tip * 1.5;
    out.points = points;
    out.shows = shows;
    """

    /// A white star with six arms up close and a soft dot from farther away. A faint blue edge makes it stand out from the snow behind it.
    private static let look = """
    #pragma arguments
    float night;
    #pragma transparent
    #pragma body
    float r = length(in.part), blur = max(fwidth(r), 0.02);
    float ball = 1.0 - smoothstep(0.62 - blur, 0.62 + blur, r);
    float turn = abs(fract(atan2(in.part.y, in.part.x) / 1.0472 + 0.5) - 0.5) * 1.0472;
    float2 arm = float2(cos(turn), sin(turn)) * r;
    float star = (1.0 - smoothstep(0.10, 0.10 + blur, arm.y)) * (1.0 - smoothstep(0.96 - blur, 0.96 + blur, arm.x));
    float2 twig = arm - float2(0.50, 0.0);
    star = max(star, (1.0 - smoothstep(0.08, 0.08 + blur, abs(twig.y - twig.x) * 0.7071)) * step(0.0, twig.x) * (1.0 - smoothstep(0.26, 0.26 + blur, twig.x)));
    star = max(star, 1.0 - smoothstep(0.24, 0.24 + blur, r));
    float white = mix(ball, star, smoothstep(2.8, 3.3, in.points)) * in.shows * (1.0 - 0.3 * night);
    float edge = (1.0 - smoothstep(0.45, 1.45, r)) * 0.62 * in.shows * (1.0 - 0.9 * night);
    float3 c = pow(float3(0.40, 0.53, 0.72), float3(2.2)) * edge * (1.0 - white) + float3(white);
    _output.color = float4(c, edge * (1.0 - white) + white);
    """

    /// A raindrop is a thin streak, as long as it falls in a blink, along the way it really goes.
    private static let dropPlace = inputs + """
    #pragma varyings
    float2 part;
    float shows;

    """ + start + """
    float4 v = scn_node.modelViewTransform * float4(corner + q * wide, 1.0);
    float away = -v.z / focus;
    float3 side = abs(q - 0.5) * 2.0;
    float shows = (1.0 - smoothstep(0.86, 0.98, max(side.x, max(side.y, side.z)))) * smoothstep(0.24, 0.42, away) * clamp((amount - rank) * 40.0, 0.0, 1.0);
    float3 tail = v.xyz - (scn_node.modelViewTransform * float4(speed * 0.008, 0.0)).xyz;
    // Along its streak on the screen, and across it.
    float2 along = v.xy / max(-v.z, 1e-3) - tail.xy / max(-tail.z, 1e-3);
    float far = length(along);
    along = far > 1e-6 ? along / far : float2(0.0, 1.0);
    float points = clamp((0.70 + 0.08 * kind) * size / max(away, 0.05), 0.6, 1.2);
    float3 end = tip.y > 0.0 ? v.xyz : tail;
    end.xy += (float2(-along.y, along.x) * tip.x + along * tip.y * 0.5) * points * max(-end.z, 0.0) * perPoint * (shows > 0.0 ? 1.0 : 0.0);
    if (shows <= 0.0) { end = v.xyz; }
    _geometry.position = scn_node.inverseModelViewTransform * float4(end, 1.0);
    out.part = tip;
    out.shows = shows;
    """

    /// Clear in the middle, with blue edges that show on the snow, and fading toward the tail.
    private static let dropLook = """
    #pragma arguments
    float night;
    #pragma transparent
    #pragma body
    float x = abs(in.part.x), fade = smoothstep(-1.0, 0.5, in.part.y) * in.shows;
    float white = (1.0 - smoothstep(0.10, 0.55, x)) * 0.55 * fade;
    float edge = (1.0 - smoothstep(0.45, 1.0, x)) * 0.75 * fade * (1.0 - 0.4 * night);
    float3 c = pow(mix(float3(0.20, 0.42, 0.72), float3(0.45, 0.60, 0.82), night), float3(2.2)) * edge * (1.0 - white) + float3(white);
    _output.color = float4(c, edge * (1.0 - white) + white);
    """
}
