import SceneKit
import UIKit
import simd

/// A skier on the 3D map: the same round avatar as on the flat map, with hands, poles, skis or a snowboard in 3D around it.
/// It stands on the snow exactly where they are, and on a lift it hangs from the line there. It's as big on screen from near and far,
/// and zoomed out only the circle is left.
///
/// Everything is measured in the units of `SkierMarkerView`, in which the circle is 40 across. Skis and boards point to -z, and y is up.
@MainActor
final class SkierModel {
    let node = SCNNode()

    private enum Pose { case skiing, boarding, onPole, onBoard, skisUp, boardUp }

    /// Points on screen for one unit.
    private static let scale = SkierMarkerView.scale
    private static let steel = SIMD3<Float>(0.27, 0.31, 0.38)

    private let face = SCNNode(geometry: SCNPlane(width: 48, height: 48)), arrow = SCNNode()
    /// Leans as if seen from a bit above, and in it everything that sways. Those two hold what turns with the skis, and what stays left and right.
    private let stage = SCNNode(), sway = SCNNode(), feet = SCNNode(), upper = SCNNode()
    private let shadow = SCNNode(geometry: SCNPlane(width: 62, height: 62))
    private var arms: [SCNNode] = []
    private let paint = SkierModel.material(), edge = SkierModel.material(isEdge: true)

    private var pose: Pose?
    private var look: SkierLook?
    private var isMe = false
    /// From 0 to 1 while hands and skis come out from behind the circle.
    private var grown = 0.0
    /// The middle of the circle, above where they are.
    private var head = 0.0
    private var course: Double?
    private var slope = 0.0
    private var turn = 0.0, lean = 0.0

    init() {
        node.addChildNode(stage)
        for part in [shadow, sway] { stage.addChildNode(part) }
        for part in [feet, upper] { sway.addChildNode(part) }
        for part in [arrow, face] { node.addChildNode(part) }
        let blob = SCNMaterial()
        blob.lightingModel = .constant
        blob.diffuse.contents = Self.blob
        blob.writesToDepthBuffer = false
        shadow.geometry?.materials = [blob]
        shadow.eulerAngles.x = -.pi / 2
        let picture = SCNMaterial()
        picture.lightingModel = .constant
        picture.diffuse.mipFilter = .linear
        picture.writesToDepthBuffer = false
        // Nothing covers the circle.
        picture.readsFromDepthBuffer = false
        face.geometry?.materials = [picture]
        var tip = Toy()
        tip.sweep([-5.6, -5.4, -4.6, 7.6, 8.4].map { SIMD3(0, $0, 0) }, [0.5, 4.8, 5.2, 0.8, 0.1], [0.3, 2.6, 2.8, 0.8, 0.1], up: SIMD3(0, 0, 1), SIMD3(0.05, 0.56, 1))
        arrow.addChildNode(shape(tip))
    }

    // MARK: Every frame

    /// Puts them where `lens` sees `place`, in front of the mountain and trees. Lower ranks are closer. Returns the middle of the circle on screen.
    func put(_ place: Place, _ shape: SkierMarkerView, _ lens: Lens, _ eye: Eye, near: Double, rank: Int, slope goal: Double, passed: TimeInterval) -> CGPoint? {
        guard let now = shape.latest, let spot = lens.screen(place) else { node.isHidden = true; return nil }
        node.isHidden = false
        node.opacity = shape.alpha
        wear(now, passed)
        let way = now.turn + eye.heading, was = course ?? way, soft = passed > 0 ? 1 - exp(-passed / 0.22) : 1
        course = was + (way - was).remainder(dividingBy: 360) * soft
        slope += (max(-32, min(32, goal)) - slope) * soft
        turn = (course! - eye.heading) * .pi / 180
        // From straight above there'd be nothing to see but the circle.
        lean = max(8, min(33, 90 - eye.tilt)) * .pi / 180

        // Along the line of sight to just in front of the camera, where nothing else is, and smaller to make up for it.
        let far = dot(place - lens.position, lens.forward), here = near * (1.5 + 0.05 * Double(rank))
        node.simdTransform = lens.transform
        node.simdPosition = SIMD3<Float>(lens.position + (place - lens.position) * (here / far))
        node.simdScale = SIMD3(repeating: Float(Self.scale * here / lens.focal))
        for (order, part) in [(0, shadow), (1, feet), (1, upper), (1, arrow), (2, face)] { Self.sort(part, 20 + 5 * (40 - min(rank, 40)) + order) }
        if pose == .skisUp || pose == .boardUp { Self.sort(feet, 23 + 5 * (40 - min(rank, 40))) }

        arrow.isHidden = !(now.isMe && now.moving && now.activity == .riding) || now.isFar
        let middle = act()
        return CGPoint(x: spot.x + Double(middle.x) * Self.scale, y: spot.y - Double(middle.y) * Self.scale)
    }

    /// True if they move their hands or body. On a lift they hang still, but the lift moves.
    var isActing: Bool { pose != nil && !node.isHidden && node.opacity > 0.02 }

    /// Moves the arms and body on. Returns the middle of the circle.
    @discardableResult
    func act() -> SIMD3<Float> {
        let isStill = UIAccessibility.isReduceMotionEnabled || ProcessInfo.processInfo.isLowPowerModeEnabled
        /// Back and forth.
        func wave(_ degrees: Double, every seconds: Double, _ offset: Double = 0) -> Double {
            isStill ? 0 : sin((CACurrentMediaTime() / seconds + offset) * 2 * .pi) * degrees * .pi / 180
        }
        func q(_ angle: Double, _ x: Double, _ y: Double, _ z: Double) -> simd_quatf { simd_quatf(angle: Float(angle), axis: SIMD3<Float>(Float(x), Float(y), Float(z))) }
        // Hands stay to the left and right of the circle, so you always see both.
        let side = 0.55 * sin(turn), across = (x: sin(turn), z: -cos(turn))
        var swaying = q(0, 0, 1, 0), steps = q(-turn, 0, 1, 0) * q(slope * .pi / 180, 1, 0, 0), facing = q(-side, 0, 1, 0)
        switch pose {
        case .skiing:
            swaying = q(wave(5, every: 1.1), across.x, 0, across.z)
            for (i, arm) in arms.enumerated() { arm.simdOrientation = q(wave(26, every: 0.75, Double(i) / 2), 1, 0, 0) * q(wave(7, every: 0.75, Double(i) / 2), 0, 0, 1) }
        case .boarding:
            // From edge to edge.
            let edge = wave(15, every: 1.7)
            swaying = q(edge, across.x, 0, across.z) * q(edge * 0.35, 0, 0, 1)
            steps = steps * q(edge * 0.6, 0, 0, -1)
            for (i, arm) in arms.enumerated() { arm.simdOrientation = q(wave(16, every: 0.85, Double(i) / 2), 0, 0, 1) * q(wave(14, every: 1.7, Double(i) / 2), 0, 1, 0) }
        case .onPole, .onBoard:
            // Straight down from the line, with the board square to you.
            facing = q(0, 0, 1, 0)
        case .skisUp, .boardUp:
            // Wiggles to get out of the snow, which stays where it is.
            swaying = q(0, 0, 1, 0)
            steps = swaying
            facing = q(wave(8, every: 0.9), 0, 0, 1) * q(-0.5 + wave(16, every: 1.8), 0, 1, 0)
        case nil: break
        }
        stage.simdOrientation = q(lean, 1, 0, 0)
        sway.simdOrientation = swaying
        feet.simdOrientation = steps
        upper.simdOrientation = facing
        stage.simdScale = SIMD3(repeating: Float(max(0.01, grown)))
        let isFallen = pose == .skisUp || pose == .boardUp
        let body = q(lean, 1, 0, 0) * swaying * (isFallen ? facing : q(0, 0, 1, 0)), up = body.act(SIMD3(0, 1, 0))
        let middle = up * Float(head)
        face.simdPosition = middle
        face.simdOrientation = q(Double(atan2(-up.x, up.y)) + (isFallen ? .pi : 0), 0, 0, 1)
        if !arrow.isHidden {
            // Around the circle, and around the skis where they're in the way.
            let x = sin(turn), y = cos(turn) * sin(lean), long = hypot(x, y), way = SIMD3<Float>(Float(x / long), Float(y / long), 0)
            arrow.simdPosition = middle + way * (30 + 17 * max(0, -way.y))
            arrow.simdOrientation = q(atan2(-x, y), 0, 0, 1)
        }
        return middle
    }

    // MARK: Getting dressed

    private func wear(_ now: SkierMarkerView.Latest, _ passed: TimeInterval) {
        let goal: Pose? = switch (now.isFar ? nil : now.activity, now.look.sport) {
        case (.riding, .ski): .skiing
        case (.riding, .snowboard): .boarding
        case (.lift, .ski): .onPole
        case (.lift, .snowboard): .onBoard
        case (.stopped, .ski): .skisUp
        case (.stopped, .snowboard): .boardUp
        case (nil, _): nil
        }
        if look != now.look || isMe != now.isMe {
            look = now.look
            isMe = now.isMe
            face.geometry?.firstMaterial?.diffuse.contents = SkierMarkerView.face(now.look, isMe: now.isMe, pixelsPerUnit: 5)
            if let pose { build(pose, now.look.color) }
        }
        let isQuick = passed <= 0 || UIAccessibility.isReduceMotionEnabled
        if let goal, goal != pose {
            pose = goal
            build(goal, now.look.color)
            grown = min(grown, 0.3)
        }
        // Skis go back behind the circle before they're gone.
        grown = isQuick ? (goal == nil ? 0 : 1) : max(0, min(1, grown + (goal == nil ? -passed : passed) / 0.25))
        if goal == nil, grown <= 0, pose != nil { pose = nil; clear() }
        let height: Double = switch goal {
        case .skiing: 28
        case .boarding: 31
        case .onPole: -51
        case .onBoard: -33
        case .skisUp, .boardUp: 19
        case nil: 0
        }
        head = isQuick ? height : head + (height - head) * (1 - exp(-passed / 0.09))
        shadow.isHidden = pose == nil || pose == .onPole || pose == .onBoard
    }

    private func clear() {
        for part in [feet, upper] { part.childNodes.forEach { $0.removeFromParentNode() } }
        arms = []
    }

    private func build(_ pose: Pose, _ color: UIColor) {
        clear()
        var (r, g, b) = (CGFloat(0), CGFloat(0), CGFloat(0))
        color.getRed(&r, green: &g, blue: &b, alpha: nil)
        let tint = SIMD3<Float>(Float(r), Float(g), Float(b)), steel = Self.steel
        var below = Toy(), above = Toy()
        switch pose {
        case .skiing:
            for x: Float in [-6.5, 6.5] {
                below.ski(x, tint)
                below.rod(SIMD3(x, 2, 1), SIMD3(x, 9, 1), 2.9, steel)
            }
            for side: Float in [-1, 1] {
                var arm = Toy()
                // From the shoulder: the sleeve, a mitten, and the pole with its basket.
                arm.rod(SIMD3(0, 0, 0), SIMD3(side * 11, -3, 0), 2.7, tint)
                arm.rod(SIMD3(side * 10.5, 5.5, 0), SIMD3(side * 17, -27, 0), 1.25, steel)
                arm.ball(SIMD3(side * 16.3, -23.5, 0), SIMD3(3.6, 0.8, 3.6), steel)
                arm.mitten(SIMD3(side * 12, -2.5, 0), tint)
                hang(arm, at: SIMD3(side * 16.5, 26, 0))
            }
        case .boarding:
            below.board(half: 23, wide: 5.6, curl: 3.5, tint)
            for z: Float in [-8, 8] {
                below.ball(SIMD3(0, 1.9, z), SIMD3(4.4, 1.2, 3.2), steel)
                below.rod(SIMD3(0, 2, z), SIMD3(0, 11, z * 0.75), 2.9, steel)
            }
            for side: Float in [-1, 1] {
                var arm = Toy()
                arm.rod(SIMD3(0, 0, 0), SIMD3(side * 11, 5.5, 0), 2.7, tint)
                arm.mitten(SIMD3(side * 12.5, 6.5, 0), tint)
                hang(arm, at: SIMD3(side * 16.5, 31, 0))
            }
        case .onPole:
            // One straight rod, from just above the line. The basket sticks out below.
            above.rod(SIMD3(0, -82, 0), SIMD3(0, 3, 0), 1.7, steel)
            above.ball(SIMD3(0, -76.5, 0), SIMD3(5, 1, 5), steel)
            for (side, y) in [(Float(-1), Float(-27)), (1, -18)] {
                above.rod(SIMD3(side * 14, -41, 0), SIMD3(side * 1.5, y, 1), 2.7, tint)
                above.mitten(SIMD3(0, y, 1.2), tint)
            }
        case .onBoard:
            // Across the line, with a hand on each side.
            above.board(half: 33, wide: 6.6, curl: 5, tint, isAcross: true)
            for side: Float in [-1, 1] {
                above.rod(SIMD3(side * 14, -23, 0), SIMD3(side * 16, -2, 1), 2.7, tint)
                above.mitten(SIMD3(side * 16, 0.5, 2), tint)
                above.ball(SIMD3(side * 8, 1.9, 0), SIMD3(3, 1.1, 4.4), steel)
            }
        case .skisUp:
            above.crossedSkis(tint, steel)
            below.snow()
        case .boardUp:
            above.board(half: 22, wide: 5.6, curl: -3.5, tint, isAcross: true, at: 45)
            for x: Float in [-8, 8] {
                above.ball(SIMD3(x, 43, 0), SIMD3(3.2, 1.2, 4.4), steel)
                above.rod(SIMD3(x, 43, 0), SIMD3(x * 0.85, 36, 0), 2.9, steel)
            }
            below.snow()
        }
        feet.addChildNode(shape(below))
        upper.addChildNode(shape(above))
    }

    private func hang(_ arm: Toy, at shoulder: SIMD3<Float>) {
        let node = shape(arm)
        node.simdPosition = shoulder
        upper.addChildNode(node)
        arms.append(node)
    }

    /// With a white edge around it, so it's readable on trees and runs.
    private func shape(_ toy: Toy) -> SCNNode {
        let node = SCNNode(geometry: toy.geometry())
        node.geometry?.materials = [paint]
        let around = SCNNode(geometry: toy.geometry(thicker: 1.05))
        around.geometry?.materials = [edge]
        node.addChildNode(around)
        return node
    }

    private static func sort(_ node: SCNNode, _ order: Int) {
        guard node.renderingOrder != order || node.childNodes.first.map({ $0.renderingOrder != order }) == true else { return }
        node.renderingOrder = order
        for child in node.childNodes { sort(child, order) }
    }

    private static func material(isEdge: Bool = false) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        // The edge is a slightly thicker copy, of which only the far side shows.
        material.cullMode = isEdge ? .front : .back
        material.shaderModifiers = [.geometry: place, .fragment: isEdge ? edgeLook : toyLook]
        return material
    }

    /// Light comes from the left and above, as on the mountain in the usual view.
    private static let place = """
    #pragma varyings
    float3 tint;
    float3 up;
    #pragma body
    out.tint = _geometry.color.rgb;
    out.up = (scn_node.normalTransform * float4(_geometry.normal, 0.0)).xyz;
    """
    private static let toyLook = """
    #pragma body
    float3 n = normalize(in.up);
    float3 c = in.tint * (0.62 + 0.48 * clamp(dot(n, float3(-0.45, 0.76, 0.47)), 0.0, 1.0));
    c += 0.45 * pow(clamp(dot(n, float3(-0.35, 0.62, 0.70)), 0.0, 1.0), 26.0);
    _output.color = float4(pow(clamp(c, 0.0, 1.0), float3(2.2)), 1.0);
    """
    private static let edgeLook = """
    #pragma body
    _output.color = float4(1.0);
    """

    private static let blob: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { c in
        let shades = [0.34, 0.24, 0.0].map { UIColor(red: 0.08, green: 0.16, blue: 0.32, alpha: $0).cgColor }
        guard let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: shades as CFArray, locations: [0, 0.45, 1]) else { return }
        c.cgContext.drawRadialGradient(fade, startCenter: CGPoint(x: 32, y: 32), startRadius: 0, endCenter: CGPoint(x: 32, y: 32), endRadius: 32, options: [])
    }
}

/// Smooth, rounded shapes, like a toy.
private struct Toy {
    private var places: [SIMD3<Float>] = [], ups: [SIMD3<Float>] = [], tints: [SIMD3<Float>] = []
    private var corners: [UInt32] = []

    /// The same shape, or a slightly thicker one.
    func geometry(thicker: Float = 0) -> SCNGeometry? {
        guard !corners.isEmpty else { return nil }
        return SCNGeometry(sources: [.init(zip(places, ups).map { $0 + $1 * thicker }, .vertex), .init(ups, .normal), .init(tints, .color)],
                           elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
    }

    /// Rings around a line, as wide and as high as given at each of its points.
    mutating func sweep(_ line: [SIMD3<Float>], _ wide: [Float], _ high: [Float], up: SIMD3<Float>, _ tint: SIMD3<Float>, base: SIMD3<Float>? = nil, corner: Float = 1) {
        let sides = 14, first = UInt32(places.count)
        for i in line.indices {
            let a = line[max(0, i - 1)], b = line[min(line.count - 1, i + 1)], way = normalize(b - a), long = max(length(b - a), 0.01)
            let side = normalize(cross(way, up)), over = cross(side, way)
            let wider = (wide[min(line.count - 1, i + 1)] - wide[max(0, i - 1)]) / long
            for k in 0..<sides {
                let t = 2 * Float.pi * Float(k) / Float(sides), c = cos(t), s = sin(t)
                // Less round, for skis.
                let x = copysign(pow(abs(c), corner), c), y = copysign(pow(abs(s), corner), s)
                places.append(line[i] + side * (x * wide[i]) + over * (y * high[i]))
                let out = normalize(side * (c / max(wide[i], 0.1)) + over * (s / max(high[i], 0.1)))
                ups.append(normalize(out - way * max(-4, min(4, wider)) * (abs(c) * 0.5 + 0.5)))
                tints.append(y < -0.2 ? base ?? tint : tint)
            }
        }
        for i in 0..<UInt32(line.count - 1) { for k in 0..<UInt32(sides) {
            let n = UInt32(sides), a = first + i * n + k, b = first + i * n + (k + 1) % n
            triangle(a, b, b + n)
            triangle(a, b + n, a + n)
        } }
    }

    private mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        let (p, q, r) = (places[Int(a)], places[Int(b)], places[Int(c)])
        let isOut = dot(cross(q - p, r - p), ups[Int(a)] + ups[Int(b)] + ups[Int(c)]) >= 0
        corners += isOut ? [a, b, c] : [a, c, b]
    }

    /// As thick everywhere, with round ends.
    mutating func pipe(_ line: [SIMD3<Float>], _ r: Float, _ tint: SIMD3<Float>) {
        let start = line[0], end = line[line.count - 1]
        let a: SIMD3<Float> = normalize(start - line[1]) * r, b: SIMD3<Float> = normalize(end - line[line.count - 2]) * r
        var all: [SIMD3<Float>] = [start + a, start + a * 0.7]
        all += line
        all += [end + b * 0.7, end + b]
        let thick: [Float] = [0.05, r * 0.7] + [Float](repeating: r, count: line.count) + [r * 0.7, 0.05]
        sweep(all, thick, thick, up: abs(a.z) > 0.9 * r ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(0, 0, 1), tint)
    }

    mutating func rod(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r: Float, _ tint: SIMD3<Float>) { pipe([a, b], r, tint) }

    mutating func ball(_ middle: SIMD3<Float>, _ r: SIMD3<Float>, _ tint: SIMD3<Float>, from low: Float = -0.5) {
        let rows = 9, sides = 16, first = UInt32(places.count)
        for i in 0...rows { for k in 0..<sides {
            let a = Float.pi * (low + (0.5 - low) * Float(i) / Float(rows)), t = 2 * Float.pi * Float(k) / Float(sides)
            let out = SIMD3<Float>(cos(a) * cos(t), sin(a), cos(a) * sin(t))
            places.append(middle + out * r)
            ups.append(normalize(out / r))
            tints.append(tint)
        } }
        for i in 0..<UInt32(rows) { for k in 0..<UInt32(sides) {
            let n = UInt32(sides), a = first + i * n + k, b = first + i * n + (k + 1) % n
            triangle(a, b, b + n)
            triangle(a, b + n, a + n)
        } }
    }

    mutating func mitten(_ middle: SIMD3<Float>, _ tint: SIMD3<Float>) {
        ball(middle, SIMD3(4.6, 5, 4.6), tint)
        ball(middle + SIMD3(middle.x > 0 ? -3.4 : 3.4, 2.6, 2.4), SIMD3(1.9, 2.4, 1.9), tint)
    }

    private static let base = SIMD3<Float>(0.93, 0.95, 0.98)

    /// A ski that points ahead, with its tip up.
    mutating func ski(_ x: Float, _ tint: SIMD3<Float>) {
        let line: [(z: Float, y: Float, wide: Float)] = [(20, 0.4, 0.4), (19.3, 0.3, 2), (17, 0, 2.6), (0, 0, 2.5), (-14, 0, 2.7), (-18, 1, 2.8), (-21, 3, 2.3), (-22.8, 5, 1.2), (-23.3, 5.7, 0.2)]
        sweep(line.map { SIMD3(x, $0.y, $0.z) }, line.map(\.wide), line.map { min(1.25, $0.wide) }, up: SIMD3(0, 1, 0), tint, base: Self.base, corner: 0.6)
    }

    /// A snowboard, ahead or from left to right. With less than no `curl` it's upside down, in the same color below, because white would be lost on the snow.
    mutating func board(half: Float, wide: Float, curl: Float, _ tint: SIMD3<Float>, isAcross: Bool = false, at y: Float = 0) {
        // From the middle to the tip.
        let ends: [(t: Float, rise: Float, wide: Float)] = [(0.0, 0, 0.88), (0.62, 0, 0.96), (0.8, 0.18, 1), (0.91, 0.55, 0.82), (0.97, 0.85, 0.5), (1, 1, 0.06)]
        var line: [SIMD3<Float>] = [], wides: [Float] = [], highs: [Float] = []
        for (t, rise, part) in ends.dropFirst().reversed().map({ (-$0.t, $0.rise, $0.wide) }) + ends.map({ ($0.t, $0.rise, $0.wide) }) {
            let along = t * half, lift = y + rise * curl
            line.append(isAcross ? SIMD3<Float>(along, lift, 0) : SIMD3<Float>(0, lift, along))
            wides.append(part * wide)
            highs.append(min(1.4, part * 2))
        }
        sweep(line, wides, highs, up: SIMD3(0, curl < 0 ? -1 : 1, 0), tint, base: curl < 0 ? nil : Self.base, corner: 0.6)
    }

    /// Up in the air after a fall, still on the boots.
    mutating func crossedSkis(_ tint: SIMD3<Float>, _ steel: SIMD3<Float>) {
        for side: Float in [-1, 1] {
            let a = SIMD3<Float>(side * -18, 54, side * 2.6), b = SIMD3<Float>(side * 19, 40, side * 2.6), way = b - a
            let ends: [(t: Float, drop: Float, wide: Float)] = [(0, 0, 0.3), (0.03, 0, 2), (0.1, 0, 2.6), (0.85, 0, 2.6), (1, 0.6, 2.5), (1.09, 2, 1.6), (1.13, 3, 0.2)]
            var line: [SIMD3<Float>] = []
            for end in ends { line.append(a + way * end.t - SIMD3<Float>(0, end.drop, 0)) }
            sweep(line, ends.map(\.wide), ends.map { min(1.25, $0.wide) }, up: SIMD3<Float>(0, -1, 0), tint, corner: 0.6)
            rod(SIMD3(side * 6.5, 43.5, side * 2.6), SIMD3(side * 6, 36, side), 2.9, steel)
        }
    }

    /// The pile they're stuck in, in front of the circle.
    mutating func snow() {
        let white = SIMD3<Float>(0.90, 0.95, 1.0)
        ball(SIMD3(0, -3, 6), SIMD3(21, 8.5, 9), white, from: 0)
        ball(SIMD3(-13, -3, 8), SIMD3(10, 6, 7), white, from: 0)
        ball(SIMD3(12, -3, 9), SIMD3(11, 5, 7), white, from: 0)
    }
}
