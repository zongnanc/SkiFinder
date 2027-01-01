import UIKit
import MapKit

/// The runs, lifts and height lines as a picture that ink seems to draw on the snow, or that is wiped off it, in patches here and there.
/// MapKit can't show part of its own lines, so this lies over the map while that happens, below the names and avatars.
final class MapInk: NSObject, MKAnnotation {
    /// Lines drawn alike.
    struct Lines: @unchecked Sendable {
        let pieces: [[MKMapPoint]]
        let color: UIColor
        let width: CGFloat
        var dash: [CGFloat] = []
        var fill: UIColor?
        /// For elevation lines, which show by rank as you zoom in.
        var rank: Int?
    }

    static let duration = 5.2

    let coordinate: CLLocationCoordinate2D
    let isWiping: Bool
    /// Bigger than the map on screen, so its edge doesn't show when you drag.
    fileprivate let size: CGSize
    fileprivate let image: CGImage
    private let spread: InkSpread
    private let middle: MKMapPoint
    /// From map points around the middle to points on screen.
    fileprivate let turn: CGAffineTransform

    private init(middle: MKMapPoint, turn: CGAffineTransform, size: CGSize, image: CGImage, spread: InkSpread, isWiping: Bool) {
        self.middle = middle
        self.turn = turn
        self.size = size
        self.image = image
        self.spread = spread
        self.isWiping = isWiping
        coordinate = middle.coordinate
    }

    /// Paints the lines for the way the map is turned and zoomed now. Nil when it's tilted too much, or not on screen.
    @MainActor
    static func make(_ lines: [Lines], on map: MKMapView, isWiping: Bool) async -> MapInk? {
        let middle = MKMapPoint(map.convert(CGPoint(x: map.bounds.midX, y: map.bounds.midY), toCoordinateFrom: map))
        guard map.bounds.width > 50, map.camera.pitch < 5, let turn = turn(of: map, around: middle) else { return nil }
        let size = CGSize(width: map.bounds.width + 80, height: map.bounds.height + 80)
        let lowest = ContourRenderer.lowestRank(metersPerPoint: MKMetersPerMapPointAtLatitude(middle.coordinate.latitude) / hypot(turn.a, turn.b))
        let (image, spread) = await Task.detached(priority: .userInitiated) {
            (paint(lines.filter { $0.rank ?? 9 >= lowest }, middle, turn, size), 
             InkSpread(size, over: lines.filter { $0.rank == nil }.flatMap(\.pieces).joined().map { place($0, middle, turn, size) }))
        }.value
        guard let image else { return nil }
        return MapInk(middle: middle, turn: turn, size: size, image: image, spread: spread, isWiping: isWiping)
    }

    /// How strongly something at `c` shows, from 0 to 1, when the drawing or wiping is at `progress`.
    func strength(at c: CLLocationCoordinate2D, _ progress: Double) -> Double {
        let ink = InkSpread.strength(spread.time(at: Self.place(MKMapPoint(c), middle, turn, size)), progress)
        return isWiping ? 1 - ink : ink
    }

    fileprivate func mask(_ progress: Double) -> CGImage? { spread.mask(progress, isWiping: isWiping) }

    @MainActor
    fileprivate static func turn(of map: MKMapView, around middle: MKMapPoint) -> CGAffineTransform? {
        guard map.visibleMapRect.width > 0 else { return nil }
        // About 100 points on screen.
        let far = map.visibleMapRect.width / map.bounds.width * 100
        func screen(_ x: Double, _ y: Double) -> CGPoint { map.convert(MKMapPoint(x: middle.x + x, y: middle.y + y).coordinate, toPointTo: map) }
        let o = screen(0, 0), right = screen(far, 0), down = screen(0, far)
        let turn = CGAffineTransform(a: (right.x - o.x) / far, b: (right.y - o.y) / far, c: (down.x - o.x) / far, d: (down.y - o.y) / far, tx: 0, ty: 0)
        return abs(turn.a * turn.d - turn.b * turn.c) > 0 ? turn : nil
    }

    private static func place(_ p: MKMapPoint, _ middle: MKMapPoint, _ turn: CGAffineTransform, _ size: CGSize) -> CGPoint {
        let q = CGPoint(x: p.x - middle.x, y: p.y - middle.y).applying(turn)
        return CGPoint(x: q.x + size.width / 2, y: q.y + size.height / 2)
    }

    private static func paint(_ lines: [Lines], _ middle: MKMapPoint, _ turn: CGAffineTransform, _ size: CGSize) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let c = context.cgContext
            c.setLineCap(.round)
            c.setLineJoin(.round)
            for ink in lines {
                let path = CGMutablePath()
                for piece in ink.pieces { path.addLines(between: piece.map { place($0, middle, turn, size) }) }
                if let fill = ink.fill {
                    c.addPath(path)
                    c.setFillColor(fill.cgColor)
                    c.fillPath()
                }
                c.addPath(path)
                c.setStrokeColor(ink.color.cgColor)
                c.setLineWidth(ink.width)
                c.setLineCap(ink.dash.isEmpty ? .round : .butt)
                c.setLineDash(phase: 0, lengths: ink.dash)
                c.strokePath()
            }
        }.cgImage
    }
}

final class MapInkView: MKAnnotationView {
    private let picture = CALayer()
    private let cover = CALayer()

    init(_ ink: MapInk) {
        super.init(annotation: ink, reuseIdentifier: nil)
        displayPriority = .required
        collisionMode = .none
        // Below names and avatars.
        zPriority = MKAnnotationViewZPriority(rawValue: 10)
        isEnabled = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        bounds = CGRect(origin: .zero, size: ink.size)
        picture.frame = bounds
        picture.contents = ink.image
        picture.contentsGravity = .resize
        cover.frame = bounds
        cover.contentsGravity = .resize
        cover.magnificationFilter = .linear
        picture.mask = cover
        layer.addSublayer(picture)
        show(0)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ progress: Double) {
        guard let ink = annotation as? MapInk else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.contents = ink.mask(progress)
        CATransaction.commit()
    }

    /// Keeps the picture on the mountain when you zoom or turn the map meanwhile.
    func adjust(to map: MKMapView) {
        guard let ink = annotation as? MapInk, let now = MapInk.turn(of: map, around: MKMapPoint(ink.coordinate)) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.setAffineTransform(ink.turn.inverted().concatenating(now))
        CATransaction.commit()
    }
}

/// When the ink gets to each part of the picture. Many parts, all over the map, begin together and slowly grow into each other with ragged edges.
struct InkSpread: Sendable {
    /// Points for each cell.
    private static let step = 5.0
    /// How long one place takes to go from nothing to full, as a part of the whole.
    private static let soft = 0.3
    /// Points between the places where it begins.
    private static let apart = 105.0

    private let columns: Int
    private let rows: Int
    /// From 0, the first, to 255, the last.
    private let times: [UInt8]

    /// `lines` are points along the runs and lifts.
    init(_ size: CGSize, over lines: [CGPoint]) {
        columns = max(2, Int(size.width / Self.step))
        rows = max(2, Int(size.height / Self.step))
        // First on runs and lifts, then in the gaps between those places.
        let area = CGRect(origin: .zero, size: size)
        let anywhere = (0..<600).map { _ in CGPoint(x: .random(in: 0...size.width), y: .random(in: 0...size.height)) }
        var starts: [(x: Double, y: Double, wait: Double, pace: Double)] = []
        for p in lines.filter(area.contains).shuffled().prefix(3_000) + anywhere {
            let x = p.x / Self.step, y = p.y / Self.step
            guard starts.allSatisfy({ hypot($0.x - x, $0.y - y) >= Self.apart / Self.step }) else { continue }
            // Not all alike, or it would look like a pattern.
            starts.append((x, y, .random(in: 0...3), .random(in: 0.75...1.3)))
        }
        let coarse = Noise(cell: 7), fine = Noise(cell: 3)
        var found = [Double](repeating: 0, count: columns * rows)
        for y in 0..<rows { for x in 0..<columns {
            var best = Double.infinity
            for s in starts { best = min(best, s.wait + hypot(Double(x) - s.x, Double(y) - s.y) / s.pace) }
            found[y * columns + x] = best + coarse.at(Double(x), Double(y)) * 8 + fine.at(Double(x), Double(y)) * 4
        } }
        // The same share of the map in every moment, from the first to the last.
        var times = [UInt8](repeating: 0, count: found.count)
        for (i, cell) in found.indices.sorted(by: { found[$0] < found[$1] }).enumerated() { times[cell] = UInt8(i * 255 / max(1, found.count - 1)) }
        self.times = times
    }

    static func strength(_ time: Double, _ progress: Double) -> Double {
        let t = max(0, min(1, (progress * (1 + soft) - time) / soft))
        return t * t * (3 - 2 * t)
    }

    /// For shading with it in 3D.
    var picture: (bytes: [UInt8], columns: Int, rows: Int) { (times, columns, rows) }

    func time(at p: CGPoint) -> Double {
        let x = max(0, min(columns - 1, Int(p.x / Self.step))), y = max(0, min(rows - 1, Int(p.y / Self.step)))
        return Double(times[y * columns + x]) / 255
    }

    func mask(_ progress: Double, isWiping: Bool) -> CGImage? {
        let shades = (0...255).map { time -> UInt32 in
            let ink = Self.strength(Double(time) / 255, progress)
            return UInt32((isWiping ? 1 - ink : ink) * 255) * 0x01010101
        }
        let pixels = times.map { shades[Int($0)] }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Soft random bumps between 0 and 1.
    private struct Noise {
        let cell: Double
        private let values = (0..<1024).map { _ in Double.random(in: 0...1) }

        init(cell: Double) { self.cell = cell }

        func at(_ x: Double, _ y: Double) -> Double {
            let u = x / cell, v = y / cell, i = Int(u), j = Int(v)
            let s = u - Double(i), t = v - Double(j), a = s * s * (3 - 2 * s), b = t * t * (3 - 2 * t)
            func value(_ i: Int, _ j: Int) -> Double { values[(i * 73 + j * 179) & 1023] }
            return (value(i, j) * (1 - a) + value(i + 1, j) * a) * (1 - b) + (value(i, j + 1) * (1 - a) + value(i + 1, j + 1) * a) * b
        }
    }
}
