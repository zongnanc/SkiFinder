import SwiftUI
import MapKit
#if !os(macOS)
import UIKit.UIGestureRecognizerSubclass
#endif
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
        case .food(let type): self.init(title: type.title, color: FoodLabel.orange)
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
    var title: String {
        if case .food(let type) = kind { return name ?? "Unnamed \(type.title.lowercased())" }
        return name ?? (isLift ? "Unnamed lift" : "Unnamed run")
    }

    func subtitle(convention: String) -> String {
        if case .lift(let type) = kind {
            let names = ["chair_lift": "Chairlift", "magic_carpet": "Magic carpet", "t-bar": "T-bar", "j-bar": "J-bar",
                         "cable_car": "Tram", "platter": "Platter lift"]
            return names[type] ?? type.replacingOccurrences(of: "_", with: " ").capitalized
        }
        return TrailStyle(kind, convention: convention).title + (isGladed ? " · trees" : "")
    }
}

extension TrailFeature.Food {
    var title: String {
        switch self {
        case .restaurant: return "Restaurant"
        case .cafe: return "Café"
        case .bar: return "Bar"
        }
    }
}

/// The interactive map itself: pan, zoom, rotate, tap a run. Shared by the Mac and iPhone apps.
struct TrailMapCanvas {
    let map: TrailMap
    /// For the heights on the elevation lines.
    var unit: DistanceUnit = .miles
    @Binding var selection: TrailFeature?
    /// Your position while the ski tracker is running, else nil.
    var position: CLLocation? = nil
    #if !os(macOS)
    /// Your avatar, and what it's acting out.
    var me: SkierLook? = nil
    var activity: SkiActivity? = nil
    /// What you're telling your friends.
    var plan: SkierPlan.Kind? = nil
    /// What falls on the 3D map this hour.
    var sky: SkyWeather? = nil
    #endif
    /// Friends at the same resort.
    #if !os(macOS)
    var friends: [FriendDot] = []
    /// A dark map with a few lamps on it.
    var isNight = false
    /// False leaves only the snow. A change draws the runs, lifts, names and people on it bit by bit, or wipes them off.
    var isDrawn = true
    #endif
    /// The id of a friend to show, when `focusRequest` changes.
    var focus: String? = nil
    var focusRequest = 0
    /// Stays zoomed in on your position. Moving the map by hand turns it off.
    @Binding var following: Bool
    /// Called when fingers have let go of the map.
    var onHandsOff: () -> Void = {}
    /// Changes when the whole resort should be shown again.
    var fitRequest = 0
    /// How much of the map a bar covers at the bottom. Keeps Apple's map credit above it.
    var covered: CGFloat = 0
    /// The same at the top.
    var coveredTop: CGFloat = 0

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
        private var isSnowDown = false
        private var snow: [MKOverlay] = []
        private var snowTask: Task<Void, Never>?
        private var dodge = SnowLook.usual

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
        /// Moonlight on the snow.
        private static let dark = Drawing(fill: PlatformColor(red: 0.19, green: 0.24, blue: 0.37, alpha: 1), blend: .multiply)
        /// Nil before the first update.
        private var isNight: Bool?
        private var lamps: LampOverlay?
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
        #if !os(macOS)
        private let touches = TouchWatcher()
        /// Runs while someone is on the way from one position to the next.
        private var clock: CADisplayLink?
        private var lastTick = 0.0
        /// MapKit is zooming in on you. Until then.
        private var zoomingUntil = 0.0
        #endif
        /// How high the camera is while following you. Shows about 400 m of mountain from top to bottom.
        private static let closeUp = 800.0
        private var highlight: MKOverlay?
        /// The runs and lifts, and their names.
        private var runs: [MKOverlay] = []
        private var names: [any MKAnnotation] = []
        /// Restaurants, which are on the map with the other names.
        private var food: [FoodLabel] = []
        private var halo: MKCircle?
        private var marker: PositionMarker?
        #if !os(macOS)
        private var friendMarkers: [String: FriendMarker] = [:]
        /// How strongly MapKit shows its own lines: 0 while only snow shows.
        private var strength = 1.0
        /// What the map is changing to, or shows. Nil before the first update.
        private var isDrawn: Bool?
        private var hasNames = true
        private var inking: Inking?

        /// The drawing or wiping that's going on.
        private struct Inking {
            var startsAt: TimeInterval
            /// Seconds of it that have played.
            var played = 0.0
            var progress = 0.0
            /// Start or Stop was tapped halfway, so it plays back to where it began.
            var isBackwards = false
            var isPainting = false
            var ink: MapInk?
        }
        #endif
        private var focused = 0

        private struct Drawing {
            var stroke: PlatformColor? = nil
            var width: CGFloat = 0
            var fill: PlatformColor? = nil
            var blend: CGBlendMode = .normal
            /// How long the dashes and the gaps between them are.
            var dash: [CGFloat] = []
        }

        /// A magic carpet is a belt with bars across it.
        #if !os(macOS)
        /// How much lines and names stand out at this zoom.
        private var calm = 1.0
        #endif
        private static let belt: (width: CGFloat, bars: PlatformColor, barWidth: CGFloat, dash: [CGFloat]) = (6, PlatformColor(red: 0.88, green: 0.78, blue: 0.97, alpha: 1), 3.6, [1.4, 3])

        init(_ parent: TrailMapCanvas) { self.parent = parent }

        // MARK: Setup

        func install(on view: MKMapView) {
            let map = parent.map
            let before = view.overlays.count
            let groups = Dictionary(grouping: map.features) { TrailStyle($0.kind, convention: map.convention) }
            let lines = map.features.filter { !$0.isArea }
            for (style, features) in groups {
                let areas = features.filter { $0.isArea && $0.points.count > 2 }
                if !areas.isEmpty {
                    add(MKMultiPolygon(areas.map { MKPolygon(points: $0.points, count: $0.points.count) }),
                        Drawing(stroke: style.color.withAlphaComponent(0.35), width: 1, fill: style.color.withAlphaComponent(0.1)), to: view)
                }
            }
            // A white edge keeps black runs readable on dark ground.
            add(Self.lines(lines), Drawing(stroke: PlatformColor(white: 1, alpha: 0.9), width: 4.5), to: view)
            for (style, features) in groups where style != .lift {
                add(Self.lines(features.filter { !$0.isArea }), Drawing(stroke: style.color, width: 2.5), to: view)
            }
            add(Self.lines(lines.filter { $0.isLift && !$0.isCarpet }), Drawing(stroke: TrailStyle.lift.color, width: 2.5), to: view)
            let carpets = lines.filter(\.isCarpet)
            if !carpets.isEmpty {
                add(Self.lines(carpets), Drawing(stroke: TrailStyle.lift.color, width: Self.belt.width), to: view)
                add(Self.lines(carpets), Drawing(stroke: Self.belt.bars, width: Self.belt.barWidth, dash: Self.belt.dash), to: view)
            }
            runs = Array(view.overlays.dropFirst(before))
            food = map.food.map(FoodLabel.init)
            names = FeatureLabel.all(on: map) + food
            view.addAnnotations(names)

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
            touches.delegate = self
            view.addGestureRecognizer(touches)
            view.addGestureRecognizer(MapHold(self))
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

        // MARK: Updates

        func update(_ view: MKMapView, _ new: TrailMapCanvas) {
            parent = new
            #if !os(macOS)
            updateNight(view)
            #endif
            if !isSnowDown {
                isSnowDown = true
                #if os(macOS)
                // The whitened photo covers the resort. A faded road map shows until it's ready, and beyond its edges.
                let standard = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
                standard.pointOfInterestFilter = .excludingAll
                view.preferredConfiguration = standard
                #else
                view.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
                #endif
                layDownSnow(on: view)
                snowTask = Task { [weak self, weak view] in await self?.refineSnow(on: view) }
            }
            #if os(iOS)
            // Read, they include the safe area. Written, they don't, so all four go together.
            let safe = view.safeAreaInsets, now = view.layoutMargins, top = max(8, new.coveredTop)
            if abs(now.top - safe.top - top) > 0.5 || abs(now.bottom - safe.bottom - new.covered) > 0.5 {
                view.layoutMargins = UIEdgeInsets(top: top, left: 8, bottom: new.covered, right: 8)
            }
            #endif
            updateContours(view)
            if fitted != new.fitRequest, view.bounds.width > 50, view.bounds.height > 50 {
                fit(view, animated: fitted >= 0)
                fitted = new.fitRequest
            }
            if highlighted?.id != new.selection?.id {
                highlighted = new.selection
                remove(highlight, from: view)
                highlight = nil
                if let f = new.selection, f.points.count > 1 {
                    let yellow = PlatformColor(red: 1, green: 0.85, blue: 0, alpha: 0.6)
                    let shape: MKOverlay = f.isArea ? MKPolygon(points: f.points, count: f.points.count)
                                                    : MKPolyline(points: f.points, count: f.points.count)
                    add(shape, Drawing(stroke: yellow, width: 9, fill: f.isArea ? yellow.withAlphaComponent(0.3) : nil), to: view)
                    highlight = shape
                }
            }
            #if os(macOS)
            updatePosition(view)
            #else
            updateInk(view)
            // The clock stops while the map isn't on screen.
            if inking != nil { startClock(view) }
            // Everyone stays on the map until they're wiped off.
            if inking == nil || new.isDrawn {
                updateFriends(view)
                updatePosition(view)
            }
            #endif
            if focused != new.focusRequest {
                focused = new.focusRequest
                #if !os(macOS)
                // Where the avatar is, which can still be on its way there.
                if let id = new.focus, let friend = friendMarkers[id] { follow(friend.coordinate, view) }
                #endif
            }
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
            }
        }

        #if !os(macOS)
        /// Changes the snow, lines and names between day and night.
        private func updateNight(_ view: MKMapView) {
            guard isNight != parent.isNight else { return }
            let isFirst = isNight == nil
            isNight = parent.isNight
            // For Apple's own print and buttons.
            view.overrideUserInterfaceStyle = parent.isNight ? .dark : .light
            if isSnowDown { layDownSnow(on: view) }
            drawContours(view)
            for overlay in runs {
                guard let lines = view.renderer(for: overlay) as? MKOverlayPathRenderer else { continue }
                color(lines, styles[ObjectIdentifier(overlay)], isInk: true)
                lines.setNeedsDisplay()
            }
            if !isFirst { for label in view.annotations where label is FeatureLabel || label is HeightLabel { if let shown = view.view(for: label) { write(label, on: shown) } } }
        }

        /// The color of a line at this time of day.
        private func ink(_ color: UIColor) -> UIColor { isNight == true ? color.atNight : color }

        private func color(_ renderer: MKOverlayPathRenderer, _ drawing: Drawing?, isInk: Bool) {
            renderer.strokeColor = isInk ? drawing?.stroke.map(ink) : drawing?.stroke
            renderer.fillColor = isInk ? drawing?.fill.map(ink) : drawing?.fill
        }
        #endif

        private func drawContours(_ view: MKMapView) {
            guard let contours else { return }
            if let contourLines { view.removeOverlay(contourLines) }
            let new = ContourOverlay(contours)
            #if !os(macOS)
            new.isNight = isNight == true
            #endif
            view.insertOverlay(new, at: snow.count, level: .aboveRoads)   // on the snow, below the runs
            contourLines = new
        }

        private func metersPerPoint(_ view: MKMapView) -> Double {
            guard view.bounds.width > 0 else { return 1 }
            let start = view.convert(CGPoint(x: view.bounds.minX, y: view.bounds.midY), toCoordinateFrom: view)
            let end = view.convert(CGPoint(x: view.bounds.maxX, y: view.bounds.midY), toCoordinateFrom: view)
            return MKMapPoint(start).distance(to: MKMapPoint(end)) / view.bounds.width
        }

        /// Labels show only while their line does, and those of the fine lines only up close.
        private func lowestLabelRank(_ view: MKMapView, zoom: Double) -> Int {
            guard view.bounds.width > 0 else { return 2 }
            let metersPerPoint = metersPerPoint(view) * zoom
            return metersPerPoint < ContourRenderer.closeUp ? 0 : metersPerPoint < ContourRenderer.farOut ? 1 : 2
        }

        /// Adds or removes height labels, so MapKit handles only the ones that can show.
        /// `zoom` is how many times farther away the camera is going.
        private func updateHeightLabels(_ view: MKMapView, zoom: Double = 1) {
            #if os(macOS)
            let isBlank = false
            #else
            let isBlank = inking == nil && isDrawn == false
            #endif
            let lowest = contours == nil || isBlank ? 3 : lowestLabelRank(view, zoom: zoom)
            guard lowest != labelRank else { return }
            let was = labelRank
            labelRank = lowest
            view.removeAnnotations(contourLabels.filter { $0.rank >= was && $0.rank < lowest })
            view.addAnnotations(contourLabels.filter { $0.rank >= lowest && $0.rank < was })
        }

        private func layDownSnow(on view: MKMapView) {
            snow.forEach { remove($0, from: view) }
            var layers = Self.snowLayers(dodge)
            #if !os(macOS)
            if isNight == true { layers.append(Self.dark) }
            #endif
            let world = MKMapRect.world
            let corners = [MKMapPoint(x: world.minX, y: world.minY), MKMapPoint(x: world.maxX, y: world.minY),
                           MKMapPoint(x: world.maxX, y: world.maxY), MKMapPoint(x: world.minX, y: world.maxY)]
            snow = layers.map { layer in
                let cover = MKPolygon(points: corners, count: corners.count)
                styles[ObjectIdentifier(cover)] = layer
                return cover
            }
            #if !os(macOS)
            lamps = isNight == true ? LampOverlay(parent.map) : nil
            if let lamps { snow.append(lamps) }
            #endif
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
            dodge = SnowLook.dodge(for: photo)
            if abs(dodge - SnowLook.usual) > 0.03 { layDownSnow(on: view) }
            #endif
        }

        #if !os(macOS)
        private func updateFriends(_ view: MKMapView) {
            let now = Dictionary(parent.friends.map { ($0.id, $0) }) { $1 }
            for (id, old) in friendMarkers where now[id] == nil {
                view.removeAnnotation(old)
                friendMarkers[id] = nil
            }
            for (id, dot) in now {
                if let marker = friendMarkers[id] {
                    guard marker.dot != dot else { continue }
                    marker.move(to: dot, on: parent.map)
                    startClock(view)
                    if let shown = view.view(for: marker) { marker.dress(shown, heading: view.camera.heading, isFar: isFar(view), veil: veil(at: marker.coordinate)) }
                } else {
                    let marker = FriendMarker(dot)
                    if inking == nil { marker.arrival = 0; startClock(view) }
                    friendMarkers[id] = marker
                    view.addAnnotation(marker)
                }
            }
        }

        // MARK: Gliding

        private func startClock(_ view: MKMapView) {
            if clock == nil {
                let link = CADisplayLink(target: Ticker { [weak self, weak view] in
                    if let self, let view { tick(view, $0) }
                }, selector: #selector(Ticker.tick))
                // Smooth enough at this pace, and easier on the battery than every frame.
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
                link.add(to: .main, forMode: .common)
                clock = link
            }
            if clock?.isPaused == true { clock?.isPaused = false; lastTick = 0 }
        }

        func stopClock() {
            clock?.invalidate()
            clock = nil
        }

        /// Moves everyone a little further.
        private func tick(_ view: MKMapView, _ now: TimeInterval) {
            let passed = lastTick > 0 ? min(now - lastTick, 0.1) : 1.0 / 30
            lastTick = now
            var isBusy = false
            let heading = view.camera.heading, isFar = self.isFar(view)
            for friend in friendMarkers.values where friend.isGliding || friend.arrival < 1 {
                let isArriving = friend.arrival < 1
                if isArriving { friend.arrival = min(1, friend.arrival + passed / 0.8) }
                if friend.glide(now) || isArriving, let shown = view.view(for: friend) { friend.dress(shown, heading: heading, isFar: isFar, veil: veil(at: friend.coordinate)) }
                isBusy = isBusy || friend.isGliding || friend.arrival < 1
            }
            if let marker, marker.isGliding {
                marker.glide(now)
                isBusy = isBusy || marker.isGliding
            }
            if moveInk(view, now, passed) { isBusy = true }
            if keepUp(view, now, passed) { isBusy = true }
            // Nobody sees it, so nobody has to glide.
            if !isBusy || view.window == nil { clock?.isPaused = true }
        }

        /// Keeps the camera above you while you glide. False once it's there.
        private func keepUp(_ view: MKMapView, _ now: TimeInterval, _ passed: TimeInterval) -> Bool {
            guard parent.following, inking == nil, let marker else { return false }
            // Moving the camera now would cancel a pinch or drag that's starting, or MapKit's own zoom.
            guard !touches.isTouching, now > zoomingUntil else { return true }
            let me = MKMapPoint(marker.coordinate), center = MKMapPoint(view.camera.centerCoordinate)
            guard me.distance(to: center) > 0.3 else { return false }
            let share = 1 - exp(-passed / 0.2)
            let camera = view.camera.copy() as! MKMapCamera
            camera.centerCoordinate = MKMapPoint(x: center.x + (me.x - center.x) * share, y: center.y + (me.y - center.y) * share).coordinate
            camera.centerCoordinateDistance = Self.closeUp
            view.setCamera(camera, animated: false)
            return true
        }

        // MARK: Drawing and wiping

        private static let zoomTime = 0.9
        /// MapKit's lines and the picture of them change places in this time.
        private static let swapTime = 0.6

        private func updateInk(_ view: MKMapView) {
            guard isDrawn != parent.isDrawn else { return }
            let isFirst = isDrawn == nil
            isDrawn = parent.isDrawn
            if let now = inking {
                guard now.ink != nil else { return finishInk(view) }
                inking?.isBackwards.toggle()
                return
            }
            // Nobody would see it.
            guard !isFirst, view.window != nil, UIApplication.shared.applicationState == .active else { return finishInk(view) }
            setStrength(parent.isDrawn ? 0 : 1, view)
            if parent.isDrawn { showNames(true, view) }
            // Shows the whole resort for it.
            let before = view.camera.copy() as! MKMapCamera
            let target = fit(view, animated: true)
            let isThere = target.map { MKMapPoint($0.centerCoordinate).distance(to: MKMapPoint(before.centerCoordinate)) < 20
                && abs($0.centerCoordinateDistance / before.centerCoordinateDistance - 1) < 0.02 && before.pitch < 1 } ?? true
            inking = Inking(startsAt: CACurrentMediaTime() + (isThere ? 0 : Self.zoomTime))
            // Already the ones for the whole resort, or there would be far too many on the way out.
            updateHeightLabels(view, zoom: target.map { $0.centerCoordinateDistance / before.centerCoordinateDistance } ?? 1)
            startClock(view)
        }

        /// The next step of drawing or wiping. False when there's nothing to do.
        private func moveInk(_ view: MKMapView, _ now: TimeInterval, _ passed: TimeInterval) -> Bool {
            guard var next = inking else { return false }
            guard now >= next.startsAt else { return true }
            // Played backwards it's still the same ink.
            let isWiping = next.ink?.isWiping ?? (isDrawn == false)
            if next.ink == nil, !UIAccessibility.isReduceMotionEnabled {
                guard !next.isPainting else { return true }
                inking?.isPainting = true
                let lines = inks(), startsAt = next.startsAt
                Task { [weak self, weak view] in
                    guard let view else { return }
                    let ink = await MapInk.make(lines, on: view, isWiping: isWiping)
                    // Start or Stop was tapped again meanwhile.
                    guard let self, inking?.startsAt == startsAt else { return }
                    guard let ink else { return finishInk(view) }
                    inking = Inking(startsAt: CACurrentMediaTime(), ink: ink)
                    view.addAnnotation(ink)
                }
                return true
            }
            next.played += next.isBackwards ? -passed : passed
            let gone = next.played, swap = Self.swapTime
            guard let ink = next.ink else {
                // Reduced motion: a plain fade.
                next.progress = min(1, gone / 0.5)
                inking = next
                setStrength(isWiping ? 1 - next.progress : next.progress, view)
                veil(view)
                if next.progress >= 1 { finishInk(view) }
                return true
            }
            // Wiping starts, and drawing ends, with changing places.
            next.progress = max(0, min(1, (gone - (isWiping ? swap : 0)) / MapInk.duration))
            inking = next
            setStrength(isWiping ? max(0, 1 - gone / swap) : max(0, min(1, (gone - MapInk.duration) / swap)), view)
            if let shown = view.view(for: ink) as? MapInkView {
                shown.adjust(to: view)
                shown.show(next.progress)
            }
            veil(view)
            if gone < 0 || gone > MapInk.duration + swap * (isWiping ? 1 : 2) { finishInk(view) }
            return true
        }

        private func finishInk(_ view: MKMapView) {
            if let ink = inking?.ink { view.removeAnnotation(ink) }
            inking = nil
            setStrength(parent.isDrawn ? 1 : 0, view)
            showNames(parent.isDrawn, view)
            updateHeightLabels(view)
            veil(view)
            updateFriends(view)
            updatePosition(view)
        }

        /// While only snow shows the names are off the map, so VoiceOver doesn't read them either.
        private func showNames(_ show: Bool, _ view: MKMapView) {
            guard show != hasNames else { return }
            hasNames = show
            if show { view.addAnnotations(names) } else { view.removeAnnotations(names) }
        }

        private func setStrength(_ new: Double, _ view: MKMapView) {
            guard new != strength else { return }
            strength = new
            for line in runs + [contourLines, lamps].compactMap({ $0 as MKOverlay? }) { view.renderer(for: line)?.alpha = new }
            if new < 1 { remove(halo, from: view); halo = nil }
        }

        /// How strongly a name or person shows right now.
        private func veil(at c: CLLocationCoordinate2D) -> Double {
            guard let inking else { return isDrawn == false ? 0 : 1 }
            if let ink = inking.ink { return ink.strength(at: c, inking.progress) }
            return isDrawn == false ? 1 - inking.progress : inking.progress
        }

        private func veil(_ view: MKMapView) {
            for label in names + contourLabels.filter({ $0.rank >= labelRank }) { view.view(for: label)?.alpha = veil(at: label.coordinate) }
            turnMarker(view)
        }

        /// The map's lines the way MapKit draws them.
        private func inks() -> [MapInk.Lines] {
            let map = parent.map, all = map.features.filter { $0.points.count > 1 }, lines = all.filter { !$0.isArea }
            let calm = calm
            func ink(_ features: [TrailFeature], _ color: UIColor, _ width: CGFloat, dash: [CGFloat] = []) -> MapInk.Lines {
                .init(pieces: features.map { $0.isArea ? $0.points + $0.points.prefix(1) : $0.points }, color: self.ink(color), width: width * calm, dash: dash)
            }
            let groups = Dictionary(grouping: all) { TrailStyle($0.kind, convention: map.convention) }
            var out: [MapInk.Lines] = []
            for (kind, found) in Dictionary(grouping: contours?.lines ?? [], by: { [$0.rank, $0.fade] }) {
                let isStrong = kind[0] > 0, color = ContourRenderer.color(strong: isStrong, fade: kind[1], soft: Calm.ground(calm), isNight: isNight == true)
                out.append(.init(pieces: found.map(\.points), color: color, width: ContourRenderer.width(strong: isStrong) * Calm.ground(calm), rank: kind[0]))
            }
            for (style, features) in groups {
                var areas = ink(features.filter(\.isArea), style.color.withAlphaComponent(0.35), 1)
                areas.fill = self.ink(style.color).withAlphaComponent(0.1)
                out.append(areas)
            }
            out.append(ink(lines, UIColor(white: 1, alpha: 0.9), 4.5))
            for (style, features) in groups where style != .lift { out.append(ink(features.filter { !$0.isArea }, style.color, 2.5)) }
            out.append(ink(lines.filter { $0.isLift && !$0.isCarpet }, TrailStyle.lift.color, 2.5))
            let carpets = lines.filter(\.isCarpet)
            out.append(ink(carpets, TrailStyle.lift.color, Self.belt.width))
            out.append(ink(carpets, Self.belt.bars, Self.belt.barWidth, dash: Self.belt.dash))
            return out.filter { !$0.pieces.isEmpty }
        }
        #endif

        private func updatePosition(_ view: MKMapView) {
            guard let fix = parent.position else {
                if let marker { view.removeAnnotation(marker) }
                remove(halo, from: view)
                marker = nil
                halo = nil
                return
            }
            let moved = marker?.fix != fix
            if let marker {
                if moved { marker.move(to: fix) }
            } else {
                let new = PositionMarker(fix)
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
            }
            turnMarker(view)
            #if !os(macOS)
            startClock(view)
            // From far away MapKit zooms in. After that the clock keeps up with you.
            let now = CACurrentMediaTime()
            if parent.following, inking == nil, !touches.isTouching, now > zoomingUntil, let marker,
               distanceFromCenter(marker.coordinate, view) > 120 || abs(view.camera.centerCoordinateDistance / Self.closeUp - 1) > 0.05 {
                zoomingUntil = now + 1.5
                follow(fix.coordinate, view)
            }
            #endif
        }

        private func distanceFromCenter(_ c: CLLocationCoordinate2D, _ view: MKMapView) -> CGFloat {
            let p = view.convert(c, toPointTo: view)
            let center = view.convert(view.camera.centerCoordinate, toPointTo: view)
            return hypot(p.x - center.x, p.y - center.y)
        }

        private func follow(_ c: CLLocationCoordinate2D, _ view: MKMapView) {
            let camera = view.camera.copy() as! MKMapCamera
            camera.centerCoordinate = c
            camera.centerCoordinateDistance = Self.closeUp
            view.setCamera(camera, animated: true)
        }

        /// Shows the whole resort with the top of the mountain at the top.
        @discardableResult
        private func fit(_ view: MKMapView, animated: Bool) -> MKMapCamera? {
            let points = parent.map.features.flatMap(\.points)
            guard !points.isEmpty else { return nil }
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
            var height = fitted.height
            #if os(iOS)
            let hidden = parent.covered + parent.coveredTop + view.safeAreaInsets.top + view.safeAreaInsets.bottom
            #else
            let hidden = 0.0
            #endif
            if hidden > 0, view.bounds.width > 50 {
                // The resort has to fit between the bars, while the camera's height is for the whole view.
                let free = max(view.bounds.height - hidden, 100)
                height = max(rect.height, rect.width * free / view.bounds.width) * view.bounds.height / free
            }
            let visible = height * MKMetersPerMapPointAtLatitude(center.coordinate.latitude)
            camera.centerCoordinateDistance = max(800, visible / (2 * tan(15 * .pi / 180)))
            // The map ends half a mile around the runs and lifts.
            let room = TrailMap.margin / MKMetersPerMapPointAtLatitude(center.coordinate.latitude)
            let resort = points.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: $1, size: MKMapSize(width: 1, height: 1))) }
            view.setCameraBoundary(MKMapView.CameraBoundary(mapRect: resort.insetBy(dx: -room, dy: -room)), animated: false)
            view.setCameraZoomRange(MKMapView.CameraZoomRange(maxCenterCoordinateDistance: camera.centerCoordinateDistance * 1.35), animated: false)
            view.setCamera(camera, animated: animated)
            return camera
        }

        // MARK: Touch

        @objc private func tapped(_ gesture: PlatformTap) {
            guard gesture.state == .ended, let view = gesture.view as? MKMapView else { return }
            let point = gesture.location(in: view)
            #if !os(macOS)
            // Nothing to pick where nothing shows.
            if inking != nil || isDrawn == false { parent.selection = nil; return }
            #endif
            let here = view.convert(point, toCoordinateFrom: view)
            let edge = view.convert(CGPoint(x: point.x + 22, y: point.y), toCoordinateFrom: view)
            let reach = MKMapPoint(here).distance(to: MKMapPoint(edge))
            // Restaurants are small, so they go before everything around them.
            if let near = food.min(by: { $0.feature.distance(to: MKMapPoint(here)) < $1.feature.distance(to: MKMapPoint(here)) }),
               MKMapPoint(near.coordinate).distance(to: MKMapPoint(here)) < reach * 0.8,
               let icon = view.view(for: near), !icon.isHidden, icon.alphaValue > 0.1 {
                parent.selection = near.feature
                return
            }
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
            if let lines = overlay as? ContourOverlay {
                let renderer = ContourRenderer(overlay: lines)
                #if !os(macOS)
                renderer.alpha = strength
                #endif
                return renderer
            }
            #if !os(macOS)
            if let lamps = overlay as? LampOverlay {
                let renderer = LampRenderer(overlay: lamps)
                renderer.alpha = strength
                return renderer
            }
            #endif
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
            renderer.lineWidth = drawing?.width ?? 1
            #if os(macOS)
            renderer.strokeColor = drawing?.stroke
            renderer.fillColor = drawing?.fill
            #else
            color(renderer, drawing, isInk: runs.contains { $0 === overlay })
            renderer.blendMode = drawing?.blend ?? .normal
            if overlay is MKMultiPolyline { renderer.lineWidth *= calm }
            #endif
            renderer.lineJoin = .round
            renderer.lineCap = drawing?.dash.isEmpty == false ? .butt : .round
            if let dash = drawing?.dash, !dash.isEmpty { renderer.lineDashPattern = dash.map { NSNumber(value: Double($0)) } }
            #if !os(macOS)
            if strength < 1, runs.contains(where: { $0 === overlay }) { renderer.alpha = strength }
            #endif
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
                #if !os(macOS)
                write(label, on: view)
                view.alpha = veil(at: label.coordinate)
                #endif
                return view
            }
            if let label = annotation as? FoodLabel {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: "food")
                    ?? MKAnnotationView(annotation: label, reuseIdentifier: "food")
                view.annotation = label
                label.dress(view)
                view.displayPriority = MKFeatureDisplayPriority(rawValue: label.priority)
                view.canShowCallout = false
                view.isEnabled = false
                #if !os(macOS)
                view.alpha = veil(at: label.coordinate)
                #endif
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
                #if !os(macOS)
                write(label, on: view)
                view.alpha = veil(at: label.coordinate)
                #endif
                return view
            }
            #if !os(macOS)
            if let ink = annotation as? MapInk { return MapInkView(ink) }
            if let friend = annotation as? FriendMarker {
                let view = SkierMarkerView(annotation: friend, reuseIdentifier: nil)
                view.zPriority = MKAnnotationViewZPriority(rawValue: 900)
                friend.dress(view, heading: mapView.camera.heading, isFar: isFar(mapView), veil: veil(at: friend.coordinate))
                return view
            }
            if let marker = annotation as? PositionMarker {
                let view = SkierMarkerView(annotation: marker, reuseIdentifier: nil)
                view.zPriority = .max
                marker.dress(view, parent, heading: mapView.camera.heading, isFar: isFar(mapView), veil: veil(at: marker.coordinate))
                return view
            }
            #endif
            return nil
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            turnMarker(mapView)
            #if !os(macOS)
            let now = Calm.at(metersPerPoint(mapView))
            if abs(now - calm) > 0.03 || (now != calm && (now == 1 || now == 0.38)) {
                calm = now
                for overlay in runs where overlay is MKMultiPolyline {
                    guard let lines = mapView.renderer(for: overlay) as? MKOverlayPathRenderer, let width = styles[ObjectIdentifier(overlay)]?.width else { continue }
                    lines.lineWidth = width * calm
                    lines.setNeedsDisplay()
                }
                for label in mapView.annotations where label is FeatureLabel || label is HeightLabel { if let shown = mapView.view(for: label) { write(label, on: shown) } }
            }
            if let ink = inking?.ink { (mapView.view(for: ink) as? MapInkView)?.adjust(to: mapView) }
            #endif
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            #if !os(macOS)
            if animated { zoomingUntil = 0 }
            #endif
            updateHeightLabels(mapView)
        }

        #if !os(macOS)
        /// A name or height, smaller and lighter when zoomed out.
        private func write(_ label: MKAnnotation, on view: MKAnnotationView) {
            // Otherwise it would stretch while MapKit zooms.
            UIView.performWithoutAnimation {
                view.image = (label as? FeatureLabel)?.image(Calm.weight(calm), isNight: isNight == true) ?? (label as? HeightLabel)?.image(Calm.weight(calm), isNight: isNight == true)
                view.transform = Calm.size(calm)
            }
        }
        #endif

        /// Keeps the arrow pointing the right way when the map turns.
        private func turnMarker(_ view: MKMapView) {
            #if !os(macOS)
            let heading = view.camera.heading, isFar = self.isFar(view)
            if let marker, let mine = view.view(for: marker) as? SkierMarkerView { marker.dress(mine, parent, heading: heading, isFar: isFar, veil: veil(at: marker.coordinate)) }
            for friend in friendMarkers.values {
                if let shown = view.view(for: friend) { friend.dress(shown, heading: heading, isFar: isFar, veil: veil(at: friend.coordinate)) }
            }
            #endif
        }

        #if !os(macOS)
        /// Zoomed out farther than while following you.
        private func isFar(_ view: MKMapView) -> Bool { view.camera.centerCoordinateDistance > Self.closeUp * 1.3 }
        #endif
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
    static func dismantleUIView(_ view: MKMapView, coordinator: Coordinator) { coordinator.stopClock() }
}

/// A display link holds on to its target, so that can't be the map's coordinator.
final class Ticker: NSObject {
    private let action: @MainActor (TimeInterval) -> Void
    init(_ action: @escaping @MainActor (TimeInterval) -> Void) { self.action = action }
    @MainActor @objc func tick(_ link: CADisplayLink) { action(link.targetTimestamp) }
}

/// Knows when fingers are on the map, before it's clear what they'll do.
final class TouchWatcher: UIGestureRecognizer {
    private var isDown = false
    private var liftedAt = 0.0
    /// Also right after, because a second tap can follow.
    var isTouching: Bool { isDown || CACurrentMediaTime() - liftedAt < 0.35 }

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        isDown = true
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted(event) }
    override func reset() { isDown = false }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    private func lifted(_ event: UIEvent) {
        guard (event.touches(for: self) ?? []).allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) else { return }
        isDown = false
        liftedAt = CACurrentMediaTime()
        state = .failed
    }
}

/// Since iOS 26 a swipe to the right anywhere on a page goes back to the last one. On a map that's a drag, so the map goes first.
/// Swiping in from the left edge of the screen still goes back.
final class MapHold: UILongPressGestureRecognizer {
    init(_ delegate: UIGestureRecognizerDelegate) {
        super.init(target: nil, action: nil)
        minimumPressDuration = 0
        cancelsTouchesInView = false
        delaysTouchesEnded = false
        self.delegate = delegate
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        guard #available(iOS 26, *) else { return false }
        var next: UIResponder? = view
        while let now = next {
            if let pages = now as? UINavigationController, pages.interactiveContentPopGestureRecognizer === other { return true }
            next = now.next
        }
        return false
    }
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
enum SnowLook {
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

#if !os(macOS)
/// Lines and names step back as you zoom out, so the mountain stands out more than they do. 1 is up close.
enum Calm {
    static func at(_ metersPerPoint: Double) -> Double { max(0.38, min(1, (0.72 / max(0.01, metersPerPoint)).squareRoot())) }
    /// For elevation lines, which are thin already.
    static func ground(_ calm: Double) -> Double { 0.5 + 0.5 * calm }
    static func size(_ calm: Double) -> CGAffineTransform { CGAffineTransform(scaleX: 0.62 + 0.38 * calm, y: 0.62 + 0.38 * calm) }
    static func weight(_ calm: Double) -> UIFont.Weight { calm > 0.8 ? .semibold : calm > 0.55 ? .medium : .regular }
}
#endif

/// How a name is written: dark with a white edge, or light with a dark edge at night.
private struct LabelLook: Hashable {
    let weight: PlatformFont.Weight
    let isNight: Bool

    #if os(macOS)
    var edge: PlatformColor { .white }
    func print(_ color: PlatformColor) -> PlatformColor { color }
    #else
    var edge: PlatformColor { isNight ? .nightEdge : .white }
    func print(_ color: PlatformColor) -> PlatformColor { isNight ? color.nameAtNight : color }
    #endif
}

/// A run or lift name drawn on the map.
final class FeatureLabel: NSObject, MKAnnotation {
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

    /// One label per name, on its longest piece.
    static func all(on map: TrailMap) -> [FeatureLabel] {
        func length(_ f: TrailFeature) -> Double {
            zip(f.points, f.points.dropFirst()).reduce(0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
        }
        let named = Dictionary(grouping: map.features.filter { $0.name != nil }) { "\($0.isLift)\($0.name!)" }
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
                                        color: TrailStyle(best.kind, convention: map.convention).color)
                }
                run += step
            }
            guard best.isArea else { return nil }
            let n = Double(best.points.count)
            let middle = MKMapPoint(x: best.points.reduce(0) { $0 + $1.x } / n, y: best.points.reduce(0) { $0 + $1.y } / n)
            return FeatureLabel(best, at: middle, length: half, color: TrailStyle(best.kind, convention: map.convention).color)
        }
    }

    lazy var image: PlatformImage = image(.semibold)
    private var images: [LabelLook: PlatformImage] = [:]

    func image(_ weight: PlatformFont.Weight, isNight: Bool = false) -> PlatformImage {
        let look = LabelLook(weight: weight, isNight: isNight)
        if let made = images[look] { return made }
        let made = draw(look)
        images[look] = made
        return made
    }

    private func draw(_ look: LabelLook) -> PlatformImage {
        let font = PlatformFont.systemFont(ofSize: 11, weight: look.weight)
        let fill = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: look.print(color)])
        let edge = NSAttributedString(string: text, attributes: [.font: font, .strokeColor: look.edge, .strokeWidth: 28])
        let size = fill.size()
        return drawImage(CGSize(width: ceil(size.width) + 6, height: ceil(size.height) + 4)) { context in
            context.setLineJoin(.round)
            edge.draw(at: CGPoint(x: 3, y: 2))
            fill.draw(at: CGPoint(x: 3, y: 2))
        }
    }
}

#if !os(macOS)
private extension UIView { var alphaValue: CGFloat { alpha } }
#endif

/// A small lodge where there's a restaurant, cafe or bar. In 3D it's a model instead. See Lodges.
final class FoodLabel: NSObject, MKAnnotation {
    static let orange = PlatformColor(red: 0.93, green: 0.45, blue: 0.08, alpha: 1)

    let feature: TrailFeature
    let coordinate: CLLocationCoordinate2D
    /// What VoiceOver reads.
    var title: String? { feature.title }

    init(_ feature: TrailFeature) {
        self.feature = feature
        coordinate = feature.points[0].coordinate
    }

    /// Long runs and lifts win.
    var priority: Float { feature.kind == .food(.restaurant) ? 560 : 540 }

    /// A chalet seen from the front.
    static let image: PlatformImage = drawImage(CGSize(width: 28, height: 26)) { c in
        func color(_ r: Double, _ g: Double, _ b: Double) -> CGColor { PlatformColor(red: r, green: g, blue: b, alpha: 1).cgColor }
        func shape(_ points: [(Double, Double)]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            return path
        }
        func fill(_ points: [(Double, Double)], _ tint: CGColor) { c.addPath(shape(points)); c.setFillColor(tint); c.fillPath() }
        func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ tint: CGColor) { c.setFillColor(tint); c.fill(CGRect(x: x, y: y, width: w, height: h)) }
        func line(_ points: [(Double, Double)], _ width: Double, _ tint: CGColor) { c.addPath(shape(points)); c.setStrokeColor(tint); c.setLineWidth(width); c.strokePath() }
        let white = color(1, 1, 1), roof = [(3.2, 14.2), (14.0, 5.0), (24.8, 14.2)]
        c.setLineJoin(.round)
        c.setLineCap(.round)
        // A white edge keeps it readable on trees and photos.
        line([(6, 23.5), (6, 13), (14, 6), (22, 13), (22, 23.5), (6, 23.5)], 4, white)
        line(roof, 7.2, white)
        box(18.2, 1.6, 5, 8, white)
        box(19.2, 3.4, 3, 7, color(0.55, 0.52, 0.51))
        fill([(6, 24), (6, 13), (14, 6), (22, 13), (22, 24)], color(0.55, 0.30, 0.15))
        box(6, 21.2, 16, 2.8, color(0.62, 0.59, 0.57))
        line(roof, 5, color(0.28, 0.15, 0.08))
        line(roof.map { ($0.0, $0.1 - 0.9) }, 2.6, color(0.93, 0.97, 1))
        let light = color(1, 0.80, 0.30)
        for x in [8.0, 17] { box(x, 15.2, 3, 3.4, light) }
        box(12.6, 10.4, 2.8, 2.6, light)
        box(12.3, 17, 3.4, 7, color(0.72, 0.14, 0.14))
    }

    func dress(_ view: MKAnnotationView) {
        view.image = Self.image
        view.centerOffset = CGPoint(x: 0, y: -6)
        view.collisionMode = .circle
    }
}

/// The height written on an elevation line.
final class HeightLabel: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let rank: Int
    private let text: String

    init(_ label: TrailContours.Label, unit: DistanceUnit) {
        coordinate = label.point.coordinate
        rank = label.rank
        text = unit.height(value: label.height)
    }

    lazy var image: PlatformImage = image(.medium)
    private var images: [LabelLook: PlatformImage] = [:]

    /// Never heavier than medium.
    func image(_ weight: PlatformFont.Weight, isNight: Bool = false) -> PlatformImage {
        let look = LabelLook(weight: weight == .semibold ? .medium : weight, isNight: isNight)
        if let made = images[look] { return made }
        let made = draw(look)
        images[look] = made
        return made
    }

    private func draw(_ look: LabelLook) -> PlatformImage {
        let font = PlatformFont.monospacedDigitSystemFont(ofSize: 9.5, weight: look.weight)
        let brown = PlatformColor(red: 0.42, green: 0.26, blue: 0.12, alpha: 1)
        let fill = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: look.print(brown)])
        let edge = NSAttributedString(string: text, attributes: [.font: font, .strokeColor: look.edge, .strokeWidth: 30])
        let size = fill.size()
        return drawImage(CGSize(width: ceil(size.width) + 6, height: ceil(size.height) + 4)) { context in
            context.setLineJoin(.round)
            edge.draw(at: CGPoint(x: 3, y: 2))
            fill.draw(at: CGPoint(x: 3, y: 2))
        }
    }
}

/// Your own position.
final class PositionMarker: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var fix: CLLocation

    init(_ fix: CLLocation) {
        self.fix = fix
        coordinate = fix.coordinate
    }

    #if os(macOS)
    func move(to new: CLLocation) { fix = new; coordinate = new.coordinate }
    #else
    private var way: Glide?
    var isGliding: Bool { way != nil }

    func move(to new: CLLocation) {
        let gap = new.timestamp.timeIntervalSince(fix.timestamp)
        fix = new
        // Positions come every second. A bit longer, because one can be late.
        way = UIAccessibility.isReduceMotionEnabled ? nil
            : Glide(from: MKMapPoint(coordinate), to: MKMapPoint(new.coordinate), at: CACurrentMediaTime(), lasting: max(0.3, min(gap, 1.5)) * 1.15)
        if way == nil { coordinate = new.coordinate }
    }

    func glide(_ now: TimeInterval) {
        guard let way else { return }
        coordinate = way.isOver(now) ? fix.coordinate : way.spot(now).place.coordinate
        if way.isOver(now) { self.way = nil }
    }

    @MainActor
    func dress(_ view: SkierMarkerView, _ map: TrailMapCanvas, heading: Double, isFar: Bool, veil: Double) {
        view.alpha = veil
        view.show(map.me ?? SkierLook(symbol: "person.fill", photo: nil, color: .systemTeal), activity: map.activity, plan: map.plan, isMe: true,
                  moving: fix.course >= 0 && fix.speed > 0.7, isFar: isFar)
        if fix.course >= 0 { view.turn(to: fix.course - heading) }
        view.accessibilityLabel = ["Your position", map.activity?.words].compactMap { $0 }.joined(separator: ", ")
    }
    #endif
}

/// How a skier looks on the map.
struct SkierLook: Equatable {
    var symbol: String
    /// Instead of the symbol.
    var photo: PlatformImage?
    var color: PlatformColor
    #if os(iOS)
    var sport = SnowSport.ski
    static func == (a: Self, b: Self) -> Bool { a.symbol == b.symbol && a.photo === b.photo && a.color == b.color && a.sport == b.sport }
    #else
    static func == (a: Self, b: Self) -> Bool { a.symbol == b.symbol && a.photo === b.photo && a.color == b.color }
    #endif
}

#if !os(macOS)   // only the iPhone tracks you and has friends
/// A friend on the map.
struct FriendDot: Equatable {
    let id: String
    let name: String
    let look: SkierLook
    let coordinate: CLLocationCoordinate2D
    let at: Date
    /// Faded, because the position is a few minutes old.
    let isStale: Bool
    var activity: SkiActivity?
    var plan: SkierPlan.Kind?

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.name == b.name && a.look == b.look && a.at == b.at && a.isStale == b.isStale && a.activity == b.activity && a.plan == b.plan
            && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }

    static func age(_ date: Date) -> String {
        let minutes = Int(Date().timeIntervalSince(date) / 60)
        return minutes < 1 ? "now" : "\(minutes) min ago"
    }
}

final class FriendMarker: NSObject, MKAnnotation {
    /// From 0 to 1 while they fade in, because their position often arrives when the map is already drawn.
    var arrival = 1.0
    @objc dynamic var coordinate: CLLocationCoordinate2D
    private(set) var dot: FriendDot
    /// Which way they went last.
    private var course = 90.0
    /// What they're doing where the avatar is, which is a little behind the news.
    private(set) var activity: SkiActivity?
    private var way: Glide?
    var isGliding: Bool { way != nil }

    init(_ dot: FriendDot) {
        self.dot = dot
        activity = dot.activity
        coordinate = dot.coordinate
    }

    func move(to new: FriendDot, on map: TrailMap) {
        let a = MKMapPoint(coordinate), b = MKMapPoint(new.coordinate), old = dot
        dot = new
        // Already there, or on the way there.
        let end = way?.end ?? a
        if end.distance(to: b) < 1, new.plan != .help {
            if way == nil { activity = new.activity }
            return
        }
        let now = CACurrentMediaTime()
        if UIAccessibility.isReduceMotionEnabled { way = nil }
        // Whoever needs help is shown where they are, without delay.
        else if new.plan == .help { way = Glide(from: a, to: b, at: now, lasting: 1) }
        else { way = Glide(from: a, activity, to: b, new.activity, on: map, at: now, gap: new.at.timeIntervalSince(old.at)) }
        if a.distance(to: b) > 5 { course = atan2(b.x - a.x, a.y - b.y) * 180 / .pi }
        if way == nil { coordinate = new.coordinate; activity = new.activity }
    }

    /// True when the avatar has to look different.
    func glide(_ now: TimeInterval) -> Bool {
        guard let way else { return false }
        let was = (activity, course)
        if way.isOver(now) {
            coordinate = dot.coordinate
            activity = dot.activity
            self.way = nil
        } else {
            let spot = way.spot(now)
            coordinate = spot.place.coordinate
            if let course = spot.course { self.course = course }
            // Someone who drifts a little while standing still doesn't get up for it.
            if way.length > 10, activity != nil || dot.activity != nil { activity = spot.isOnLift ? .lift : .riding }
        }
        return activity != was.0 || abs(course - was.1) > 2
    }

    @MainActor
    func dress(_ view: MKAnnotationView, heading: Double, isFar: Bool, veil: Double) {
        guard let view = view as? SkierMarkerView else { return }
        // Old news says nothing about what they're doing now.
        let activity = dot.isStale ? nil : self.activity
        view.show(dot.look, activity: activity, plan: dot.plan, isMe: false, moving: false, isFar: isFar)
        view.turn(to: course - heading)
        view.alpha = (dot.isStale ? 0.55 : 1) * veil * arrival
        view.accessibilityLabel = [dot.name, dot.plan?.news, activity?.words, FriendDot.age(dot.at)].compactMap { $0 }.joined(separator: ", ")
    }
}

private extension SkiActivity {
    /// For VoiceOver.
    var words: String {
        switch self {
        case .riding: "riding"
        case .lift: "on a lift"
        case .stopped: "stopped"
        }
    }
}
#endif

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
