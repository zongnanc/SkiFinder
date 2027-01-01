import MapKit
import MetalKit
import SceneKit
import SwiftUI

/// The trail map in 3D: a snowy model of the mountain with its runs, lifts and everyone on it. Made from the heights
/// that come with the app, so the shape needs no signal. Drag to move, pinch to zoom, turn with two fingers, and slide two fingers up or down to tilt.
struct MountainMap: UIViewRepresentable {
    /// The same map, flat.
    let map: TrailMapCanvas

    func makeCoordinator() -> Coordinator { Coordinator(map) }

    func makeUIView(context: Context) -> MountainView {
        let view = MountainView()
        context.coordinator.install(on: view)
        return view
    }

    func updateUIView(_ view: MountainView, context: Context) { context.coordinator.update(map) }
    static func dismantleUIView(_ view: MountainView, coordinator: Coordinator) { coordinator.stop() }
}

/// The 3D picture, with the names and avatars lying over it.
final class MountainView: UIView {
    let scene = SCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: NSNumber(value: SCNRenderingAPI.metal.rawValue)])
    let names = UIView(), people = UIView()
    let compass = CompassButton()
    let spinner = UIActivityIndicatorView(style: .large)
    let credit = UILabel()
    var onLayout: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .light
        clipsToBounds = true
        for view in [scene, names, people] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        credit.text = "Photo: Apple Maps"
        credit.font = .systemFont(ofSize: 9, weight: .medium)
        credit.layer.shadowOpacity = 1
        credit.layer.shadowRadius = 1.5
        credit.layer.shadowOffset = .zero
        credit.isHidden = true
        for view in [credit, compass, spinner] { addSubview(view) }
        spinner.startAnimating()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Dark print on a light map, or light print on a dark one.
    var isNight: Bool? {
        didSet {
            guard let isNight, isNight != oldValue else { return }
            backgroundColor = isNight ? UIColor(red: 0.10, green: 0.14, blue: 0.24, alpha: 1) : UIColor(red: 0.90, green: 0.94, blue: 0.98, alpha: 1)
            scene.backgroundColor = backgroundColor ?? .white
            credit.textColor = isNight ? UIColor(white: 0.85, alpha: 0.75) : UIColor(white: 0.25, alpha: 0.75)
            credit.layer.shadowColor = isNight ? UIColor.nightEdge.cgColor : UIColor.white.cgColor
            spinner.color = isNight ? .white : .gray
            compass.isNight = isNight
        }
    }

    var covered: CGFloat = 0, coveredTop: CGFloat = 0
    /// What the bars and the edges of the screen hide at the top and the bottom.
    var lostTop: CGFloat { coveredTop + safeAreaInsets.top }
    var lost: CGFloat { covered + safeAreaInsets.bottom }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for view in [scene, names, people] { view.frame = bounds }
        compass.frame = CGRect(x: bounds.maxX - 54, y: lostTop + 10, width: 44, height: 44)
        credit.sizeToFit()
        credit.frame.origin = CGPoint(x: 12, y: bounds.maxY - lost - credit.frame.height - 6)
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        onLayout()
    }
}

/// Shows where north is, and turns the map there.
final class CompassButton: UIButton {
    private let needle = CAShapeLayer(), tail = CAShapeLayer(), dial = CALayer(), plate = CALayer()

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        dial.frame = bounds
        plate.frame = bounds.insetBy(dx: 3, dy: 3)
        plate.cornerRadius = plate.bounds.width / 2
        plate.shadowOpacity = 0.25
        plate.shadowRadius = 3
        plate.shadowOffset = CGSize(width: 0, height: 1)
        layer.addSublayer(plate)
        for (part, tip, color) in [(needle, 9.0, UIColor.systemRed), (tail, 35.0, UIColor(white: 0.6, alpha: 1))] {
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 22, y: tip)); path.addLine(to: CGPoint(x: 27, y: 22)); path.addLine(to: CGPoint(x: 17, y: 22)); path.close()
            part.path = path.cgPath
            part.fillColor = color.cgColor
            dial.addSublayer(part)
        }
        layer.addSublayer(dial)
        accessibilityLabel = "Compass"
        accessibilityHint = "Turns north to the top"
    }

    required init?(coder: NSCoder) { fatalError() }

    var isNight = false {
        didSet { plate.backgroundColor = isNight ? UIColor(red: 0.17, green: 0.21, blue: 0.32, alpha: 0.95).cgColor : UIColor(white: 1, alpha: 0.9).cgColor }
    }

    func turn(to heading: Double) { dial.transform = CATransform3DMakeRotation(-heading * .pi / 180, 0, 0, 1) }
}

extension MountainMap {
    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var canvas: TrailMapCanvas
        private weak var view: MountainView?
        private var mountain: Mountain?
        private var loading: Task<Void, Never>?
        /// How much more the bars cover at the bottom than at the top. Follows slowly when a bar changes.
        private var shift = 0.0

        private let camera = SCNNode()
        private let terrain = Coordinator.material(Shader.terrainPlace, Shader.terrainLook)
        private let walls = Coordinator.material(Shader.wallPlace, Shader.wallLook)
        private let edges = Coordinator.material(Shader.linePlace, Shader.lineLook), runs = Coordinator.material(Shader.linePlace, Shader.lineLook)
        private let trees = Coordinator.material(Shader.treePlace, Shader.treeLook), park = Coordinator.material(Shader.parkPlace, Shader.parkLook), chairs = Coordinator.material(Shader.chairPlace, Shader.parkLook)
        private let lodges = Coordinator.material(Shader.lodgePlace, Shader.parkLook), carpets = Coordinator.material(Shader.carpetPlace, Shader.carpetLook)
        private let towers = Coordinator.material(Shader.linePlace, Shader.lineLook), glow = Coordinator.material(Shader.linePlace, Shader.lineLook)
        private let snowfall = Snowfall(), stars = Stars()
        /// From 0 by day to 1 at night.
        private var night = 0.0
        private var glowing: SCNNode?
        private var highlighted: TrailFeature.ID?

        private var eye = Eye()
        /// The height of the place in the middle. Follows the ground softly.
        private var middle = 0.0
        /// The view of the whole resort.
        private var whole = Eye()
        private var flight: Flight?
        /// The mountain grows out of the flat map when it opens.
        private var rise = 1.0
        private var fitted = -1
        private var focused = 0

        private struct Flight {
            let from: Eye, to: Eye
            let start: TimeInterval, lasting: TimeInterval
            var isRising = false
        }

        private var clock: CADisplayLink?
        private var lastTick = 0.0
        private let touches = TouchWatcher()
        private var active: Set<ObjectIdentifier> = []
        private var pinched = 1.0, turned = 0.0
        private var isTilting: Bool?
        /// When two fingers last turned, pinched or tilted the map.
        private var twoFingersAt = 0.0
        /// How fast the map still slides after a drag, in points per second.
        private var slide = CGPoint.zero
        private var dragged = CGPoint.zero

        private var me: PositionMarker?
        private var mine: SkierMarkerView?
        private var friends: [String: FriendMarker] = [:]
        private var friendViews: [String: SkierMarkerView] = [:]
        /// Everyone in 3D. Their views only hold what they're planning to do, and what VoiceOver reads.
        private var models: [String: SkierModel] = [:]
        /// How high above the ground everyone is, which changes at the ends of a lift.
        private var lifted: [String: Double] = [:]

        /// A name or height on the map.
        private struct Tag {
            let id: Int
            let image: (UIFont.Weight, Bool) -> UIImage
            let text: String?
            let place: Place
            let point: CLLocationCoordinate2D
            let priority: Float
            /// For heights, like in the flat map.
            let rank: Int?
            /// For a lodge, which has no name on the map. This is only where you can tap it, and what VoiceOver reads.
            var lodge: Int?
            /// A carpet's name goes below it, because it's wider than a line.
            var isCarpet = false
        }
        private var tags: [Tag] = []
        /// How heavy names are written at this zoom.
        private var weight = UIFont.Weight.semibold
        /// Whether they're written for the night.
        private var isDark = false
        private var shown: [Int: (view: UIImageView, level: Double, isWanted: Bool)] = [:]

        private var isDrawn: Bool?
        private var ink: Ink?
        private var spread: InkSpread?
        private var spreadSize = CGSize(width: 1, height: 1)

        /// The drawing or wiping that's going on.
        private struct Ink {
            let isWiping: Bool
            let startsAt: TimeInterval
            var lasting = MapInk.duration
            var played = 0.0
            var isBackwards = false
            var progress: Double { max(0, min(1, played / lasting)) }
        }

        /// How you're followed, showing about as much around you as the flat map.
        private static let close = 560.0, steep = 58.0, wholeTilt = 45.0
        /// Runs and lifts, and the white edge below them, in points at the usual zoom.
        private static let lineWidth = 2.6, edgeWidth = 4.6

        init(_ canvas: TrailMapCanvas) { self.canvas = canvas }

        // MARK: Setup

        func install(on view: MountainView) {
            self.view = view
            view.covered = canvas.covered
            view.coveredTop = canvas.coveredTop
            view.onLayout = { [weak self] in self?.laidOut() }
            view.compass.addTarget(self, action: #selector(turnNorth), for: .touchUpInside)
            let scene = SCNScene()
            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = Lens.view
            camera.camera?.projectionDirection = .vertical
            scene.rootNode.addChildNode(camera)
            scene.rootNode.addChildNode(snowfall.node)
            scene.rootNode.addChildNode(stars.node)
            view.scene.scene = scene
            view.scene.pointOfView = camera
            view.scene.antialiasingMode = .multisampling4X
            view.scene.preferredFramesPerSecond = 60
            night = canvas.isNight ? 1 : 0
            darken()

            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
            pan.maximumNumberOfTouches = 1
            let tilt = UIPanGestureRecognizer(target: self, action: #selector(tilted))
            tilt.minimumNumberOfTouches = 2
            tilt.maximumNumberOfTouches = 2
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
            doubleTap.numberOfTapsRequired = 2
            tap.require(toFail: doubleTap)
            let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(twoFingerTapped))
            twoFingerTap.numberOfTouchesRequired = 2
            view.addGestureRecognizer(MapHold(self))
            for gesture in [pan, tilt, UIPinchGestureRecognizer(target: self, action: #selector(pinchedMap)),
                            UIRotationGestureRecognizer(target: self, action: #selector(turnedMap)), tap, doubleTap, twoFingerTap, touches] {
                gesture.delegate = self
                view.addGestureRecognizer(gesture)
            }
            load()
        }

        /// Builds the model in the background, and then shows it with or without the photo.
        private func load() {
            guard let land = canvas.map.elevation else { return }
            let features = canvas.map.features, food = canvas.map.food, bearing = canvas.map.bearing, convention = canvas.map.convention, unit = canvas.unit
            struct Features: @unchecked Sendable { let all: [TrailFeature], food: [TrailFeature] }
            let box = Features(all: features, food: food)
            loading = Task { [weak self] in
                let mountain = await Task.detached(priority: .userInitiated) { Mountain(box.all, food: box.food, land, bearing: bearing, convention: convention, unit: unit) }.value
                guard let mountain, !Task.isCancelled, let self else { return }
                build(mountain)
                // A rough photo comes sooner, and then a sharp one takes its place.
                var photo: CGImage?
                for pixels in [1024.0, 4096] { photo = await addPhoto(mountain, pixels) ?? photo }
                if let photo { await plant(mountain, photo) }
            }
        }

        private func build(_ mountain: Mountain) {
            guard let view, let root = view.scene.scene?.rootNode, let device = view.scene.device else { return }
            self.mountain = mountain
            // A white edge keeps black runs readable, as on the flat map.
            edges.setValue(1, forKey: "isEdge")
            let model = mountain.model()
            let layers: [(SCNGeometry?, SCNMaterial, Int)] = [(model.ground, terrain, 0), (model.sides, walls, 0), (mountain.park, park, 1), (mountain.towers.geometry, towers, 2),
                                                             (mountain.runs.geometry, edges, 3), (mountain.runs.geometry, runs, 4),
                                                             (mountain.lifts.geometry, edges, 5), (mountain.lifts.geometry, runs, 6)]
            for (shape, material, order) in layers {
                guard let shape else { continue }
                shape.materials = [material]
                let node = SCNNode(geometry: shape)
                node.renderingOrder = order
                root.addChildNode(node)
            }
            if let shape = mountain.chairs.geometry, let cables = Self.texture(mountain.chairs, device) {
                shape.materials = [chairs]
                let node = SCNNode(geometry: shape), ground = mountain.ground
                // Its corners only have their place on the chair, and the shader moves them along the cable.
                node.boundingBox = (SCNVector3(-ground.wide / 2, -100, -ground.deep / 2), SCNVector3(ground.wide / 2, ground.top + 200, ground.deep / 2))
                node.renderingOrder = 7
                root.addChildNode(node)
                set(chairs, "cables", cables)
                chairs.setValue(SCNVector3(ground.wide, 0, ground.deep), forKey: "extent")
                chairs.setValue(0.0, forKey: "travel")
                hasChairs = true
            }
            if let shape = mountain.carpets.geometry {
                shape.materials = [carpets]
                let node = SCNNode(geometry: shape)
                node.renderingOrder = 7
                root.addChildNode(node)
                var (r, g, b) = (CGFloat(0), CGFloat(0), CGFloat(0))
                TrailStyle.lift.color.getRed(&r, green: &g, blue: &b, alpha: nil)
                carpets.setValue(SCNVector3(r, g, b), forKey: "base")
                carpets.setValue(0.0, forKey: "travel")
                hasCarpets = true
            }
            if let shape = mountain.lodges.geometry {
                shape.materials = [lodges]
                let node = SCNNode(geometry: shape), ground = mountain.ground
                // Its corners are around the lodge, and the shader puts them in their place.
                node.boundingBox = (SCNVector3(-ground.wide / 2, -100, -ground.deep / 2), SCNVector3(ground.wide / 2, ground.top + 200, ground.deep / 2))
                node.renderingOrder = 8
                root.addChildNode(node)
                lodges.setValue(SCNVector3(ground.wide, 0, ground.deep), forKey: "extent")
                lodges.setValue(-1.0, forKey: "chosen")
            }
            let blank = Self.texture([255, 255, 255, 255], 1, 1, .rgba8Unorm, device), none = Self.texture([0, 0, 0, 0], 1, 1, .rgba8Unorm, device)
            set(terrain, "photo", blank)
            set(terrain, "forest", none)
            set(terrain, "smooth", Self.texture(mountain.slopes.smooth, mountain.slopes.columns, mountain.slopes.rows, .r8Unorm, device) ?? none)
            set(terrain, "areas", mountain.areas(canvas.map.convention).flatMap { Self.texture($0, device) } ?? none)
            let interval = Double(canvas.unit.contourInterval), sun = canvas.map.bearing * .pi / 180
            // From the left and behind you in the usual view, so the slopes you look at are bright.
            let light = simd_normalize(Place(-0.75 * cos(sun) - 0.45 * sin(sun), 0.85, -0.75 * sin(sun) + 0.45 * cos(sun)))
            for (key, value) in ["hasPhoto": 0.0, "wooded": 0, "calm": 1, "dodge": SnowLook.usual, "interval": interval, "strongEvery": Double(canvas.unit.contoursPerIndex)] { terrain.setValue(value, forKey: key) }
            for material in [terrain, trees, park, chairs, lodges, carpets] { material.setValue(SCNVector3(light), forKey: "sun") }
            let all = Lamp.all(on: canvas.map)
            let lamps = Lamp.picture(all, on: mountain.ground).flatMap { Self.texture($0, device) } ?? none
            let glows = Lamp.picture(all, on: mountain.ground, wider: 2.4).flatMap { Self.texture($0, device) } ?? none
            for material in [terrain, trees] { set(material, "glows", glows) }
            for material in [terrain, trees, park, chairs, lodges, carpets] { set(material, "lamps", lamps) }
            trees.setValue(SCNVector3(mountain.ground.wide, 0, mountain.ground.deep), forKey: "extent")
            trees.setValue(0.0, forKey: "grown")
            terrain.setValue(SCNVector4(0, 0, 0, 0), forKey: "here")
            for (material, points, pull) in [(edges, Self.edgeWidth, 0.006), (runs, Self.lineWidth, 0.008), (towers, 1.6, 0.004), (glow, 10.0, 0.005)] {
                material.setValue(points, forKey: "points")
                material.setValue(pull, forKey: "pull")
                material.setValue(1.0, forKey: "strength")
            }
            glow.setValue(0.65, forKey: "strength")
            scatter()

            let ground = mountain.ground
            var id = 0
            tags = FeatureLabel.all(on: canvas.map).map { label in
                id += 1
                let p = MKMapPoint(label.coordinate)
                let named = canvas.map.features.first { $0.isLift && $0.name == label.title && $0.distance(to: p) < 1 }, isCarpet = named?.isCarpet == true
                var place = ground.place(p, up: 2)
                if named != nil, !isCarpet, let cable = mountain.cable(at: place) { place.y = cable }
                return Tag(id: id, image: { label.image($0, isNight: $1) }, text: label.title, place: place, point: label.coordinate, priority: label.priority, rank: nil, isCarpet: isCarpet)
            } + mountain.heightLabels.map { height in
                id += 1
                let label = HeightLabel(height, unit: canvas.unit)
                return Tag(id: id, image: { label.image($0, isNight: $1) }, text: nil, place: ground.place(height.point, up: 1), point: label.coordinate, priority: Float(100 + 40 * height.rank), rank: height.rank)
            } + mountain.lodges.all.indices.map { i in
                id += 1
                let lodge = mountain.lodges.all[i]
                return Tag(id: id, image: { _, _ in UIImage() }, text: ListFormatter.localizedString(byJoining: lodge.food.map(\.title)), place: lodge.root,
                           point: lodge.food[0].points[0].coordinate, priority: 10_000, rank: nil, lodge: i)
            }
            view.spinner.stopAnimating()
            begin()
        }

        private func begin() {
            guard let view, let mountain, view.bounds.width > 50, view.bounds.height > 50, fitted < 0 else { return }
            fitted = canvas.fitRequest
            focused = canvas.focusRequest
            isDrawn = canvas.isDrawn
            paint()
            view.coveredTop = canvas.coveredTop
            shift = view.lost - view.lostTop
            whole = overview(tilt: Self.wholeTilt)
            updatePeople()
            let goal = canvas.following ? following() ?? whole : whole
            // Starts like the flat map, and then the mountain grows out of it.
            eye = canvas.following && me != nil ? goal : overview(tilt: 0)
            eye.tilt = 0
            if UIAccessibility.isReduceMotionEnabled { eye = goal } else {
                rise = 0.02
                flight = Flight(from: eye, to: goal, start: CACurrentMediaTime() + 0.25, lasting: 1.9, isRising: true)
            }
            middle = mountain.ground.height(eye.x, eye.z) * rise
            update(canvas)
            place()
            view.scene.alpha = 0
            UIView.animate(withDuration: 0.3) { view.scene.alpha = 1 }
            startClock()
        }

        /// Apple's aerial photo of the ground, laid over the model. Without a signal the mountain stays plain snow.
        private func addPhoto(_ mountain: Mountain, _ pixels: Double) async -> CGImage? {
            let box = mountain.ground.box
            let options = MKMapSnapshotter.Options()
            options.mapRect = box
            let long = pixels / max(box.width, box.height)
            options.size = CGSize(width: (box.width * long).rounded(), height: (box.height * long).rounded())
            options.traitCollection = UITraitCollection { $0.displayScale = 1; $0.userInterfaceStyle = .light }
            options.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
            guard let shot = try? await MKMapSnapshotter(options: options).start(), let image = shot.image.cgImage,
                  !Task.isCancelled, let view, let device = view.scene.device else { return nil }
            let photo = await Task.detached(priority: .userInitiated) { (Self.texture(image, device), SnowLook.dodge(for: image)) }.value
            guard !Task.isCancelled, let texture = photo.0 else { return nil }
            set(terrain, "photo", texture)
            terrain.setValue(photo.1, forKey: "dodge")
            if view.credit.isHidden { photoSince = CACurrentMediaTime() }
            view.credit.isHidden = false
            startClock()
            return image
        }
        private var photoSince: TimeInterval?

        /// Lets trees grow where the photo shows them.
        private func plant(_ mountain: Mountain, _ photo: CGImage) async {
            let forest = await Task.detached(priority: .userInitiated) { Forest(photo, mountain.ground, mountain.slopes) }.value
            guard let forest, !Task.isCancelled, let view, let root = view.scene.scene?.rootNode, let device = view.scene.device else { return }
            set(terrain, "forest", Self.texture(forest.thick, forest.columns, forest.rows, .r8Unorm, device))
            for tile in forest.tiles {
                tile.geometry?.materials = [trees]
                root.addChildNode(tile)
            }
            if UIAccessibility.isReduceMotionEnabled { grow(1) } else { plantedAt = CACurrentMediaTime() }
            startClock()
        }
        private var plantedAt: TimeInterval?

        private func grow(_ part: Double) {
            trees.setValue(part, forKey: "grown")
            terrain.setValue(part, forKey: "wooded")
        }

        private func laidOut() {
            guard mountain != nil else { return }
            guard fitted >= 0 else { return begin() }
            whole = overview(tilt: Self.wholeTilt)
            place()
            // What covers the map has changed. The clock moves the middle there.
            startClock()
        }

        // MARK: Updates

        func update(_ new: TrailMapCanvas) {
            canvas = new
            snowfall.set(new.sky)
            guard let mountain, fitted >= 0 else { return }
            if view?.covered != new.covered || view?.coveredTop != new.coveredTop {
                view?.covered = new.covered
                view?.coveredTop = new.coveredTop
                view?.setNeedsLayout()
            }
            if isDrawn != new.isDrawn { changeInk() }
            // Everyone stays on the map until they're wiped off.
            if ink == nil || new.isDrawn { updatePeople() }
            if highlighted != new.selection?.id {
                highlighted = new.selection?.id
                glowing?.removeFromParentNode()
                glowing = nil
                lodges.setValue(Double(mountain.lodges.all.firstIndex { $0.food.contains { $0.id == highlighted } } ?? -1), forKey: "chosen")
                if let path = mountain.paths.first(where: { $0.feature.id == highlighted }) {
                    var line = Mountain.Ribbons()
                    line.add(path.line, UIColor(red: 1, green: 0.82, blue: 0, alpha: 1), on: mountain.ground)
                    if let shape = line.geometry {
                        shape.materials = [glow]
                        // Around a carpet, which is wider than a line.
                        glow.setValue(path.feature.isCarpet ? 20.0 : 10.0, forKey: "points")
                        let node = SCNNode(geometry: shape)
                        node.renderingOrder = 1
                        view?.scene.scene?.rootNode.addChildNode(node)
                        glowing = node
                    }
                }
            }
            if fitted != new.fitRequest {
                fitted = new.fitRequest
                fly(to: overview(tilt: eye.tilt > 20 ? eye.tilt : Self.wholeTilt, heading: eye.heading))
            }
            if focused != new.focusRequest {
                focused = new.focusRequest
                if let id = new.focus, let friend = friends[id] { fly(to: closeUp(friend.coordinate)) }
            }
            startClock()
        }

        private func updatePeople() {
            guard let view else { return }
            let now = Dictionary(canvas.friends.map { ($0.id, $0) }) { $1 }
            for id in friends.keys where now[id] == nil {
                friends[id] = nil
                friendViews.removeValue(forKey: id)?.removeFromSuperview()
                models.removeValue(forKey: id)?.node.removeFromParentNode()
                lifted[id] = nil
            }
            for (id, dot) in now {
                if let marker = friends[id] {
                    if marker.dot != dot { marker.move(to: dot, on: canvas.map) }
                } else {
                    let marker = FriendMarker(dot), shape = SkierMarkerView(annotation: nil, reuseIdentifier: nil)
                    if ink == nil { marker.arrival = 0 }
                    friends[id] = marker
                    friendViews[id] = shape
                    join(shape, id)
                }
            }
            if let fix = canvas.position {
                if let me { if me.fix != fix { me.move(to: fix) } } else {
                    me = PositionMarker(fix)
                    let shape = SkierMarkerView(annotation: nil, reuseIdentifier: nil)
                    shape.layer.zPosition = 1
                    mine = shape
                    join(shape, "me")
                }
            } else {
                me = nil
                mine?.removeFromSuperview()
                mine = nil
                models.removeValue(forKey: "me")?.node.removeFromParentNode()
                lifted["me"] = nil
            }
        }

        private func join(_ shape: SkierMarkerView, _ id: String) {
            shape.isModeled = true
            view?.people.addSubview(shape)
            let model = SkierModel()
            models[id] = model
            view?.scene.scene?.rootNode.addChildNode(model.node)
        }

        // MARK: Moving the camera

        private func lens(_ eye: Eye, middle: Double, rise: Double, shift: Double? = nil) -> Lens? {
            guard let view, let ground = mountain?.ground else { return nil }
            return Lens(eye, target: Place(eye.x, middle, eye.z), size: view.bounds.size, covered: shift ?? self.shift) {
                ground.contains($0, $1) ? ground.height($0, $1) * rise : -1000
            }
        }

        /// The whole resort, as big as fits.
        private func overview(tilt: Double, heading: Double? = nil) -> Eye {
            guard let view, let mountain else { return eye }
            let ground = mountain.ground, xs = mountain.outline.map(\.x), zs = mountain.outline.map(\.z)
            var eye = Eye(x: (xs.min()! + xs.max()!) / 2, z: (zs.min()! + zs.max()!) / 2, away: max(ground.wide, ground.deep) * 1.5,
                          heading: heading ?? canvas.map.bearing, tilt: tilt)
            let free = CGRect(x: 0, y: view.lostTop, width: view.bounds.width, height: view.bounds.height - view.lostTop - view.lost).insetBy(dx: 16, dy: 22)
            for _ in 0..<24 {
                let y = ground.height(eye.x, eye.z)
                guard let lens = lens(eye, middle: y, rise: 1, shift: view.lost - view.lostTop) else { break }
                let spots = mountain.outline.compactMap(lens.screen)
                guard spots.count == mountain.outline.count else { eye.away *= 1.4; continue }
                let left = spots.map(\.x).min()!, right = spots.map(\.x).max()!, top = spots.map(\.y).min()!, bottom = spots.map(\.y).max()!
                let middle = CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
                if let a = lens.level(middle, at: y, within: eye.away * 4), let b = lens.level(CGPoint(x: free.midX, y: free.midY), at: y, within: eye.away * 4) {
                    eye.x += a.x - b.x
                    eye.z += a.z - b.z
                }
                eye.away = max(300, eye.away * pow(max((right - left) / free.width, (bottom - top) / free.height), 0.9))
            }
            return eye
        }

        private func closeUp(_ c: CLLocationCoordinate2D) -> Eye {
            guard let ground = mountain?.ground else { return eye }
            let p = ground.place(MKMapPoint(c)), heading = eye.heading == 0 ? canvas.map.bearing : eye.heading, h = heading * .pi / 180
            // On slopes that face away the view is from higher up, so the mountain doesn't hide you.
            var tilt = Self.steep
            while tilt > 14 {
                let t = tilt * .pi / 180
                if !ground.hides(p + Place(0, 3, 0), from: p + Self.close * Place(-sin(t) * sin(h), cos(t), sin(t) * cos(h)), rise: 1) { break }
                tilt -= 4
            }
            return Eye(x: p.x, z: p.z, away: Self.close, heading: heading, tilt: tilt)
        }

        private func following() -> Eye? { me.map { closeUp($0.coordinate) } }

        private func fly(to goal: Eye, lasting: Double? = nil) {
            slide = .zero
            guard !UIAccessibility.isReduceMotionEnabled else { eye = goal; flight = nil; place(); return }
            // Longer for a longer way.
            let way = abs(log(goal.away / eye.away)) + hypot(goal.x - eye.x, goal.z - eye.z) / max(goal.away, eye.away)
            flight = Flight(from: eye, to: goal, start: CACurrentMediaTime(), lasting: lasting ?? min(1.5, 0.45 + way * 0.35))
            startClock()
        }

        private func limit() {
            guard let ground = mountain?.ground else { return }
            // The mountain ends half a mile around the runs, and so does the map.
            eye.away = max(160, min(whole.away * 1.35, eye.away))
            eye.tilt = max(0, min(80, eye.tilt))
            (eye.x, eye.z) = ground.inside(eye.x, eye.z)
        }

        // MARK: Every frame

        private func startClock() {
            guard fitted >= 0 else { return }
            isSettled = false
            if clock == nil {
                let link = CADisplayLink(target: Ticker { [weak self] in self?.tick($0) }, selector: #selector(Ticker.tick))
                link.add(to: .main, forMode: .common)
                clock = link
            }
            if clock?.isPaused == true { clock?.isPaused = false; lastTick = 0 }
        }

        func stop() {
            loading?.cancel()
            clock?.invalidate()
            clock = nil
        }

        private func tick(_ now: TimeInterval) {
            guard let view, let ground = mountain?.ground else { return }
            let passed = lastTick > 0 ? min(now - lastTick, 0.1) : 1.0 / 60
            lastTick = now
            var isBusy = false, isFast = !active.isEmpty
            for friend in friends.values where friend.isGliding || friend.arrival < 1 {
                friend.arrival = min(1, friend.arrival + passed / 0.8)
                _ = friend.glide(now)
                isBusy = isBusy || friend.isGliding || friend.arrival < 1
            }
            if let me, me.isGliding { me.glide(now); isBusy = isBusy || me.isGliding }
            if moveInk(now, passed) { isBusy = true }
            if getDark(passed) { isBusy = true }
            if let since = photoSince {
                let part = min(1, (now - since) / 0.6)
                terrain.setValue(part, forKey: "hasPhoto")
                if part >= 1 { photoSince = nil }
                isBusy = true
            }
            if let since = plantedAt {
                let part = min(1, (now - since) / 1.3)
                grow(part * part * (3 - 2 * part))
                if part >= 1 { plantedAt = nil }
                isBusy = true
            }
            if let flight {
                let t = max(0, min(1, (now - flight.start) / flight.lasting)), soft = t * t * (3 - 2 * t)
                eye = flight.from.going(to: flight.to, soft)
                if flight.isRising { rise = 0.02 + 0.98 * soft }
                if t >= 1 { self.flight = nil }
                isFast = true
            } else if canvas.following, ink == nil, !touches.isTouching, let goal = following() {
                // From far away it flies there. After that it keeps up with you.
                if hypot(goal.x - eye.x, goal.z - eye.z) > 250 || abs(log(eye.away / goal.away)) > 0.15 || abs(eye.tilt - goal.tilt) > 30 { fly(to: goal); isFast = true } else {
                    let share = 1 - exp(-passed / 0.2)
                    eye.x += (goal.x - eye.x) * share
                    eye.z += (goal.z - eye.z) * share
                    eye.tilt += (goal.tilt - eye.tilt) * (1 - exp(-passed / 0.9))
                    isBusy = isBusy || hypot(goal.x - eye.x, goal.z - eye.z) > 0.3 || abs(goal.tilt - eye.tilt) > 0.1
                }
            } else if hypot(slide.x, slide.y) > 12 {
                move(by: CGPoint(x: slide.x * passed, y: slide.y * passed), from: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
                let keep = exp(-passed / 0.28)
                slide = CGPoint(x: slide.x * keep, y: slide.y * keep)
                isFast = true
            }
            let goal = view.lost - view.lostTop
            if abs(goal - shift) > 0.3 { shift += (goal - shift) * (1 - exp(-passed / 0.25)); isBusy = true } else { shift = goal }
            let high = ground.height(eye.x, eye.z) * rise
            middle += (high - middle) * (rise < 1 ? 1 : 1 - exp(-passed / 0.25))
            if abs(high - middle) > 0.5 { isBusy = true }
            // While only the lifts move, everything else can stay.
            if isBusy || isFast || !isSettled {
                if place(passed) { isBusy = true }
                isSettled = !(isBusy || isFast)
            }
            let areLiftsRunning = runLifts(passed), areActing = act(), isSnowing = letItSnow(passed)
            // Gliding is smooth enough at 30, and easier on the battery.
            clock?.preferredFrameRateRange = isFast ? CAFrameRateRange(minimum: 40, maximum: 60, preferred: 60) : CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            if !(isBusy || isFast || areLiftsRunning || areActing || isSnowing) || view.window == nil { clock?.isPaused = true }
        }

        /// Night falls, or the day comes, in about 3 seconds while you watch.
        private func getDark(_ passed: TimeInterval) -> Bool {
            let goal = canvas.isNight ? 1.0 : 0
            guard night != goal else { return false }
            let step = UIAccessibility.isReduceMotionEnabled ? 1 : passed / 3
            night = night < goal ? min(goal, night + step) : max(goal, night - step)
            darken()
            return true
        }

        private func darken() {
            let level = night * night * (3 - 2 * night)
            view?.scene.scene?.background.contents = Self.sky(level)
            view?.isNight = night > 0.5
            for material in [terrain, walls, trees, park, chairs, lodges, carpets, edges, runs, towers, glow] { material.setValue(level, forKey: "night") }
            snowfall.night = level
        }

        /// This hour's snow and rain fall, whether or not the runs are drawn.
        private func letItSnow(_ passed: TimeInterval) -> Bool {
            guard let lens = lens(eye, middle: middle, rise: rise) else { return false }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            SCNTransaction.disableActions = true
            defer { SCNTransaction.commit() }
            return snowfall.move(passed, lens, eye, target: Place(eye.x, middle, eye.z), part: max(0, min(1, rise * 2 - 1)))
        }

        /// Arms and skis keep moving, unless you've asked your iPhone for less motion or to save power.
        private func act() -> Bool {
            guard !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
            let busy = models.values.filter(\.isActing)
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            SCNTransaction.disableActions = true
            busy.forEach { $0.act() }
            SCNTransaction.commit()
            return !busy.isEmpty
        }

        private var hasChairs = false, hasCarpets = false
        /// Everything but the lifts stands still.
        private var isSettled = false
        /// How many meters the lifts have moved, and how many seconds they've been running, for the carpets.
        private var travel = 0.0, running = 0.0

        /// Moves the chairs on. They stand still to save power, and if you've asked your iPhone for less motion.
        private func runLifts(_ passed: TimeInterval) -> Bool {
            guard hasChairs || hasCarpets, isDrawn != false || ink != nil, !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
            // From far away they'd seem to stand still at their real speed.
            travel += passed * 5 * max(1, min(10, eye.away / 900))
            running += passed
            if hasChairs { chairs.setValue(travel, forKey: "travel") }
            // Carpets are slower. Their pattern repeats every 6 meters, so the number can stay small.
            if hasCarpets { carpets.setValue((running * 1.6).truncatingRemainder(dividingBy: 6), forKey: "travel") }
            return true
        }

        /// Puts the camera, people and names where they belong. True while names still fade.
        @discardableResult
        private func place(_ passed: TimeInterval = 0) -> Bool {
            guard let view, let mountain, fitted >= 0, let lens = lens(eye, middle: middle, rise: rise) else { return false }
            let ground = mountain.ground, isFar = eye.away > Self.close * 1.6, calm = Calm.at(eye.away / lens.focal)
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            SCNTransaction.disableActions = true
            camera.simdTransform = lens.transform
            camera.camera?.zNear = max(3, eye.away * 0.015)
            let far = eye.away + (ground.wide + ground.deep + ground.top) * 2
            camera.camera?.zFar = far
            stars.show(night, around: lens.position, far: far)
            for material in [terrain, walls, trees, park, chairs, lodges, carpets, edges, runs, towers, glow] {
                material.setValue(rise, forKey: "rise")
                material.setValue(eye.away, forKey: "focus")
            }
            for material in [edges, runs, towers, glow] { material.setValue(0.5 / lens.focal, forKey: "perPoint") }
            carpets.setValue(0.5 / lens.focal * calm, forKey: "perPoint")
            edges.setValue(Self.edgeWidth * calm, forKey: "points")
            runs.setValue(Self.lineWidth * calm, forKey: "points")
            terrain.setValue(Calm.ground(calm), forKey: "calm")
            // From far away towers would only be clutter.
            towers.setValue(max(0, min(1, (3200 - eye.away) / 1200)), forKey: "strength")
            if let me, ink == nil, isDrawn != false, me.fix.horizontalAccuracy > 15 {
                let p = ground.place(MKMapPoint(me.coordinate))
                terrain.setValue(SCNVector4(p.x, p.z, me.fix.horizontalAccuracy, 1), forKey: "here")
            } else { terrain.setValue(SCNVector4(0, 0, 0, 0), forKey: "here") }
            SCNTransaction.commit()

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            view.compass.turn(to: eye.heading)
            var taken: [CGRect] = [], crowd: [(id: String, shape: SkierMarkerView, place: Place, slope: Double, far: Double)] = []
            func put(_ shape: SkierMarkerView, _ id: String, _ c: CLLocationCoordinate2D, _ activity: SkiActivity?) {
                var p = ground.place(MKMapPoint(c), up: 1)
                let up = activity == .lift ? (mountain.cable(at: p) ?? p.y) - p.y : 0
                let was = lifted[id] ?? up, next = passed > 0 ? was + (up - was) * (1 - exp(-passed / 0.3)) : was
                lifted[id] = next
                p.y = (p.y + next) * rise
                guard let spot = lens.screen(p), view.bounds.insetBy(dx: -80, dy: -80).contains(spot) else {
                    shape.isHidden = true
                    models[id]?.node.isHidden = true
                    return
                }
                shape.isHidden = false
                // Behind the mountain people still show, but faintly.
                if ground.hides(p, from: lens.position, rise: rise) { shape.alpha *= 0.6 }
                // Skis lie on the snow, up or down the slope.
                let way = ((shape.latest?.turn ?? 0) + eye.heading) * .pi / 180, step = Place(sin(way), 0, -cos(way)) * 7
                let rises = (ground.height(p.x + step.x, p.z + step.z) - ground.height(p.x - step.x, p.z - step.z)) * rise
                crowd.append((id, shape, p, atan2(rises, 14) * 180 / .pi, id == "me" ? 0 : length(p - lens.position)))
            }
            if let me, let mine {
                me.dress(mine, canvas, heading: eye.heading, isFar: isFar, veil: veil(at: me.coordinate))
                put(mine, "me", me.coordinate, isFar ? nil : canvas.activity)
            }
            for (id, friend) in friends {
                guard let shape = friendViews[id] else { continue }
                friend.dress(shape, heading: eye.heading, isFar: isFar, veil: veil(at: friend.coordinate))
                put(shape, id, friend.coordinate, isFar ? nil : friend.activity)
            }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            SCNTransaction.disableActions = true
            // You're in front of everyone, and closer friends are in front of others.
            for (rank, one) in crowd.sorted(by: { ($0.far, $0.id) < ($1.far, $1.id) }).enumerated() {
                guard let spot = lens.screen(one.place),
                      let middle = models[one.id]?.put(one.place, one.shape, lens, eye, near: max(3, eye.away * 0.015), rank: rank, slope: one.slope, passed: passed) else { continue }
                one.shape.center = middle
                if one.shape.alpha > 0.2 { taken.append(CGRect(x: middle.x - 14, y: middle.y - 14, width: 28, height: 28).union(CGRect(x: spot.x - 10, y: spot.y - 4, width: 20, height: 8))) }
            }
            SCNTransaction.commit()
            return placeNames(lens, mountain, taken, passed)
        }

        private func drop(_ tag: Tag, _ lens: Lens) -> CGFloat {
            guard tag.isCarpet else { return 0 }
            return 10 + 2.2 * lens.focal / max(1, length(Place(tag.place.x, tag.place.y * rise, tag.place.z) - lens.position))
        }

        /// Names and heights that fit without covering each other. More important ones win, and those already there.
        private func placeNames(_ lens: Lens, _ mountain: Mountain, _ people: [CGRect], _ passed: TimeInterval) -> Bool {
            guard let view else { return false }
            var taken = people, spots: [Int: CGPoint] = [:]
            let perPoint = eye.away / lens.focal
            let lowest = perPoint < ContourRenderer.closeUp * 0.6 ? 0 : perPoint < ContourRenderer.farOut * 0.6 ? 1 : 2
            let isBlank = isDrawn == false && ink == nil, screen = view.bounds.insetBy(dx: 4, dy: 4)
            // Smaller and lighter from far away, but no closer to each other than before.
            let calm = Calm.at(perPoint), small = Calm.size(calm), wanted = Calm.weight(calm)
            if weight != wanted || isDark != (night > 0.5) {
                weight = wanted
                isDark = night > 0.5
                for (id, was) in shown where tags[id - 1].lodge == nil {
                    was.view.image = tags[id - 1].image(weight, isDark)
                    was.view.bounds.size = was.view.image?.size ?? .zero
                }
            }
            if !isBlank {
                var close: [(tag: Tag, spot: CGPoint, rank: Float)] = []
                for tag in tags where tag.rank ?? 9 >= lowest {
                    guard abs(tag.place.x - eye.x) + abs(tag.place.z - eye.z) < eye.away * 4 else { continue }
                    let p = Place(tag.place.x, tag.place.y * rise, tag.place.z)
                    guard let spot = lens.screen(p), screen.contains(spot), length(p - lens.position) < eye.away * 3 else { continue }
                    close.append((tag, spot, tag.priority + (shown[tag.id]?.isWanted == true ? 250 : 0)))
                }
                close.sort { $0.rank > $1.rank }
                for (tag, middle, _) in close {
                    var size = shown[tag.id]?.view.bounds.size ?? .zero, spot = CGPoint(x: middle.x, y: middle.y + drop(tag, lens))
                    if let lodge = tag.lodge {
                        // About as big as it looks, and no name goes over it.
                        let away = length(Place(tag.place.x, tag.place.y * rise, tag.place.z) - lens.position)
                        let scale = Lodges.scale(away: away)
                        guard scale < mountain.lodges.all[lodge].limit * 1.05 else { continue }
                        let wide = Lodges.wide * scale / away * lens.focal
                        size = CGSize(width: wide * 0.8, height: wide * 0.7)
                        spot.y -= wide * 0.3
                    } else if shown[tag.id] == nil { size = tag.image(weight, isDark).size }
                    let box = CGRect(x: spot.x - size.width / 2, y: spot.y - size.height / 2, width: size.width, height: size.height)
                    guard tag.lodge != nil || !taken.contains(where: { box.insetBy(dx: -3, dy: -2).intersects($0) }),
                          !mountain.ground.hides(Place(tag.place.x, (tag.place.y + 3) * rise, tag.place.z), from: lens.position, rise: rise) else { continue }
                    taken.append(box)
                    spots[tag.id] = spot
                    if tag.lodge != nil { shown[tag.id]?.view.bounds.size = size }
                    if shown[tag.id] == nil {
                        let label = UIImageView(image: tag.lodge == nil ? tag.image(weight, isDark) : nil)
                        label.bounds.size = size
                        if tag.lodge != nil { label.accessibilityTraits = .button }
                        label.isAccessibilityElement = tag.text != nil
                        label.accessibilityLabel = tag.text
                        view.names.addSubview(label)
                        shown[tag.id] = (label, 0, true)
                    }
                }
            }
            var isFading = false
            for (id, was) in shown {
                let tag = tags[id - 1], spot = spots[id]
                let level = max(0, min(1, was.level + (spot == nil ? -1 : 1) * passed / 0.2))
                guard level > 0 || spot != nil else {
                    was.view.removeFromSuperview()
                    shown[id] = nil
                    continue
                }
                shown[id] = (was.view, level, spot != nil)
                isFading = isFading || level < 1
                was.view.alpha = level * veil(at: tag.point)
                if tag.lodge == nil { was.view.transform = small }
                if let at = spot ?? lens.screen(Place(tag.place.x, tag.place.y * rise, tag.place.z)).map({ CGPoint(x: $0.x, y: $0.y + drop(tag, lens)) }) { was.view.center = at }
            }
            return isFading
        }

        // MARK: Drawing and wiping

        /// New places to begin at.
        private func scatter() {
            guard let mountain, let device = view?.scene.device else { return }
            let ground = mountain.ground, scale = 620 / max(ground.wide, ground.deep)
            spreadSize = CGSize(width: ground.wide * scale, height: ground.deep * scale)
            let new = InkSpread(spreadSize, over: mountain.outline.map { spot($0.x, $0.z) })
            spread = new
            let texture = Self.texture(new.picture.bytes, new.picture.columns, new.picture.rows, .r8Unorm, device)
            for material in [terrain, park, chairs, lodges, carpets, edges, runs, towers, glow] { set(material, "spread", texture) }
        }

        private func spot(_ x: Double, _ z: Double) -> CGPoint {
            guard let ground = mountain?.ground else { return .zero }
            return CGPoint(x: (x / ground.wide + 0.5) * spreadSize.width, y: (z / ground.deep + 0.5) * spreadSize.height)
        }

        private func changeInk() {
            isDrawn = canvas.isDrawn
            if ink != nil { ink?.isBackwards.toggle(); return }
            guard view?.window != nil, UIApplication.shared.applicationState == .active else { return paint() }
            scatter()
            let isPlain = UIAccessibility.isReduceMotionEnabled
            // Shows the whole resort for it.
            let goal = overview(tilt: Self.wholeTilt)
            let isThere = hypot(goal.x - eye.x, goal.z - eye.z) < goal.away * 0.03 && abs(log(goal.away / eye.away)) < 0.03 && abs(goal.tilt - eye.tilt) < 3
            if !isThere { fly(to: goal, lasting: 1.2) }
            ink = Ink(isWiping: !canvas.isDrawn, startsAt: CACurrentMediaTime() + (isThere || isPlain ? 0 : 1.2), lasting: isPlain ? 0.8 : MapInk.duration)
            paint()
        }

        private func moveInk(_ now: TimeInterval, _ passed: TimeInterval) -> Bool {
            guard var next = ink else { return false }
            guard now >= next.startsAt || next.isBackwards else { return true }
            next.played += next.isBackwards ? -passed : passed
            ink = next
            if next.played < 0 || next.played > next.lasting {
                ink = nil
                updatePeople()
            }
            paint()
            return true
        }

        /// Tells the shaders how much of the map shows.
        private func paint() {
            let progress = ink?.progress ?? (isDrawn == false ? 0 : 1), isWiping = ink?.isWiping ?? false
            for material in [terrain, park, chairs, lodges, carpets, edges, runs, towers, glow] {
                material.setValue(progress, forKey: "progress")
                material.setValue(isWiping ? 1 : 0, forKey: "isWiping")
            }
            trees.setValue(isWiping ? 1 - progress : progress, forKey: "drawn")
        }

        /// How strongly a name or person shows right now.
        private func veil(at c: CLLocationCoordinate2D) -> Double {
            guard let ink, let spread, let ground = mountain?.ground else { return isDrawn == false ? 0 : 1 }
            let p = ground.place(MKMapPoint(c)), strength = InkSpread.strength(spread.time(at: spot(p.x, p.z)), ink.progress)
            return ink.isWiping ? 1 - strength : strength
        }

        // MARK: Touch

        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }

        private func began(_ gesture: UIGestureRecognizer) {
            active.insert(ObjectIdentifier(gesture))
            if flight?.isRising == true { rise = 1 }
            flight = nil
            slide = .zero
            if canvas.following { canvas.following = false }
            startClock()
        }

        private func ended(_ gesture: UIGestureRecognizer) {
            active.remove(ObjectIdentifier(gesture))
            if canvas.following { canvas.following = false }
            if active.isEmpty { canvas.onHandsOff() }
        }

        /// Keeps the ground under your finger.
        private func move(by way: CGPoint, from p: CGPoint) {
            guard let lens = lens(eye, middle: middle, rise: rise) else { return }
            let limit = eye.away * 3.5
            if let a = lens.level(p, at: middle, within: limit), let b = lens.level(CGPoint(x: p.x + way.x, y: p.y + way.y), at: middle, within: limit) {
                eye.x += a.x - b.x
                eye.z += a.z - b.z
            } else {
                // Near the horizon.
                let h = eye.heading * .pi / 180, scale = eye.away * 2 / lens.focal
                eye.x += (-cos(h) * way.x + sin(h) * way.y) * scale
                eye.z += (-sin(h) * way.x - cos(h) * way.y) * scale
            }
            self.limit()
        }

        @objc private func panned(_ gesture: UIPanGestureRecognizer) {
            guard let view else { return }
            switch gesture.state {
            case .began: began(gesture); dragged = .zero
            case .changed:
                let way = gesture.translation(in: view), at = gesture.location(in: view), step = CGPoint(x: way.x - dragged.x, y: way.y - dragged.y)
                dragged = way
                move(by: step, from: CGPoint(x: at.x - step.x, y: at.y - step.y))
            case .ended, .cancelled, .failed:
                if gesture.state == .ended, !UIAccessibility.isReduceMotionEnabled { slide = gesture.velocity(in: view) }
                ended(gesture)
            default: break
            }
            startClock()
        }

        @objc private func pinchedMap(_ gesture: UIPinchGestureRecognizer) {
            guard let view else { return }
            switch gesture.state {
            case .began: began(gesture); pinched = gesture.scale
            case .changed:
                // While tilting, fingers never stay exactly as far apart.
                guard isTilting != true, gesture.numberOfTouches > 1 else { pinched = gesture.scale; return }
                twoFingersAt = CACurrentMediaTime()
                let p = gesture.location(in: view), before = lens(eye, middle: middle, rise: rise)?.level(p, at: middle, within: eye.away * 3.5)
                eye.away *= pinched / max(gesture.scale, 0.01)
                pinched = gesture.scale
                limit()
                if let before, let after = lens(eye, middle: middle, rise: rise)?.level(p, at: middle, within: eye.away * 3.5) {
                    eye.x += before.x - after.x
                    eye.z += before.z - after.z
                    limit()
                }
            case .ended, .cancelled, .failed: ended(gesture)
            default: break
            }
            startClock()
        }

        @objc private func turnedMap(_ gesture: UIRotationGestureRecognizer) {
            switch gesture.state {
            case .began: began(gesture); turned = gesture.rotation
            case .changed:
                twoFingersAt = CACurrentMediaTime()
                if isTilting != true { eye.heading -= (gesture.rotation - turned) * 180 / .pi }
                turned = gesture.rotation
            case .ended, .cancelled, .failed: ended(gesture)
            default: break
            }
            startClock()
        }

        /// Two fingers up or down tilt the view, but only when they don't pinch or turn.
        @objc private func tilted(_ gesture: UIPanGestureRecognizer) {
            guard let view else { return }
            switch gesture.state {
            case .began:
                let way = gesture.velocity(in: view)
                isTilting = abs(way.y) > abs(way.x) * 1.5 && active.isEmpty
                began(gesture)
                dragged = gesture.translation(in: view)
            case .changed:
                let way = gesture.translation(in: view), step = CGPoint(x: way.x - dragged.x, y: way.y - dragged.y)
                dragged = way
                twoFingersAt = CACurrentMediaTime()
                if isTilting == true { eye.tilt -= step.y * 0.22; limit() } else if gesture.numberOfTouches > 1 { move(by: step, from: gesture.location(in: view)) }
            case .ended, .cancelled, .failed: isTilting = nil; ended(gesture)
            default: break
            }
            startClock()
        }

        @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) { zoom(0.5, gesture) }
        @objc private func twoFingerTapped(_ gesture: UITapGestureRecognizer) {
            // A quick turn around a spot also looks like a tap.
            if CACurrentMediaTime() - twoFingersAt > 0.5 { zoom(2, gesture) }
        }

        private func zoom(_ times: Double, _ gesture: UIGestureRecognizer) {
            guard let view, flight?.isRising != true else { return }
            began(gesture)
            let now = eye
            if times < 1, let p = lens(eye, middle: middle, rise: rise)?.level(gesture.location(in: view), at: middle, within: eye.away * 3.5) {
                eye.x += (p.x - eye.x) * (1 - times)
                eye.z += (p.z - eye.z) * (1 - times)
            }
            eye.away *= times
            limit()
            let goal = eye
            eye = now
            fly(to: goal, lasting: 0.35)
            ended(gesture)
        }

        @objc private func turnNorth() {
            var goal = flight?.to ?? eye
            goal.heading = 0
            fly(to: goal, lasting: 0.6)
            canvas.onHandsOff()
        }

        /// Selects the run or lift you see there, and not one behind the mountain.
        @objc private func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view, let mountain, let lens = lens(eye, middle: middle, rise: rise) else { return }
            // Nothing to pick where nothing shows.
            if ink != nil || isDrawn == false { canvas.selection = nil; return }
            let tap = gesture.location(in: view)
            // Lodges are small, so they go before the runs around them.
            let near = shown.compactMap { id, box -> (lodge: Int, away: Double)? in
                guard let lodge = tags[id - 1].lodge, box.isWanted else { return nil }
                let away = hypot(box.view.center.x - tap.x, box.view.center.y - tap.y)
                return away < max(20, box.view.bounds.width * 0.6) ? (lodge, Double(away)) : nil
            }
            if let lodge = near.min(by: { $0.away < $1.away })?.lodge {
                // Tapping again shows the next place in the same lodge.
                let food = mountain.lodges.all[lodge].food, now = food.firstIndex { $0.id == canvas.selection?.id }
                canvas.selection = food[now.map { ($0 + 1) % food.count } ?? 0]
                return
            }
            var hits: [(feature: TrailFeature, away: Double, place: Place)] = []
            for path in mountain.paths where !path.feature.isArea {
                var best: (Double, Place)?, last: CGPoint?
                for p in path.line {
                    guard let s = lens.screen(p) else { last = nil; continue }
                    let a = last ?? s, dx = s.x - a.x, dy = s.y - a.y, long = dx * dx + dy * dy
                    let t = long > 0 ? max(0, min(1, ((tap.x - a.x) * dx + (tap.y - a.y) * dy) / long)) : 0
                    let away = hypot(tap.x - a.x - t * dx, tap.y - a.y - t * dy)
                    if away < best?.0 ?? 22 { best = (Double(away), p) }
                    last = s
                }
                if let best { hits.append((path.feature, best.0, best.1)) }
            }
            hits.sort { $0.away < $1.away }
            if let hit = hits.first(where: { !mountain.ground.hides($0.place + Place(0, 2, 0), from: lens.position, rise: 1) }) { canvas.selection = hit.feature; return }
            canvas.selection = ground(at: tap, lens, mountain.ground).flatMap { p in
                let here = mountain.ground.mapPoint(p.x, p.z)
                return canvas.map.features.first { $0.isArea && $0.distance(to: here) == 0 }
            }
        }

        /// The ground you see at a point on screen.
        private func ground(at p: CGPoint, _ lens: Lens, _ ground: Ground) -> Place? {
            let way = lens.ray(p)
            var far = 0.0
            for _ in 0..<400 {
                let q = lens.position + way * far, above = q.y - ground.height(q.x, q.z)
                if far > 0, !ground.contains(q.x, q.z), q.y < 0 { return nil }
                if ground.contains(q.x, q.z), above < 2 { return q }
                far += max(4, above * 0.4)
                if far > eye.away * 6 { return nil }
            }
            return nil
        }

        // MARK: Materials

        private func set(_ material: SCNMaterial, _ key: String, _ texture: MTLTexture?) {
            guard let texture else { return }
            material.setValue(SCNMaterialProperty(contents: texture), forKey: key)
        }

        private static func material(_ place: String, _ look: String) -> SCNMaterial {
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.isDoubleSided = true
            // Lines lie over each other in the order they're drawn in.
            material.writesToDepthBuffer = place != Shader.linePlace
            material.shaderModifiers = [.geometry: place, .fragment: look]
            return material
        }

        nonisolated private static func texture(_ bytes: [UInt8], _ wide: Int, _ high: Int, _ format: MTLPixelFormat, _ device: MTLDevice) -> MTLTexture? {
            let kind = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: wide, height: high, mipmapped: false)
            let texture = device.makeTexture(descriptor: kind)
            texture?.replace(region: MTLRegionMake2D(0, 0, wide, high), mipmapLevel: 0, withBytes: bytes, bytesPerRow: wide * (format == .r8Unorm ? 1 : 4))
            return texture
        }

        private static func texture(_ chairs: Chairs, _ device: MTLDevice) -> MTLTexture? {
            guard chairs.rows > 0 else { return nil }
            let kind = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: Chairs.samples, height: chairs.rows, mipmapped: false)
            let texture = device.makeTexture(descriptor: kind)
            texture?.replace(region: MTLRegionMake2D(0, 0, Chairs.samples, chairs.rows), mipmapLevel: 0, withBytes: chairs.cables, bytesPerRow: Chairs.samples * 16)
            return texture
        }

        /// The shaders mix colors the way the flat map does, so they get them unchanged.
        nonisolated private static func texture(_ image: CGImage, _ device: MTLDevice) -> MTLTexture? {
            try? MTKTextureLoader(device: device).newTexture(cgImage: image, options: [.SRGB: false, .generateMipmaps: true, .allocateMipmaps: true])
        }

        private static func sky(_ night: Double) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 8, height: 512)).image { context in
                let day = [SIMD3(0.62, 0.78, 0.94), SIMD3(0.86, 0.92, 0.98), SIMD3(0.95, 0.97, 0.99)], dark = [SIMD3(0.02, 0.04, 0.10), SIMD3(0.05, 0.08, 0.17), SIMD3(0.09, 0.13, 0.24)]
                let colors = zip(day, dark).map { a, b in
                    let c = a + (b - a) * night
                    return UIColor(red: c.x, green: c.y, blue: c.z, alpha: 1)
                }
                guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: [0, 0.35, 1]) else { return }
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 512), options: [])
            }
        }
    }
}

/// What the graphics chip runs. Colors are mixed as they look on screen, and turned into light at the very end.
private enum Shader {
    static let terrainPlace = """
    #pragma arguments
    float rise;
    #pragma varyings
    float2 spot;
    float2 land;
    float2 flat;
    float3 up;
    float far;
    #pragma body
    _geometry.position.y *= rise;
    out.up = normalize(float3(_geometry.normal.x * rise, _geometry.normal.y, _geometry.normal.z * rise));
    out.spot = _geometry.texcoords[0];
    out.land = _geometry.texcoords[1];
    out.flat = _geometry.position.xz;
    out.far = -(scn_node.modelViewTransform * _geometry.position).z;
    """

    static let terrainLook = """
    #pragma arguments
    texture2d<float, access::sample> photo;
    texture2d<float, access::sample> areas;
    texture2d<float, access::sample> spread;
    texture2d<float, access::sample> smooth;
    texture2d<float, access::sample> forest;
    float hasPhoto;
    float wooded;
    float dodge;
    float interval;
    float strongEvery;
    float calm;
    float progress;
    float isWiping;
    float focus;
    float3 sun;
    float4 here;
    texture2d<float, access::sample> lamps;
    texture2d<float, access::sample> glows;
    float night;
    #pragma declaration
    // One line wherever the value passes a whole number, as wide on screen from every distance.
    float skiLine(float value, float width, float most) {
        float per = max(fwidth(value), 1e-5);
        float away = abs(fract(value - 0.5) - 0.5) / per;
        return (1.0 - smoothstep(width - 0.6, width + 0.6, away)) * (1.0 - smoothstep(most * 0.45, most, per));
    }
    #pragma body
    constexpr sampler sharp(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);
    constexpr sampler soft(filter::linear, address::clamp_to_edge);
    float3 snow = float3(0.965, 0.98, 1.0);
    float3 c = photo.sample(sharp, in.spot).rgb;
    float gray = min(1.0, dot(c, float3(0.30, 0.59, 0.11)) / (1.0 - dodge));
    c = mix(float3(gray), float3(0.96, 0.98, 1.0), 0.25);
    c = mix(snow, c, hasPhoto);
    // White ground under the trees, and runs of smooth snow.
    c = mix(c, float3(0.86, 0.90, 0.94), forest.sample(soft, in.spot).r * wooded * 0.85);
    c = mix(c, snow, smooth.sample(soft, in.spot).r * 0.92);
    float lit = smoothstep(-0.15, 0.95, dot(normalize(in.up), sun));

    float time = clamp((progress * 1.3 - spread.sample(soft, in.spot).r) / 0.3, 0.0, 1.0);
    float ink = time * time * (3.0 - 2.0 * time);
    ink = isWiping > 0.5 ? 1.0 - ink : ink;
    // At night the snow is dark blue, with the light of a few lamps on it. They come on with the runs.
    float3 dark = mix(float3(0.09, 0.12, 0.21), float3(0.21, 0.26, 0.40), lit) + mix(lamps.sample(soft, in.spot).rgb, glows.sample(soft, in.spot).rgb, smoothstep(1500.0, 7000.0, focus)) * ink * (0.75 + 0.25 * lit);
    c *= mix(mix(float3(0.74, 0.81, 0.91), float3(1.03), lit), min(dark, 1.0), night);
    // On snow the runs stay almost white.
    float4 tint = areas.sample(soft, in.spot) * ink * 0.4 * (1.0 - 0.5 * night);
    c = c * (1.0 - tint.a) + tint.rgb;
    float level = in.land.y / interval + 0.013;
    float line = max(skiLine(level, 1.1 * calm, 0.30) * 0.5, skiLine(level / strongEvery, 2.0 * calm, 0.20) * 0.85) * calm;
    c = mix(c, mix(float3(0.50, 0.33, 0.17), float3(0.58, 0.52, 0.54), night), line * in.land.x * ink * (1.0 - 0.45 * night));

    if (here.w > 0.5) {
        float away = distance(in.flat, here.xy);
        float edge = 1.0 - smoothstep(0.0, 2.0 * fwidth(away), abs(away - here.z));
        c = mix(c, float3(0.0, 0.48, 1.0), max(away < here.z ? 0.12 : 0.0, edge * 0.4));
    }
    c = mix(c, mix(float3(0.88, 0.93, 0.98), float3(0.09, 0.13, 0.24), night), smoothstep(focus * 2.5, focus * 12.0, in.far) * 0.7);
    _output.color = float4(pow(max(c, 0.0), float3(2.2)), 1.0);
    """

    /// Every tree is two cones of branches, made from its place, its size and the number of each corner. Far away there are fewer but bigger ones.
    static let treePlace = """
    #pragma arguments
    float rise;
    float grown;
    float3 extent;
    #pragma varyings
    float2 spot;
    float3 up;
    float level;
    float shade;
    float far;
    #pragma body
    float k = _geometry.texcoords[0].x, rank = _geometry.texcoords[0].y, tall = _geometry.texcoords[1].x;
    float3 root = float3(_geometry.position.x, _geometry.position.y * rise, _geometry.position.z);
    float away = max(-(scn_node.modelViewTransform * float4(root, 1.0)).z, 1.0);
    float keep = clamp(1500.0 / away, 0.2, 1.0);
    float size = tall * clamp((keep * 1.08 - rank) / 0.08, 0.0, 1.0) * rsqrt(keep) * grown * smoothstep(0.1, 1.0, rise);
    float tier = k > 5.5 ? 1.0 : 0.0, n = k - tier * 6.0;
    bool isTip = n > 4.5;
    float turn = n * 1.2566 + rank * 40.0 + tier * 0.63;
    float wide = isTip ? 0.0 : (tier > 0.5 ? 0.20 : 0.29), high = tier > 0.5 ? (isTip ? 1.0 : 0.42) : (isTip ? 0.72 : 0.04);
    _geometry.position = float4(root + float3(cos(turn) * wide, high, sin(turn) * wide) * size, 1.0);
    out.up = isTip ? float3(0.0, 1.0, 0.0) : normalize(float3(cos(turn), 0.45, sin(turn)));
    out.level = isTip ? (tier > 0.5 ? 1.0 : 0.62) : (tier > 0.5 ? 0.34 : 0.0);
    out.shade = 0.92 + 0.16 * fract(rank * 13.7);
    out.spot = root.xz / extent.xz + 0.5;
    out.far = away;
    """

    static let treeLook = """
    #pragma arguments
    texture2d<float, access::sample> lamps;
    texture2d<float, access::sample> glows;
    float drawn;
    float night;
    float focus;
    float3 sun;
    #pragma body
    constexpr sampler soft(filter::linear, address::clamp_to_edge);
    float3 c = mix(float3(0.33, 0.43, 0.42), float3(0.95, 0.97, 0.99), smoothstep(0.2, 1.0, in.level));
    c *= in.shade * (0.80 + 0.26 * clamp(dot(normalize(in.up), sun), -0.4, 1.0));
    c *= mix(float3(1.0), min(float3(0.21, 0.26, 0.40) + mix(lamps.sample(soft, in.spot).rgb, glows.sample(soft, in.spot).rgb, smoothstep(1500.0, 7000.0, focus)) * drawn * 0.8, 1.0), night);
    c = mix(c, mix(float3(0.88, 0.93, 0.98), float3(0.09, 0.13, 0.24), night), smoothstep(focus * 2.5, focus * 12.0, in.far) * 0.7);
    _output.color = float4(pow(clamp(c, 0.0, 1.0), float3(2.2)), 1.0);
    """

    /// Jumps and rails look a little bigger from far away.
    static let parkPlace = """
    #pragma arguments
    float rise;
    #pragma varyings
    float2 spot;
    float3 tint;
    float3 up;
    #pragma body
    float3 root = float3(_geometry.texcoords[1].x, _geometry.texcoords[2].x, _geometry.texcoords[1].y);
    float3 shape = _geometry.position.xyz - root;
    root.y *= rise;
    float away = max(-(scn_node.modelViewTransform * float4(root, 1.0)).z, 1.0);
    _geometry.position = float4(root + shape * clamp(away / 900.0, 1.0, 2.2) * smoothstep(0.1, 1.0, rise), 1.0);
    out.spot = _geometry.texcoords[0];
    out.tint = _geometry.color.rgb;
    out.up = _geometry.normal;
    """

    /// Chairs, cabins and tow bars go up on the right and come down on the other side. They get smaller where they turn around.
    static let chairPlace = """
    #pragma arguments
    texture2d<float, access::sample> cables;
    float rise;
    float travel;
    float3 extent;
    #pragma varyings
    float2 spot;
    float3 tint;
    float3 up;
    #pragma body
    uint row = uint(_geometry.texcoords[0].x + 0.5);
    float round = _geometry.texcoords[1].x, side = _geometry.texcoords[1].y, apart = _geometry.texcoords[2].x, rank = _geometry.texcoords[2].y;
    float turn = fract(_geometry.texcoords[0].y + travel * cables.read(uint2(0, row)).w / round);
    bool isDown = turn > 0.5;
    float along = isDown ? 2.0 - 2.0 * turn : 2.0 * turn;
    float size = 1.0;
    if (side == 0.0) { size = smoothstep(0.0, 14.0, min(along, 1.0 - along) * round * 0.5); } else { along = along * along * (3.0 - 2.0 * along); }
    float at = along * 511.0;
    uint i = min(uint(at), 510u);
    float3 a = cables.read(uint2(i, row)).xyz, b = cables.read(uint2(i + 1, row)).xyz;
    float3 root = mix(a, b, at - float(i));
    root.y *= rise;
    float2 flat = normalize(b.xz - a.xz + float2(1e-5, 0.0));
    if (isDown && side == 0.0) { flat = -flat; }
    float3 way = float3(flat.x, 0.0, flat.y), right = float3(-flat.y, 0.0, flat.x);
    float away = max(-(scn_node.modelViewTransform * float4(root, 1.0)).z, 1.0);
    float keep = clamp(2600.0 / away, 0.3, 1.0);
    // Trams are big already, so they grow less.
    float big = pow(1.0 + pow(away / (side == 0.0 ? 900.0 : 1200.0), 2.7), 1.0 / 3.0);
    size *= big * clamp((keep * 1.1 - rank) / 0.1, 0.0, 1.0) * smoothstep(0.1, 1.0, rise);
    float3 shape = _geometry.position.xyz;
    // From far away they sit on the line instead of hanging below it, where the ground would hide them.
    shape.z += (1.0 - 1.0 / big) * 3.6;
    float3 grip = root + right * apart * big * (side == 0.0 ? 1.0 : side);
    float4 v = scn_node.modelViewTransform * float4(grip, 1.0);
    // They hang straight down on the screen too. Near its edges the lens would make them lean.
    float3 hang = (scn_node.modelViewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz;
    hang.x = hang.z * v.x / min(v.z, -1.0);
    v.xyz += ((scn_node.modelViewTransform * float4(way * shape.x + right * shape.y, 0.0)).xyz + hang * shape.z) * size;
    v.xyz *= 0.988;
    _geometry.position = scn_node.inverseModelViewTransform * v;
    out.spot = root.xz / extent.xz + 0.5;
    out.tint = _geometry.color.rgb;
    out.up = way * _geometry.normal.x + right * _geometry.normal.y + float3(0.0, 1.0, 0.0) * _geometry.normal.z;
    """

    static let parkLook = """
    #pragma arguments
    texture2d<float, access::sample> spread;
    texture2d<float, access::sample> lamps;
    float night;
    float progress;
    float isWiping;
    float3 sun;
    #pragma body
    constexpr sampler soft(filter::linear, address::clamp_to_edge);
    float time = clamp((progress * 1.3 - spread.sample(soft, in.spot).r) / 0.3, 0.0, 1.0);
    if ((isWiping > 0.5 ? 1.0 - time : time) < 0.5) { discard_fragment(); }
    // At night windows shine by themselves, and everything else only near a lamp.
    float shines = smoothstep(1.15, 1.35, max(in.tint.r, max(in.tint.g, in.tint.b)));
    float3 light = mix(min(float3(0.36, 0.41, 0.54) + lamps.sample(soft, in.spot).rgb * 0.8, 1.0), float3(1.0), max(shines, 1.0 - night));
    float3 c = in.tint * (0.72 + 0.34 * clamp(dot(normalize(in.up), sun), 0.0, 1.0)) * light;
    _output.color = float4(pow(clamp(c, 0.0, 1.0), float3(2.2)), 1.0);
    """

    static let wallPlace = """
    #pragma arguments
    float rise;
    #pragma varyings
    float2 side;
    #pragma body
    _geometry.position.y *= rise;
    out.side = _geometry.texcoords[0];
    """

    /// Lodges, chairs, cabins and trams grow by the same rule as you zoom out: slower than the map shrinks, so they still get smaller on screen
    /// and keep their proportions. Less important lodges make room for others.
    static let lodgePlace = """
    #pragma arguments
    float rise;
    float chosen;
    float3 extent;
    #pragma varyings
    float2 spot;
    float3 tint;
    float3 up;
    #pragma body
    float3 root = float3(_geometry.texcoords[0].x, _geometry.texcoords[1].x * rise, _geometry.texcoords[0].y);
    float limit = _geometry.texcoords[1].y;
    bool isChosen = abs(_geometry.texcoords[2].x - chosen) < 0.5;
    float away = max(-(scn_node.modelViewTransform * float4(root, 1.0)).z, 1.0);
    float big = 0.7 * pow(1.0 + pow(away / 1300.0, 2.7), 1.0 / 3.0);
    float size = big * (1.0 - smoothstep(limit, limit * 1.1, big)) * (isChosen ? 1.35 : 1.0) * smoothstep(0.1, 1.0, rise);
    float4 v = scn_node.modelViewTransform * float4(root + _geometry.position.xyz * size, 1.0);
    v.xyz *= 0.985;
    _geometry.position = scn_node.inverseModelViewTransform * v;
    out.spot = root.xz / extent.xz + 0.5;
    out.tint = _geometry.color.rgb * (isChosen ? float3(1.12, 1.04, 0.86) : float3(1.0));
    out.up = _geometry.normal;
    """

    /// A belt on the snow, a little narrower than a chair, and from far away as wide as a line.
    static let carpetPlace = """
    #pragma arguments
    float rise;
    float perPoint;
    #pragma varyings
    float2 spot;
    float2 part;
    float across;
    float big;
    float3 up;
    #pragma body
    float3 root = _geometry.position.xyz;
    root.y *= rise;
    float away = max(-(scn_node.modelViewTransform * float4(root, 1.0)).z, 1.0);
    float big = pow(1.0 + pow(1.9 * away * perPoint * 2.0 / 1.8, 3.0), 1.0 / 3.0);
    float2 tip = _geometry.texcoords[3];
    float3 up = float3(tip.x, sqrt(max(0.0, 1.0 - dot(tip, tip))), tip.y);
    float3 p = root + (_geometry.normal * _geometry.texcoords[1].x + up * _geometry.texcoords[1].y) * 1.8 * big;
    float4 v = scn_node.modelViewTransform * float4(p, 1.0);
    v.xyz *= 0.99;
    _geometry.position = scn_node.inverseModelViewTransform * v;
    out.spot = _geometry.texcoords[0];
    out.part = _geometry.texcoords[2];
    out.across = _geometry.texcoords[1].x;
    out.big = big;
    out.up = up;
    """

    /// Arrows that slide up the hill, with a light stripe along each edge. From far away it's plain.
    static let carpetLook = """
    #pragma arguments
    texture2d<float, access::sample> spread;
    texture2d<float, access::sample> lamps;
    float night;
    float progress;
    float isWiping;
    float travel;
    float3 base;
    float3 sun;
    #pragma body
    constexpr sampler soft(filter::linear, address::clamp_to_edge);
    float time = clamp((progress * 1.3 - spread.sample(soft, in.spot).r) / 0.3, 0.0, 1.0);
    if ((isWiping > 0.5 ? 1.0 - time : time) < 0.5) { discard_fragment(); }
    float3 c = base;
    if (in.part.y < 0.5) {
        float a = abs(in.across), near = 1.0 - smoothstep(1.3, 2.0, in.big);
        float turn = fract((in.part.x - travel + a * 1.3) / 3.0), blur = max(fwidth(in.part.x) / 3.0, 0.01);
        float arrow = smoothstep(0.0, blur, turn) * (1.0 - smoothstep(0.42, 0.42 + blur, turn)) * (1.0 - smoothstep(0.68, 0.72, a));
        float stripe = smoothstep(0.78, 0.81, a) * (1.0 - smoothstep(0.90, 0.93, a));
        c = mix(c, float3(0.86, 0.74, 0.96), arrow * near * 0.75);
        c = mix(c, float3(0.99, 0.95, 0.86), stripe * near);
        c *= 0.80 + 0.28 * clamp(dot(normalize(in.up), sun), 0.0, 1.0);
    } else { c = in.part.y < 1.5 ? float3(0.62, 0.58, 0.72) : float3(0.38, 0.33, 0.50); }
    c *= mix(float3(1.0), min(float3(0.50, 0.52, 0.62) + lamps.sample(soft, in.spot).rgb * 0.8, 1.0), night);
    _output.color = float4(pow(clamp(c, 0.0, 1.0), float3(2.2)), 1.0);
    """

    static let wallLook = """
    #pragma arguments
    float night;
    #pragma body
    float3 c = mix(float3(0.80, 0.86, 0.93), float3(0.66, 0.74, 0.84), in.side.y) * in.side.x;
    c *= mix(float3(1.0), float3(0.17, 0.21, 0.33), night);
    _output.color = float4(pow(c, float3(2.2)), 1.0);
    """

    /// Turns every line toward you, makes it as wide as it should be on screen, and moves it a little nearer, out of the snow.
    static let linePlace = """
    #pragma arguments
    float rise;
    float points;
    float perPoint;
    float pull;
    float focus;
    #pragma varyings
    float2 spot;
    float3 tint;
    #pragma body
    float4 p = _geometry.position;
    p.y *= rise;
    float3 way = _geometry.normal;
    way.y *= rise;
    float3 v = (scn_node.modelViewTransform * p).xyz;
    float3 t = (scn_node.modelViewTransform * float4(way, 0.0)).xyz;
    float far = max(-v.z, 1.0);
    float2 d = t.xy * far + v.xy * t.z;
    float size = length(d);
    d = size > 1e-4 ? d / size : float2(1.0, 0.0);
    v.xy += float2(-d.y, d.x) * _geometry.texcoords[1].x * points * perPoint * far * clamp(sqrt(focus / far), 0.55, 1.3);
    v *= 1.0 - pull;
    _geometry.position = scn_node.inverseModelViewTransform * float4(v, 1.0);
    out.spot = _geometry.texcoords[0];
    out.tint = _geometry.color.rgb;
    """

    static let lineLook = """
    #pragma arguments
    texture2d<float, access::sample> spread;
    float progress;
    float isWiping;
    float strength;
    float isEdge;
    float night;
    #pragma transparent
    #pragma body
    constexpr sampler soft(filter::linear, address::clamp_to_edge);
    float time = clamp((progress * 1.3 - spread.sample(soft, in.spot).r) / 0.3, 0.0, 1.0);
    float ink = time * time * (3.0 - 2.0 * time);
    float a = (isWiping > 0.5 ? 1.0 - ink : ink) * strength;
    // On dark snow colors are a little lighter and the white edge is dimmed, so black runs still show.
    float3 tint = in.tint + (1.0 - in.tint) * 0.22 * night * smoothstep(0.10, 0.20, max(in.tint.r, max(in.tint.g, in.tint.b)));
    float3 edge = mix(float3(1.0), float3(0.50, 0.57, 0.70), night);
    _output.color = float4(pow(isEdge > 0.5 ? edge : tint, float3(2.2)) * a, a);
    """
}
