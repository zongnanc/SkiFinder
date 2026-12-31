import SwiftUI
import MapKit
#if os(macOS)
import CoreImage
#endif

#if os(macOS)
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
typealias PlatformImage = NSImage
#else
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
typealias PlatformImage = UIImage
#endif

/// Colors and wording for runs and lifts, following the local convention.
struct TrailStyle: Hashable {
    let title: String
    let color: PlatformColor

    static let lift = TrailStyle(title: "Lift", color: PlatformColor(red: 0.55, green: 0.18, blue: 0.75, alpha: 1))
    static let track = PlatformColor(red: 1, green: 0.45, blue: 0, alpha: 1)

    private static let green = PlatformColor(red: 0.13, green: 0.60, blue: 0.25, alpha: 1)
    private static let blue = PlatformColor(red: 0.08, green: 0.40, blue: 0.85, alpha: 1)
    private static let red = PlatformColor(red: 0.84, green: 0.13, blue: 0.15, alpha: 1)
    private static let black = PlatformColor(white: 0.08, alpha: 1)
    private static let gray = PlatformColor(white: 0.45, alpha: 1)
    private static let orange = PlatformColor(red: 0.85, green: 0.48, blue: 0, alpha: 1)

    init(title: String, color: PlatformColor) {
        self.title = title
        self.color = color
    }

    init(_ kind: TrailFeature.Kind, convention: String) {
        let american = convention == "north_america"
        switch kind {
        case .lift: self = .lift
        case .park: self.init(title: "Terrain park", color: Self.orange)
        case .connection: self.init(title: "Connection", color: Self.gray)
        case .run(let difficulty):
            switch difficulty {
            case nil: self.init(title: "Not rated", color: Self.gray)
            case .novice: self.init(title: american ? "Easier" : "Novice", color: Self.green)
            case .easy:
                if american { self.init(title: "Easier", color: Self.green) }
                else if convention == "japan" { self.init(title: "Beginner", color: Self.green) }
                else { self.init(title: "Easy", color: Self.blue) }
            case .intermediate: self.init(title: "Intermediate", color: american ? Self.blue : Self.red)
            case .advanced: self.init(title: american ? "Difficult" : "Advanced", color: Self.black)
            case .expert, .extreme: self.init(title: american ? "Expert" : "Expert only", color: Self.black)
            case .freeride: self.init(title: "Freeride", color: Self.orange)
            }
        }
    }

    /// The styles a map uses, easiest first, for its legend.
    static func legend(for map: TrailMap) -> [TrailStyle] {
        let order: [TrailFeature.Kind] = [.run(.novice), .run(.easy), .run(.intermediate), .run(.advanced), .run(.expert),
                                          .run(.extreme), .run(.freeride), .park, .connection, .run(nil), .lift("")]
        let used = Set(map.features.map { TrailStyle($0.kind, convention: map.convention) })
        var seen = Set<TrailStyle>()
        return order.map { TrailStyle($0, convention: map.convention) }.filter { used.contains($0) && seen.insert($0).inserted }
    }
}

extension TrailFeature {
    var title: String { name ?? (isLift ? "Unnamed lift" : "Unnamed run") }

    func subtitle(convention: String) -> String {
        if case .lift(let type) = kind {
            let names = ["chair_lift": "Chairlift", "magic_carpet": "Magic carpet", "t-bar": "T-bar", "j-bar": "J-bar",
                         "cable_car": "Tram", "platter": "Platter lift"]
            return names[type] ?? type.replacingOccurrences(of: "_", with: " ").capitalized
        }
        return TrailStyle(kind, convention: convention).title + (isGladed ? " · trees" : "")
    }
}

/// The interactive map itself: pan, zoom, rotate, tap a run. Shared by the Mac and iPhone apps.
struct TrailMapCanvas {
    let map: TrailMap
    let satellite: Bool
    /// For the heights on the elevation lines.
    var unit: DistanceUnit = .miles
    @Binding var selection: TrailFeature?
    /// Your position while the ski tracker is running, else nil.
    var position: CLLocation? = nil
    var trail: [CLLocationCoordinate2D] = []
    /// Stays zoomed in on your position. Moving the map by hand turns it off.
    @Binding var following: Bool
    /// Called when fingers have let go of the map.
    var onHandsOff: () -> Void = {}
    /// Changes when the whole resort should be shown again.
    var fitRequest = 0

    @MainActor func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    private func make(_ context: Context) -> MKMapView {
        let view = MKMapView()
        view.delegate = context.coordinator
        view.showsCompass = true
        view.showsScale = true
        view.isPitchEnabled = true
        // Snow is white in dark mode too.
        #if os(macOS)
        view.appearance = NSAppearance(named: .aqua)
        #else
        view.overrideUserInterfaceStyle = .light
        #endif
        context.coordinator.install(on: view)
        return view
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        private var parent: TrailMapCanvas
        fileprivate var current: TrailMapCanvas { parent }
        private var styles: [ObjectIdentifier: Drawing] = [:]
        private var isSatellite: Bool?
        private var snow: [MKOverlay] = []
        private var snowTask: Task<Void, Never>?

        /// Turns the aerial photo of the resort into a winter scene: no color, open ground white, trees gray.
        #if os(macOS)
        // MapKit can't blend overlays on the Mac, so there the resort gets a whitened photo on top. See SnowPhoto.
        private static func snowLayers(_ dodge: Double) -> [Drawing] { [Drawing(fill: PlatformColor(red: 0.96, green: 0.98, blue: 1, alpha: 0.8))] }
        #else
        private static func snowLayers(_ dodge: Double) -> [Drawing] { [
            Drawing(fill: PlatformColor(white: 0.5, alpha: 1), blend: .saturation),
            Drawing(fill: PlatformColor(white: dodge, alpha: 1), blend: .colorDodge),
            Drawing(fill: PlatformColor(red: 0.96, green: 0.98, blue: 1, alpha: SnowLook.veil)),
        ] }
        #endif
        private var contours: TrailContours?
        private var contourLines: ContourOverlay?
        private var contourLabels: [HeightLabel] = []
        private var contourUnit: DistanceUnit?
        /// Height labels of this rank and up are on the map.
        private var labelRank = 3
        private var contourTask: Task<Void, Never>?
        private var fitted = -1
        private var highlighted: TrailFeature?
        private var activeGestures: Set<ObjectIdentifier> = []
        /// How high the camera is while following you. Shows about 600 m of mountain from top to bottom.
        private static let closeUp = 1200.0
        private var highlight: MKOverlay?
        private var track: MKPolyline?
        private var trackCount = 0
        private var halo: MKCircle?
        private var marker: PositionMarker?

        private struct Drawing {
            var stroke: PlatformColor? = nil
            var width: CGFloat = 0
            var fill: PlatformColor? = nil
            var blend: CGBlendMode = .normal
        }

        init(_ parent: TrailMapCanvas) { self.parent = parent }

        // MARK: Setup

        func install(on view: MKMapView) {
            let map = parent.map
            let groups = Dictionary(grouping: map.features) { TrailStyle($0.kind, convention: map.convention) }
            let lines = map.features.filter { !$0.isArea }
            for (style, features) in groups {
                let areas = features.filter { $0.isArea && $0.points.count > 2 }
                if !areas.isEmpty {
                    add(MKMultiPolygon(areas.map { MKPolygon(points: $0.points, count: $0.points.count) }),
                        Drawing(stroke: style.color.withAlphaComponent(0.35), width: 1, fill: style.color.withAlphaComponent(0.1)), to: view)
                }
            }
            // A white edge keeps black runs readable on satellite maps.
            add(Self.lines(lines), Drawing(stroke: PlatformColor(white: 1, alpha: 0.9), width: 4.5), to: view)
            for (style, features) in groups where style != .lift {
                add(Self.lines(features.filter { !$0.isArea }), Drawing(stroke: style.color, width: 2.5), to: view)
            }
            add(Self.lines(lines.filter(\.isLift)), Drawing(stroke: TrailStyle.lift.color, width: 2.5), to: view)
            view.addAnnotations(labels())

            #if os(macOS)
            view.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(tapped)))
            #else
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.delegate = self
            view.addGestureRecognizer(tap)
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(moved))
            doubleTap.numberOfTapsRequired = 2
            let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(moved))
            twoFingerTap.numberOfTouchesRequired = 2
            for gesture in [UIPanGestureRecognizer(target: self, action: #selector(moved)),
                            UIPinchGestureRecognizer(target: self, action: #selector(moved)),
                            UIRotationGestureRecognizer(target: self, action: #selector(moved)), doubleTap, twoFingerTap] {
                gesture.delegate = self
                view.addGestureRecognizer(gesture)
            }
            #endif
        }

        private static func lines(_ features: [TrailFeature]) -> MKMultiPolyline {
            MKMultiPolyline(features.map { MKPolyline(points: $0.points, count: $0.points.count) })
        }

        private func add(_ overlay: MKOverlay, _ drawing: Drawing, to view: MKMapView) {
            styles[ObjectIdentifier(overlay)] = drawing
            view.addOverlay(overlay, level: .aboveRoads)
        }

        private func remove(_ overlay: MKOverlay?, from view: MKMapView) {
            guard let overlay else { return }
            view.removeOverlay(overlay)
            styles[ObjectIdentifier(overlay)] = nil
        }

        /// One label per name, on its longest piece.
        private func labels() -> [FeatureLabel] {
            func length(_ f: TrailFeature) -> Double {
                zip(f.points, f.points.dropFirst()).reduce(0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
            }
            let named = Dictionary(grouping: parent.map.features.filter { $0.name != nil }) { "\($0.isLift)\($0.name!)" }
            return named.values.compactMap { pieces in
                let lines = pieces.filter { !$0.isArea }
                guard let best = (lines.isEmpty ? pieces : lines).max(by: { length($0) < length($1) }) else { return nil }
                let half = length(best) / 2
                var run = 0.0
                for (a, b) in zip(best.points, best.points.dropFirst()) {
                    let step = hypot(a.x - b.x, a.y - b.y)
                    if run + step >= half, step > 0, !best.isArea {
                        let t = (half - run) / step
                        return FeatureLabel(best, at: MKMapPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), length: half * 2,
                                            color: TrailStyle(best.kind, convention: parent.map.convention).color)
                    }
                    run += step
                }
                guard best.isArea else { return nil }
                let n = Double(best.points.count)
                let middle = MKMapPoint(x: best.points.reduce(0) { $0 + $1.x } / n, y: best.points.reduce(0) { $0 + $1.y } / n)
                return FeatureLabel(best, at: middle, length: half, color: TrailStyle(best.kind, convention: parent.map.convention).color)
            }
        }

        // MARK: Updates

        func update(_ view: MKMapView, _ new: TrailMapCanvas) {
            parent = new
            if isSatellite != new.satellite {
                isSatellite = new.satellite
                #if os(macOS)
                // The whitened photo covers the resort. A faded road map shows until it's ready, and beyond its edges.
                let standard = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
                standard.pointOfInterestFilter = .excludingAll
                view.preferredConfiguration = new.satellite ? MKImageryMapConfiguration(elevationStyle: .flat) : standard
                #else
                view.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
                #endif
                layDownSnow(new.satellite ? nil : SnowLook.usual, on: view)
                snowTask?.cancel()
                snowTask = nil
                if !new.satellite { snowTask = Task { [weak self, weak view] in await self?.refineSnow(on: view) } }
            }
            updateContours(view)
            if fitted != new.fitRequest, view.bounds.width > 50, view.bounds.height > 50 {
                fit(view, animated: fitted >= 0)
                fitted = new.fitRequest
            }
            if highlighted?.id != new.selection?.id {
                highlighted = new.selection
                remove(highlight, from: view)
                highlight = nil
                if let f = new.selection {
                    let yellow = PlatformColor(red: 1, green: 0.85, blue: 0, alpha: 0.6)
                    let shape: MKOverlay = f.isArea ? MKPolygon(points: f.points, count: f.points.count)
                                                    : MKPolyline(points: f.points, count: f.points.count)
                    add(shape, Drawing(stroke: yellow, width: 9, fill: f.isArea ? yellow.withAlphaComponent(0.3) : nil), to: view)
                    highlight = shape
                }
            }
            updateTrack(view)
            updatePosition(view)
        }

        /// Traces the elevation lines in the background, again when the unit changes.
        private func updateContours(_ view: MKMapView) {
            if contourUnit != parent.unit {
                contourUnit = parent.unit
                contourTask?.cancel()
                guard let ground = parent.map.elevation else { return }
                let unit = parent.unit, near = parent.map.features.map(\.points)
                contourTask = Task { [weak self, weak view] in
                    let traced = await Task.detached(priority: .userInitiated) { TrailContours(ground, unit: unit, near: near) }.value
                    guard !Task.isCancelled, let self, let view else { return }
                    contours = traced
                    view.removeAnnotations(contourLabels)
                    contourLabels = traced.labels.map { HeightLabel($0, unit: unit) }
                    labelRank = 3
                    updateHeightLabels(view)
                    drawContours(view)
                }
            } else if let contourLines, contourLines.onPhoto != parent.satellite {
                drawContours(view)
            }
        }

        private func drawContours(_ view: MKMapView) {
            guard let contours else { return }
            if let contourLines { view.removeOverlay(contourLines) }
            let new = ContourOverlay(contours, onPhoto: parent.satellite)
            view.insertOverlay(new, at: snow.count, level: .aboveRoads)   // on the snow, below the runs
            contourLines = new
        }

        /// Labels show only while their line does, and those of the fine lines only up close.
        private func lowestLabelRank(_ view: MKMapView) -> Int {
            guard view.bounds.width > 0 else { return 2 }
            let start = view.convert(CGPoint(x: view.bounds.minX, y: view.bounds.midY), toCoordinateFrom: view)
            let end = view.convert(CGPoint(x: view.bounds.maxX, y: view.bounds.midY), toCoordinateFrom: view)
            let metersPerPoint = MKMapPoint(start).distance(to: MKMapPoint(end)) / view.bounds.width
            return metersPerPoint < ContourRenderer.closeUp ? 0 : metersPerPoint < ContourRenderer.farOut ? 1 : 2
        }

        /// Adds or removes height labels, so MapKit handles only the ones that can show.
        private func updateHeightLabels(_ view: MKMapView) {
            let lowest = contours == nil ? 3 : lowestLabelRank(view)
            guard lowest != labelRank else { return }
            let was = labelRank
            labelRank = lowest
            view.removeAnnotations(contourLabels.filter { $0.rank >= was && $0.rank < lowest })
            view.addAnnotations(contourLabels.filter { $0.rank >= lowest && $0.rank < was })
        }

        private func layDownSnow(_ dodge: Double?, on view: MKMapView) {
            snow.forEach { remove($0, from: view) }
            let world = MKMapRect.world
            let corners = [MKMapPoint(x: world.minX, y: world.minY), MKMapPoint(x: world.maxX, y: world.minY),
                           MKMapPoint(x: world.maxX, y: world.maxY), MKMapPoint(x: world.minX, y: world.maxY)]
            snow = (dodge.map(Self.snowLayers) ?? []).map { layer in
                let cover = MKPolygon(points: corners, count: corners.count)
                styles[ObjectIdentifier(cover)] = layer
                return cover
            }
            for (i, cover) in snow.enumerated() { view.insertOverlay(cover, at: i, level: .aboveRoads) }
        }

        /// Some resorts have dark forest and some bright rock, so the snow is adjusted to the resort's own photo.
        /// Without a connection the usual look stays.
        private func refineSnow(on view: MKMapView?) async {
            let points = parent.map.features.flatMap(\.points)
            #if os(macOS)
            guard let photo = await SnowPhoto.make(around: points), !Task.isCancelled, let view else { return }
            view.insertOverlay(photo, at: snow.count, level: .aboveRoads)
            snow.append(photo)
            #else
            guard let photo = await SnowLook.photo(around: points, margin: 1, pixels: 256)?.image, !Task.isCancelled, let view else { return }
            let dodge = SnowLook.dodge(for: photo)
            if abs(dodge - SnowLook.usual) > 0.03 { layDownSnow(dodge, on: view) }
            #endif
        }

        private func updateTrack(_ view: MKMapView) {
            guard parent.trail.count != trackCount else { return }
            trackCount = parent.trail.count
            let old = track
            track = nil
            if trackCount > 1 {
                let line = MKPolyline(coordinates: parent.trail, count: trackCount)
                add(line, Drawing(stroke: TrailStyle.track, width: 4), to: view)
                track = line
            }
            remove(old, from: view)
        }

        private func updatePosition(_ view: MKMapView) {
            guard let fix = parent.position else {
                if let marker { view.removeAnnotation(marker) }
                remove(halo, from: view)
                marker = nil
                halo = nil
                return
            }
            let height = parent.map.elevation?.height(at: MKMapPoint(fix.coordinate)).map(parent.unit.height)
            let moved = marker?.fix != fix || marker?.height != height
            marker?.height = height
            if let marker {
                if moved { marker.fix = fix; marker.coordinate = fix.coordinate }
            } else {
                let new = PositionMarker(fix)
                new.height = height
                marker = new
                view.addAnnotation(new)
            }
            if moved || halo == nil {
                remove(halo, from: view)
                halo = nil
                if fix.horizontalAccuracy > 15 {
                    let circle = MKCircle(center: fix.coordinate, radius: fix.horizontalAccuracy)
                    let blue = PlatformColor.systemBlue
                    add(circle, Drawing(stroke: blue.withAlphaComponent(0.4), width: 1, fill: blue.withAlphaComponent(0.12)), to: view)
                    halo = circle
                }
                turnMarker(view)
            }
            if parent.following, distanceFromCenter(fix.coordinate, view) > 2 || abs(view.camera.centerCoordinateDistance / Self.closeUp - 1) > 0.05 {
                follow(fix.coordinate, view)
            }
        }

        private func distanceFromCenter(_ c: CLLocationCoordinate2D, _ view: MKMapView) -> CGFloat {
            let p = view.convert(c, toPointTo: view)
            return hypot(p.x - view.bounds.midX, p.y - view.bounds.midY)
        }

        private func follow(_ c: CLLocationCoordinate2D, _ view: MKMapView) {
            let camera = view.camera.copy() as! MKMapCamera
            camera.centerCoordinate = c
            camera.centerCoordinateDistance = Self.closeUp
            view.setCamera(camera, animated: true)
        }

        /// Shows the whole resort with the top of the mountain at the top.
        private func fit(_ view: MKMapView, animated: Bool) {
            let points = parent.map.features.flatMap(\.points)
            guard !points.isEmpty else { return }
            let angle = parent.map.bearing * .pi / 180
            // Measure the resort in the turned view, then find its center on the real map.
            let turned = points.map { (x: $0.x * cos(angle) + $0.y * sin(angle), y: -$0.x * sin(angle) + $0.y * cos(angle)) }
            let xs = turned.map(\.x), ys = turned.map(\.y)
            let w = xs.max()! - xs.min()!, h = ys.max()! - ys.min()!
            let cx = xs.min()! + w / 2, cy = ys.min()! + h / 2
            let center = MKMapPoint(x: cx * cos(angle) - cy * sin(angle), y: cx * sin(angle) + cy * cos(angle))
            let rect = MKMapRect(x: center.x - w * 0.54, y: center.y - h * 0.54, width: w * 1.08, height: h * 1.08)
            let camera = view.camera.copy() as! MKMapCamera
            let fitted = view.mapRectThatFits(rect)
            camera.pitch = 0
            camera.centerCoordinate = center.coordinate
            camera.heading = parent.map.bearing
            // MapKit cameras see 30° from top to bottom.
            let visible = fitted.height * MKMetersPerMapPointAtLatitude(center.coordinate.latitude)
            camera.centerCoordinateDistance = max(800, visible / (2 * tan(15 * .pi / 180)))
            view.setCamera(camera, animated: animated)
        }

        // MARK: Touch

        @objc private func tapped(_ gesture: PlatformTap) {
            guard gesture.state == .ended, let view = gesture.view as? MKMapView else { return }
            let point = gesture.location(in: view)
            let here = view.convert(point, toCoordinateFrom: view)
            let edge = view.convert(CGPoint(x: point.x + 22, y: point.y), toCoordinateFrom: view)
            let reach = MKMapPoint(here).distance(to: MKMapPoint(edge))
            // Lines first: an area can lie under many of them.
            let line = parent.map.nearest(to: here) { !$0.isArea }
            let hit = line.flatMap { $0.meters <= reach ? $0 : nil } ?? parent.map.nearest(to: here) { $0.isArea && $0.distance(to: MKMapPoint(here)) == 0 }
            parent.selection = hit?.feature
        }

        #if !os(macOS)
        /// Any gesture that moves or zooms the map.
        @objc private func moved(_ gesture: UIGestureRecognizer) {
            switch gesture.state {
            case .began:
                activeGestures.insert(ObjectIdentifier(gesture))
                if parent.following { parent.following = false }
            case .ended, .cancelled, .failed:
                activeGestures.remove(ObjectIdentifier(gesture))
                if parent.following { parent.following = false }   // taps have no beginning
                if activeGestures.isEmpty { parent.onHandsOff() }
            default: break
            }
        }
        #endif

        // MARK: Drawing

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            #if os(macOS)
            if let photo = overlay as? SnowPhoto { return SnowPhotoRenderer(overlay: photo) }
            #endif
            if let lines = overlay as? ContourOverlay { return ContourRenderer(overlay: lines) }
            let renderer: MKOverlayPathRenderer
            switch overlay {
            case let o as MKMultiPolyline: renderer = MKMultiPolylineRenderer(multiPolyline: o)
            case let o as MKMultiPolygon: renderer = MKMultiPolygonRenderer(multiPolygon: o)
            case let o as MKPolyline: renderer = MKPolylineRenderer(polyline: o)
            case let o as MKPolygon: renderer = MKPolygonRenderer(polygon: o)
            case let o as MKCircle: renderer = MKCircleRenderer(circle: o)
            default: return MKOverlayRenderer(overlay: overlay)
            }
            let drawing = styles[ObjectIdentifier(overlay)]
            renderer.strokeColor = drawing?.stroke
            renderer.lineWidth = drawing?.width ?? 1
            renderer.fillColor = drawing?.fill
            #if !os(macOS)
            renderer.blendMode = drawing?.blend ?? .normal
            #endif
            renderer.lineJoin = .round
            renderer.lineCap = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let label = annotation as? FeatureLabel {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: "label")
                    ?? MKAnnotationView(annotation: label, reuseIdentifier: "label")
                view.annotation = label
                view.image = label.image
                // MapKit hides labels that would overlap; longer runs and lifts win.
                view.displayPriority = MKFeatureDisplayPriority(rawValue: label.priority)
                view.collisionMode = .rectangle
                view.canShowCallout = false
                view.isEnabled = false
                return view
            }
            if let label = annotation as? HeightLabel {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: "height")
                    ?? MKAnnotationView(annotation: label, reuseIdentifier: "height")
                view.annotation = label
                view.image = label.image
                // Run and lift names win.
                view.displayPriority = MKFeatureDisplayPriority(rawValue: Float(120 + 40 * label.rank))
                view.collisionMode = .rectangle
                view.canShowCallout = false
                view.isEnabled = false
                return view
            }
            if let marker = annotation as? PositionMarker {
                let view = MKAnnotationView(annotation: marker, reuseIdentifier: "me")
                view.displayPriority = .required
                view.zPriority = .max
                view.collisionMode = .none
                view.isEnabled = false
                view.image = marker.image(heading: mapView.camera.heading)
                #if !os(macOS)
                view.isAccessibilityElement = true
                view.accessibilityLabel = "Your position"
                #endif
                return view
            }
            return nil
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { turnMarker(mapView) }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            updateHeightLabels(mapView)
        }

        /// Keeps the arrow pointing the way you're moving when the map turns.
        private func turnMarker(_ view: MKMapView) {
            guard let marker, let dot = view.view(for: marker) else { return }
            dot.image = marker.image(heading: view.camera.heading)
        }
    }
}

#if os(macOS)
typealias PlatformTap = NSClickGestureRecognizer

extension TrailMapCanvas: NSViewRepresentable {
    func makeNSView(context: Context) -> MKMapView { make(context) }
    func updateNSView(_ view: MKMapView, context: Context) { schedule(view, context) }
}
#else
typealias PlatformTap = UITapGestureRecognizer

extension TrailMapCanvas: UIViewRepresentable {
    func makeUIView(context: Context) -> MKMapView { make(context) }
    func updateUIView(_ view: MKMapView, context: Context) { schedule(view, context) }
}

extension TrailMapCanvas.Coordinator: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }
}
#endif

extension TrailMapCanvas {
    /// The first update comes before the view has a size, so fitting waits for the next turn of the run loop.
    @MainActor
    private func schedule(_ view: MKMapView, _ context: Context) {
        let coordinator = context.coordinator
        coordinator.update(view, self)
        if view.bounds.width <= 50 {
            Task { @MainActor in
                for _ in 0..<40 where view.bounds.width <= 50 { try? await Task.sleep(nanoseconds: 25_000_000) }
                coordinator.refresh(view)
            }
        }
    }
}

extension TrailMapCanvas.Coordinator {
    func refresh(_ view: MKMapView) { update(view, current) }
}

/// How strongly the aerial photo is turned to snow.
private enum SnowLook {
    static let usual = 0.7
    static let veil = 0.25

    /// Makes about half of the resort's ground white, and leaves shadows and trees gray.
    static func dodge(for photo: CGImage) -> Double {
        let side = 128
        var gray = [UInt8](repeating: 0, count: side * side)
        let drawn = gray.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(photo, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return usual }
        gray.sort()
        return min(0.75, max(0.35, 1 - 0.95 * Double(gray[gray.count / 2]) / 255))
    }

    /// Apple's aerial photo of the resort, `margin` times its size.
    @MainActor
    static func photo(around points: [MKMapPoint], margin: Double, pixels: CGFloat) async -> (image: CGImage, rect: MKMapRect)? {
        let resort = points.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: $1, size: MKMapSize(width: 0, height: 0))) }
        guard !resort.isNull else { return nil }
        let side = max(resort.width, resort.height) * margin
        let rect = MKMapRect(x: resort.midX - side / 2, y: resort.midY - side / 2, width: side, height: side)
        let options = MKMapSnapshotter.Options()
        options.mapRect = rect
        options.size = CGSize(width: pixels, height: pixels)
        if #available(macOS 14, iOS 17, *) {
            options.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
        } else {
            options.mapType = .satellite
        }
        guard let shot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        #if os(macOS)
        return shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil).map { ($0, rect) }
        #else
        return shot.image.cgImage.map { ($0, rect) }
        #endif
    }
}

#if os(macOS)
/// An aerial photo of the resort, turned white. Its edges fade out.
private final class SnowPhoto: NSObject, MKOverlay {
    let image: CGImage
    let boundingMapRect: MKMapRect
    var coordinate: CLLocationCoordinate2D { MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate }

    private init(image: CGImage, rect: MKMapRect) {
        self.image = image
        boundingMapRect = rect
    }

    @MainActor
    static func make(around points: [MKMapPoint]) async -> SnowPhoto? {
        guard let (photo, rect) = await SnowLook.photo(around: points, margin: 2.2, pixels: 2048) else { return nil }
        return await Task.detached { whiten(photo).map { SnowPhoto(image: $0, rect: rect) } }.value
    }

    /// The same steps as the blend layers on the iPhone: gray, brighten, then a thin white veil.
    private static func whiten(_ photo: CGImage) -> CGImage? {
        let frame = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
        let gain = 1 / (1 - SnowLook.dodge(for: photo)), keep = 1 - SnowLook.veil
        func scaled(_ image: CIImage, by k: Double, plus: Double) -> CIImage {
            image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0), "inputBiasVector": CIVector(x: plus, y: plus, z: plus * 1.02, w: 0),
            ])
        }
        let gray = CIImage(cgImage: photo).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        let bright = scaled(gray, by: gain, plus: 0).applyingFilter("CIColorClamp")
        let snow = scaled(bright, by: keep, plus: 0.98 * SnowLook.veil)
        let fade = frame.width * 0.06
        let mask = CIImage(color: .white).cropped(to: frame.insetBy(dx: fade * 2, dy: fade * 2))
            .composited(over: CIImage(color: .black)).applyingGaussianBlur(sigma: fade).cropped(to: frame)
        let result = snow.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: frame), kCIInputMaskImageKey: mask])
        // No color management, so the numbers match what MapKit's blending does on the iPhone.
        return CIContext(options: [.workingColorSpace: NSNull()]).createCGImage(result, from: frame, format: .RGBA8, colorSpace: photo.colorSpace ?? CGColorSpaceCreateDeviceRGB())
    }
}

private final class SnowPhotoRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let photo = overlay as? SnowPhoto else { return }
        let r = rect(for: photo.boundingMapRect)
        context.clip(to: rect(for: mapRect))
        context.interpolationQuality = .high
        context.translateBy(x: r.minX, y: r.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(photo.image, in: CGRect(origin: .zero, size: r.size))
    }
}
#endif

/// A run or lift name drawn on the map.
private final class FeatureLabel: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let priority: Float
    /// Also what VoiceOver reads.
    var title: String? { text }
    private let text: String
    private let color: PlatformColor

    init(_ feature: TrailFeature, at point: MKMapPoint, length: Double, color: PlatformColor) {
        coordinate = point.coordinate
        text = feature.name ?? ""
        self.color = color
        // A 3 km run gets close to the top. Lifts help most with finding your way.
        let meters = length * MKMetersPerMapPointAtLatitude(point.coordinate.latitude)
        priority = Float(min(990, 250 + meters / 5 + (feature.isLift ? 150 : 0)))
    }

    lazy var image: PlatformImage = {
        let font = PlatformFont.systemFont(ofSize: 11, weight: .semibold)
        let fill = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let edge = NSAttributedString(string: text, attributes: [.font: font, .strokeColor: PlatformColor.white, .strokeWidth: 28])
        let size = fill.size()
        return drawImage(CGSize(width: ceil(size.width) + 6, height: ceil(size.height) + 4)) { context in
            context.setLineJoin(.round)
            edge.draw(at: CGPoint(x: 3, y: 2))
            fill.draw(at: CGPoint(x: 3, y: 2))
        }
    }()
}

/// The height written on an elevation line.
private final class HeightLabel: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let rank: Int
    private let text: String

    init(_ label: TrailContours.Label, unit: DistanceUnit) {
        coordinate = label.point.coordinate
        rank = label.rank
        text = unit.height(value: label.height)
    }

    lazy var image: PlatformImage = {
        let font = PlatformFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
        let brown = PlatformColor(red: 0.42, green: 0.26, blue: 0.12, alpha: 1)
        let fill = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: brown])
        let edge = NSAttributedString(string: text, attributes: [.font: font, .strokeColor: PlatformColor.white, .strokeWidth: 30])
        let size = fill.size()
        return drawImage(CGSize(width: ceil(size.width) + 6, height: ceil(size.height) + 4)) { context in
            context.setLineJoin(.round)
            edge.draw(at: CGPoint(x: 3, y: 2))
            fill.draw(at: CGPoint(x: 3, y: 2))
        }
    }()
}

/// The blue "you are here" dot, with an arrow while you're moving.
private final class PositionMarker: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var fix: CLLocation
    /// How high up you are, shown under the dot.
    var height: String?

    init(_ fix: CLLocation) {
        self.fix = fix
        coordinate = fix.coordinate
    }

    func image(heading: Double) -> PlatformImage {
        let moving = fix.course >= 0 && fix.speed > 0.7
        let text = height.map { NSAttributedString(string: $0, attributes: [
            .font: PlatformFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), .foregroundColor: PlatformColor.white,
        ]) }
        // The dot stays in the middle of the image, so it sits exactly on your position.
        return drawImage(CGSize(width: 84, height: 88)) { context in
            let blue = PlatformColor.systemBlue
            if let text {
                let size = text.size()
                let pill = CGRect(x: 42 - size.width / 2 - 6, y: 66, width: size.width + 12, height: size.height + 4)
                context.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
                context.setFillColor(blue.cgColor)
                context.fillPath()
                text.draw(at: CGPoint(x: pill.minX + 6, y: pill.minY + 2))
            }
            context.translateBy(x: 20, y: 22)
            if moving {
                context.saveGState()
                context.translateBy(x: 22, y: 22)
                context.rotate(by: (self.fix.course - heading) * .pi / 180)
                context.move(to: CGPoint(x: 0, y: -21))
                context.addLine(to: CGPoint(x: 8, y: -10))
                context.addLine(to: CGPoint(x: -8, y: -10))
                context.closePath()
                context.setFillColor(blue.cgColor)
                context.fillPath()
                context.restoreGState()
            }
            context.setShadow(offset: .zero, blur: 3, color: PlatformColor(white: 0, alpha: 0.4).cgColor)
            context.setFillColor(PlatformColor.white.cgColor)
            context.fillEllipse(in: CGRect(x: 11, y: 11, width: 22, height: 22))
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setFillColor(blue.cgColor)
            context.fillEllipse(in: CGRect(x: 14, y: 14, width: 16, height: 16))
        }
    }
}

/// Draws with the origin at the top left on both platforms.
private func drawImage(_ size: CGSize, _ draw: @escaping (CGContext) -> Void) -> PlatformImage {
    #if os(macOS)
    return NSImage(size: size, flipped: true) { _ in
        if let context = NSGraphicsContext.current?.cgContext { draw(context) }
        return true
    }
    #else
    return UIGraphicsImageRenderer(size: size).image { draw($0.cgContext) }
    #endif
}
