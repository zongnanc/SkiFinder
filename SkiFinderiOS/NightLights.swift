import MapKit
import SceneKit
import SwiftUI

/// Whether the resort maps are light or dark.
/// Also the setting "Day and night", for the whole app.
enum MapLight: String, CaseIterable, Identifiable {
    case automatic, day, night

    var id: Self { self }
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .day: "Always day"
        case .night: "Always night"
        }
    }

    /// The hours on the resort's own clock when it gets dark and light.
    static let dusk = 17, dawn = 7

    static func isNight(at date: Date, in zone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let hour = calendar.component(.hour, from: date)
        return hour >= dusk || hour < dawn
    }

    func isNight(at date: Date, in zone: TimeZone) -> Bool {
        switch self {
        case .automatic: Self.isNight(at: date, in: zone)
        case .day: false
        case .night: true
        }
    }
}

/// Makes the app white by day and black at night, by the iPhone's clock, which follows where you are.
/// The resort maps go by the clock at the resort instead.
struct DayAndNight: ViewModifier {
    @AppStorage("mapLight") private var light: MapLight = .automatic
    @State private var now = Date()
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .background(WindowLook(isNight: light.isNight(at: now, in: .autoupdatingCurrent)).accessibilityHidden(true))
            .task(id: phase) {
                // Some clocks, such as Newfoundland's, are half an hour off.
                while !Task.isCancelled {
                    now = Date()
                    let rest = 1800 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1800)
                    try? await Task.sleep(for: .seconds(rest + 1))
                }
            }
            // You've landed in another time zone.
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)) { _ in now = Date() }
    }
}

/// Sets the look on the whole window. With SwiftUI's `preferredColorScheme`, a sheet that's open during the change, such as your profile, would keep the old one.
private struct WindowLook: UIViewRepresentable {
    let isNight: Bool

    final class Probe: UIView {
        var style = UIUserInterfaceStyle.unspecified { didSet { window?.overrideUserInterfaceStyle = style } }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.style = isNight ? .dark : .light
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        let style: UIUserInterfaceStyle = isNight ? .dark : .light
        if probe.style != style { probe.style = style }
    }
}

/// What light a resort has at night: warm by its lodges, and cooler where lifts start and end.
struct Lamp {
    let at: MKMapPoint
    let isWarm: Bool
    /// How far it reaches, in meters.
    let reach: Double

    static func all(on map: TrailMap) -> [Lamp] {
        var lamps: [Lamp] = []
        func add(_ p: MKMapPoint, isWarm: Bool, reach: Double, apart: Double) {
            // One is enough for places next to each other.
            guard lamps.allSatisfy({ $0.at.distance(to: p) > apart }) else { return }
            lamps.append(Lamp(at: p, isWarm: isWarm, reach: reach))
        }
        for place in map.food { add(place.points[0], isWarm: true, reach: 95, apart: 70) }
        for lift in map.features where lift.isLift && !lift.isArea && lift.points.count > 1 {
            for end in [lift.points.first!, lift.points.last!] { add(end, isWarm: false, reach: 75, apart: 90) }
        }
        return lamps
    }

    var color: UIColor { isWarm ? UIColor(red: 1, green: 0.80, blue: 0.52, alpha: 1) : UIColor(red: 0.88, green: 0.89, blue: 0.93, alpha: 1) }

    /// Brightest in the middle, with a soft edge.
    func draw(in c: CGContext, at middle: CGPoint, radius: CGFloat, strength: CGFloat) {
        let steps = stride(from: 0.0, through: 1, by: 0.125).map { CGFloat($0) }
        let colors = steps.map { color.withAlphaComponent(strength * pow(1 - $0 * $0, 2)).cgColor }
        guard let shine = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: steps) else { return }
        c.drawRadialGradient(shine, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: radius, options: [])
    }

    /// Where light falls on the ground in 3D, seen from above on black. `wider` is for the look from far away, where it would be too small to see.
    static func picture(_ lamps: [Lamp], on ground: Ground, wider: Double = 1) -> CGImage? {
        let scale = min(0.2, 2048 / max(ground.wide, ground.deep)), size = CGSize(width: (ground.wide * scale).rounded(), height: (ground.deep * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let c = context.cgContext
            c.setFillColor(UIColor.black.cgColor)
            c.fill(CGRect(origin: .zero, size: size))
            // Where two meet it isn't twice as bright.
            c.setBlendMode(.screen)
            for lamp in lamps {
                let s = ground.spot(ground.place(lamp.at))
                lamp.draw(in: c, at: CGPoint(x: Double(s.x) * size.width, y: Double(s.y) * size.height), radius: lamp.reach * wider * scale, strength: lamp.isWarm ? 0.72 : 0.58)
            }
        }.cgImage
    }
}

/// The lamps on the flat map.
final class LampOverlay: NSObject, MKOverlay {
    let lamps: [Lamp]
    let boundingMapRect: MKMapRect
    var coordinate: CLLocationCoordinate2D { MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate }

    init?(_ map: TrailMap) {
        lamps = Lamp.all(on: map)
        guard !lamps.isEmpty else { return nil }
        boundingMapRect = lamps.reduce(MKMapRect.null) { $0.union(Self.rect($1, wider: LampRenderer.widest)) }
    }

    static func rect(_ lamp: Lamp, wider: Double) -> MKMapRect {
        let reach = lamp.reach * wider * MKMapPointsPerMeterAtLatitude(lamp.at.coordinate.latitude)
        return MKMapRect(x: lamp.at.x - reach, y: lamp.at.y - reach, width: reach * 2, height: reach * 2)
    }
}

final class LampRenderer: MKOverlayRenderer {
    /// How much farther they reach on a map of the whole resort, where they'd be too small to see.
    static let widest = 2.4

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let lamps = (overlay as? LampOverlay)?.lamps else { return }
        let metersPerPoint = MKMetersPerMapPointAtLatitude(overlay.coordinate.latitude) / Double(zoomScale)
        let wider = 1 + (Self.widest - 1) * max(0, min(1, (metersPerPoint - 2) / 6))
        for lamp in lamps {
            let box = LampOverlay.rect(lamp, wider: wider)
            guard box.intersects(mapRect) else { continue }
            let r = rect(for: box)
            lamp.draw(in: context, at: CGPoint(x: r.midX, y: r.midY), radius: r.width / 2, strength: lamp.isWarm ? 0.55 : 0.42)
        }
    }
}

extension UIColor {
    /// A run's or lift's color on dark snow: a little lighter. Black stays black, and its white edge is dimmed to keep it readable.
    var atNight: UIColor {
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        getRed(&r, green: &g, blue: &b, alpha: &a)
        if min(r, g, b) > 0.95 { return UIColor(red: 0.50, green: 0.57, blue: 0.70, alpha: a) }
        guard max(r, g, b) > 0.15 else { return self }
        func lighter(_ x: CGFloat) -> CGFloat { x + (1 - x) * 0.22 }
        return UIColor(red: lighter(r), green: lighter(g), blue: lighter(b), alpha: a)
    }

    /// The same for names, which are light on a dark edge.
    var nameAtNight: UIColor {
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func lighter(_ x: CGFloat) -> CGFloat { x + (1 - x) * (max(r, g, b) > 0.15 ? 0.52 : 0.9) }
        return UIColor(red: lighter(r), green: lighter(g), blue: lighter(b), alpha: a)
    }

    static let nightEdge = UIColor(red: 0.05, green: 0.08, blue: 0.16, alpha: 1)
}

/// Stars around the 3D map. You see them when you tilt it up to the sky.
@MainActor
final class Stars {
    let node: SCNNode
    private let material = SCNMaterial()

    init() {
        var places: [SIMD3<Float>] = [], tints: [SIMD3<Float>] = []
        for _ in 0..<2200 {
            // The map is seen from above, so most of its sky is below eye level.
            let up = Double.random(in: -0.5...1), turn = Double.random(in: 0..<(2 * .pi)), flat = (1 - up * up).squareRoot()
            places.append(SIMD3(Float(cos(turn) * flat), Float(up), Float(sin(turn) * flat)))
            // A few bright ones and many faint ones.
            let low = min(1, (up + 0.5) / 0.25), bright = Float(low * (0.30 + 0.70 * pow(Double.random(in: 0...1), 2))), warm = Float.random(in: 0.85...1)
            tints.append(SIMD3(bright * warm, bright * 0.95, bright))
        }
        // One in eight is bigger.
        let all = 0..<UInt32(places.count)
        let dots = [(all.filter { $0 % 8 != 0 }, 1.3), (all.filter { $0 % 8 == 0 }, 2.1)].map { which, pixels in
            let element = SCNGeometryElement(indices: which, primitiveType: .point)
            element.pointSize = 1
            element.minimumPointScreenSpaceRadius = pixels
            element.maximumPointScreenSpaceRadius = pixels
            return element
        }
        let shape = SCNGeometry(sources: [.init(places, .vertex), .init(tints, .color)], elements: dots)
        material.lightingModel = .constant
        material.blendMode = .add
        material.writesToDepthBuffer = false
        shape.materials = [material]
        node = SCNNode(geometry: shape)
        node.renderingOrder = -1
        node.castsShadow = false
        node.isHidden = true
    }

    func show(_ night: Double, around eye: Place, far: Double) {
        node.isHidden = night < 0.02
        material.multiply.contents = UIColor(white: night, alpha: 1)
        node.simdPosition = SIMD3<Float>(eye)
        node.simdScale = SIMD3<Float>(repeating: Float(far * 0.8))
    }
}
