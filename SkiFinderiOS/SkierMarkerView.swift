import UIKit
import MapKit

/// A skier on the map: their avatar, acting out what they're doing. The avatar's middle is their exact position,
/// except on a lift, where that's the spot on the line they hang from. Zoomed out, only the avatar's circle is left.
final class SkierMarkerView: MKAnnotationView {
    private struct Shown: Equatable {
        var look: SkierLook
        var activity: SkiActivity?
        var isMe: Bool
        var isFar: Bool
        var still: Bool
    }

    /// What to show in 3D, and where they're going in degrees from the top of the screen.
    struct Latest {
        var look: SkierLook
        var activity: SkiActivity?
        var isMe: Bool
        var moving: Bool
        var isFar: Bool
        var turn: Double
    }
    private(set) var latest: Latest?
    /// On the 3D map a `SkierModel` is drawn instead, and only the plan is left here. Its middle is the middle of the avatar then.
    var isModeled = false { didSet { art.isHidden = isModeled } }

    private static let side: CGFloat = 120, face: CGFloat = 40
    /// Everything is drawn at a comfortable size and shown smaller, so the avatar is 26 points across.
    static let scale = 0.65
    private static let steel = UIColor(red: 0.27, green: 0.31, blue: 0.38, alpha: 1)

    private let art = CALayer()
    /// Everything that swings or shakes.
    private let figure = CALayer()
    /// Turns to where the skier is going. Its top is the front.
    private let travel = CALayer()
    private let arrow = CAShapeLayer()
    /// Their plan, above the avatar.
    private let bubble = CALayer()
    private var plan: SkierPlan.Kind?
    private var shown: Shown?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        displayPriority = .required
        collisionMode = .none
        isEnabled = false
        isAccessibilityElement = true
        let box = bounds
        art.frame = box
        art.transform = CATransform3DMakeScale(Self.scale, Self.scale, 1)
        layer.addSublayer(art)
        for part in [travel, figure] {
            part.frame = box
            art.addSublayer(part)
        }
        let tip = UIBezierPath()
        tip.move(to: CGPoint(x: 60, y: 27)); tip.addLine(to: CGPoint(x: 68, y: 37)); tip.addLine(to: CGPoint(x: 52, y: 37)); tip.close()
        arrow.path = tip.cgPath
        arrow.fillColor = UIColor.systemBlue.cgColor
        travel.addSublayer(arrow)
        layer.addSublayer(bubble)
        bubble.anchorPoint = CGPoint(x: 0.5, y: 1)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// No names or heights on the map, to keep avatars small. Names are in FriendsBar, and your height is above the map.
    func show(_ look: SkierLook, activity: SkiActivity?, plan: SkierPlan.Kind?, isMe: Bool, moving: Bool, isFar: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Zoomed out it's a plain circle. A call for help stays, and other plans are still in FriendsBar.
        let activity = isFar ? nil : activity, plan = isFar && plan != .help ? nil : plan
        latest = Latest(look: look, activity: activity, isMe: isMe, moving: moving, isFar: isFar, turn: latest?.turn ?? 0)
        arrow.isHidden = isFar || !(isMe && moving && activity != .lift && activity != .stopped)
        // Clear of the rod on the lift line, the board or skis in the air, or the arrow.
        bubble.position = CGPoint(x: 60, y: activity == .lift ? 52 : activity == .stopped ? 38 : 39)
        if isModeled { bubble.position.y = activity == .lift ? (look.sport == .snowboard ? 32 : 21) : activity == .stopped ? 33 : 39 }
        if self.plan != plan { self.plan = plan; drawBubble(plan) }
        if isModeled { return }
        let new = Shown(look: look, activity: activity, isMe: isMe, isFar: isFar, still: UIAccessibility.isReduceMotionEnabled)
        guard new != shown else { return }
        let zoomed = shown.map { $0.isFar != isFar } ?? false
        shown = new
        rebuild(new)
        guard zoomed, !new.still else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.25
        figure.add(fade, forKey: "zoom")
    }

    /// Points the arrow. In degrees, clockwise from the top of the screen.
    func turn(to degrees: Double) {
        latest?.turn = degrees
        if isModeled { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        travel.transform = CATransform3DMakeRotation(degrees * .pi / 180, 0, 0, 1)
        CATransaction.commit()
    }

    // MARK: Drawing

    private func rebuild(_ s: Shown) {
        figure.removeAllAnimations()
        figure.sublayers?.forEach { $0.removeFromSuperlayer() }
        figure.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        figure.position = CGPoint(x: 60, y: 60)
        switch s.activity {
        case .riding: s.look.sport == .snowboard ? carve(s) : ride(s)
        case .lift: hang(s)
        case .stopped: fall(s)
        case nil: figure.addSublayer(avatar(s.look, isMe: s.isMe))
        }
    }

    /// On skis, with small hands swinging the poles.
    private func ride(_ s: Shown) {
        // One ski in front of the other, no lower than the poles.
        for (x, y) in [(3.0, 83.5), (-3, 88)] {
            let boot = UIBezierPath()
            boot.move(to: CGPoint(x: 60 + x * 2, y: 77)); boot.addLine(to: CGPoint(x: 60 + x * 2, y: y - 1.5))
            let ski = UIBezierPath()
            ski.move(to: CGPoint(x: 42 + x, y: y)); ski.addLine(to: CGPoint(x: 78 + x, y: y))
            for (path, tint, width) in [(boot, UIColor.white, 5.5), (ski, .white, 5.4), (boot, Self.steel, 3.2), (ski, s.look.color, 2.8)] { figure.addSublayer(line(path, tint, width)) }
        }
        for side in [-1.0, 1] {
            // Arm, mitten and pole, swinging from the shoulder.
            let arm = limb(at: CGPoint(x: 60 + side * 17, y: 63))
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: 60 + side * x, y: y) }
            let pole = UIBezierPath()
            pole.move(to: at(27, 58)); pole.addLine(to: at(33, 90))
            pole.move(to: at(28.5, 86)); pole.addLine(to: at(36, 84.5))
            let sleeve = UIBezierPath()
            sleeve.move(to: at(16, 63)); sleeve.addLine(to: at(27, 65))
            arm.addSublayer(line(pole, .white, 4.5))
            arm.addSublayer(line(pole, Self.steel, 2.2))
            arm.addSublayer(line(sleeve, .white, 7))
            arm.addSublayer(line(sleeve, s.look.color, 4.5))
            arm.addSublayer(mitten(at(28, 65), s.look.color))
            figure.addSublayer(arm)
            if !s.still { swing(arm, 13, every: 0.55, offset: side > 0 ? 0.275 : 0) }
        }
        figure.addSublayer(avatar(s.look, isMe: s.isMe))
        if !s.still { swing(figure, 4, every: 1.1) }
    }

    /// On a snowboard: no poles, arms out for balance, leaning from edge to edge.
    private func carve(_ s: Shown) {
        // Everything leans around the board.
        let body = limb(at: CGPoint(x: 60, y: 88))
        body.addSublayer(board(at: 86, tipsUp: true, color: s.look.color))
        for side in [-1.0, 1] {
            let arm = limb(at: CGPoint(x: 60 + side * 17, y: 60))
            let sleeve = UIBezierPath()
            sleeve.move(to: CGPoint(x: 60 + side * 16, y: 60)); sleeve.addLine(to: CGPoint(x: 60 + side * 27, y: 54))
            arm.addSublayer(line(sleeve, .white, 7))
            arm.addSublayer(line(sleeve, s.look.color, 4.5))
            arm.addSublayer(mitten(CGPoint(x: 60 + side * 28, y: 53), s.look.color))
            body.addSublayer(arm)
            if !s.still { swing(arm, 16, every: 0.8, offset: side > 0 ? 0.4 : 0) }
        }
        body.addSublayer(avatar(s.look, isMe: s.isMe))
        figure.addSublayer(body)
        if !s.still { swing(body, 13, every: 1.6) }
    }

    /// A small snowboard with its two straps, under the rider or, after a fall, above.
    private func board(at y: Double, tipsUp: Bool, color: UIColor) -> CALayer {
        let layer = CALayer(), way = tipsUp ? -1.0 : 1
        let straps = UIBezierPath()
        for x in [52.0, 68] { straps.move(to: CGPoint(x: x, y: y + way * 8.5)); straps.addLine(to: CGPoint(x: x, y: y + way * 2.5)) }
        let deck = deck(at: y, half: 22, curl: way * 3.5)
        for (path, tint, width) in [(straps, UIColor.white, 6.0), (deck, .white, 7.5), (straps, Self.steel, 3.5), (deck, color, 4.5)] { layer.addSublayer(line(path, tint, width)) }
        return layer
    }

    /// A snowboard from the side. The tips curl toward the rider.
    private func deck(at y: Double, half: Double, curl: Double) -> UIBezierPath {
        let deck = UIBezierPath()
        deck.move(to: CGPoint(x: 60 - half, y: y + curl))
        deck.addQuadCurve(to: CGPoint(x: 66 - half, y: y), controlPoint: CGPoint(x: 62 - half, y: y))
        deck.addLine(to: CGPoint(x: 54 + half, y: y))
        deck.addQuadCurve(to: CGPoint(x: 60 + half, y: y + curl), controlPoint: CGPoint(x: 58 + half, y: y))
        return deck
    }

    /// Two small skis, crossed in the air after a fall.
    private func crossedSkis(color: UIColor) -> CALayer {
        let layer = CALayer()
        for side in [-1.0, 1] {
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: 60 + side * x, y: y) }
            let boot = UIBezierPath()
            boot.move(to: at(7, 43)); boot.addLine(to: at(6, 37))
            let ski = UIBezierPath()
            ski.move(to: at(-17, 26)); ski.addLine(to: at(19, 40))
            // The tip.
            ski.addQuadCurve(to: at(24, 40), controlPoint: at(22, 41.5))
            for (path, tint, width) in [(boot, UIColor.white, 5.5), (ski, .white, 5.6), (boot, Self.steel, 3.2), (ski, color, 3)] { layer.addSublayer(line(path, tint, width)) }
        }
        return layer
    }

    /// On a lift: hanging below its line, which is where the marker's exact position is. Skiers hold on to a straight rod
    /// on the line, and snowboarders to their board.
    private func hang(_ s: Shown) {
        let isBoard = s.look.sport == .snowboard, face = isBoard ? 92.0 : 111
        // Hands and shoulders. Skiers have one hand above the other.
        let hands = isBoard ? [CGPoint(x: 44, y: 60), CGPoint(x: 76, y: 60)] : [CGPoint(x: 60, y: 87), CGPoint(x: 60, y: 78)]
        if isBoard {
            // Bigger than underfoot, so it's still a snowboard with two hands on it.
            let deck = deck(at: 60, half: 34, curl: 5)
            figure.addSublayer(line(deck, .white, 11))
            figure.addSublayer(line(deck, s.look.color, 7.5))
        } else {
            // One straight rod, from just above the line. The basket sticks out below.
            let pole = UIBezierPath()
            pole.move(to: CGPoint(x: 60, y: 141)); pole.addLine(to: CGPoint(x: 60, y: 57))
            pole.move(to: CGPoint(x: 55, y: 136)); pole.addLine(to: CGPoint(x: 65, y: 136))
            figure.addSublayer(line(pole, .white, 6))
            figure.addSublayer(line(pole, Self.steel, 3.2))
        }
        // Both arms up, and the rest dangles.
        let body = limb(at: CGPoint(x: 60, y: 60))
        for (side, hand) in zip([-1.0, 1], hands) {
            let sleeve = UIBezierPath()
            sleeve.move(to: CGPoint(x: 60 + side * 14, y: face - 10)); sleeve.addLine(to: hand)
            body.addSublayer(line(sleeve, .white, 7))
            body.addSublayer(line(sleeve, s.look.color, 4.5))
        }
        body.addSublayer(avatar(s.look, isMe: s.isMe, at: CGPoint(x: 60, y: face)))
        for hand in hands { body.addSublayer(mitten(hand, s.look.color)) }
        // It all hangs straight down, without swinging.
        figure.addSublayer(body)
    }

    private func fall(_ s: Shown) {
        // Upside down, with a small board or skis still strapped on, up in the air.
        let body = limb(at: CGPoint(x: 60, y: 60))
        body.addSublayer(s.look.sport == .snowboard ? board(at: 34.5, tipsUp: false, color: s.look.color) : crossedSkis(color: s.look.color))
        let head = avatar(s.look, isMe: s.isMe)
        head.transform = CATransform3DMakeRotation(.pi, 0, 0, 1)
        body.addSublayer(head)
        figure.addSublayer(body)
        // Stuck head first in the snow.
        let snow = CAShapeLayer()
        let pile = UIBezierPath()
        pile.move(to: CGPoint(x: 38, y: 82))
        pile.addCurve(to: CGPoint(x: 60, y: 74), controlPoint1: CGPoint(x: 41, y: 74), controlPoint2: CGPoint(x: 52, y: 76))
        pile.addCurve(to: CGPoint(x: 82, y: 82), controlPoint1: CGPoint(x: 68, y: 72), controlPoint2: CGPoint(x: 79, y: 74))
        pile.close()
        snow.path = pile.cgPath
        snow.fillColor = UIColor.white.cgColor
        snow.strokeColor = UIColor(red: 0.6, green: 0.75, blue: 0.92, alpha: 1).cgColor
        snow.lineWidth = 1.5
        snow.lineJoin = .round
        figure.addSublayer(snow)
        guard !s.still else { return }
        // Wiggles to get out.
        swing(body, 9, every: 0.9)
    }

    private func avatar(_ look: SkierLook, isMe: Bool, at middle: CGPoint = CGPoint(x: 60, y: 60)) -> CALayer {
        let side = Self.face, image = Self.face(look, isMe: isMe)
        let layer = CALayer()
        layer.frame = CGRect(x: middle.x - side / 2 - 4, y: middle.y - side / 2 - 4, width: side + 8, height: side + 8)
        layer.contents = image.cgImage
        layer.contentsScale = image.scale
        return layer
    }

    /// The round avatar, with 4 units of room around it for its shadow.
    static func face(_ look: SkierLook, isMe: Bool, pixelsPerUnit: CGFloat? = nil) -> UIImage {
        let side = face, format = UIGraphicsImageRendererFormat.preferred()
        if let pixelsPerUnit { format.scale = pixelsPerUnit }
        return UIGraphicsImageRenderer(size: CGSize(width: side + 8, height: side + 8), format: format).image { c in
            let context = c.cgContext
            let circle = CGRect(x: 4, y: 4, width: side, height: side), inside = circle.insetBy(dx: 2.5, dy: 2.5)
            context.setShadow(offset: .zero, blur: 3, color: UIColor(white: 0, alpha: 0.4).cgColor)
            // A blue ring tells you from your friends.
            context.setFillColor((isMe ? UIColor.systemBlue : .white).cgColor)
            context.fillEllipse(in: circle)
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setFillColor(look.color.cgColor)
            context.fillEllipse(in: inside)
            if let photo = look.photo {
                context.addEllipse(in: inside)
                context.clip()
                photo.draw(in: inside)
            } else if let face = UIImage(systemName: look.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.45, weight: .semibold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                face.draw(at: CGPoint(x: circle.midX - face.size.width / 2, y: circle.midY - face.size.height / 2))
            }
        }
    }

    private func drawBubble(_ plan: SkierPlan.Kind?) {
        bubble.removeAllAnimations()
        guard let plan else { bubble.contents = nil; return }
        let text = NSAttributedString(string: plan.short, attributes: [.font: UIFont.systemFont(ofSize: 11.5, weight: .bold), .foregroundColor: UIColor.white])
        let icon = UIImage(systemName: plan.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        let size = text.size(), wide = icon?.size.width ?? 0
        let body = CGRect(x: 2, y: 2, width: ceil(size.width + wide) + 18, height: 21)
        let image = UIGraphicsImageRenderer(size: CGSize(width: body.width + 4, height: body.height + 9)).image { _ in
            let shape = UIBezierPath(roundedRect: body, cornerRadius: body.height / 2)
            let tail = UIBezierPath()
            tail.move(to: CGPoint(x: body.midX - 5, y: body.maxY - 1)); tail.addLine(to: CGPoint(x: body.midX, y: body.maxY + 5)); tail.addLine(to: CGPoint(x: body.midX + 5, y: body.maxY - 1))
            UIColor.white.setStroke()
            for path in [shape, tail] { path.lineWidth = 3; path.lineJoinStyle = .round; path.stroke() }
            plan.color.setFill()
            shape.fill()
            tail.fill()
            icon?.draw(at: CGPoint(x: body.minX + 7, y: body.midY - (icon?.size.height ?? 0) / 2))
            text.draw(at: CGPoint(x: body.minX + 11 + wide, y: body.midY - size.height / 2))
        }
        bubble.contents = image.cgImage
        bubble.contentsScale = image.scale
        bubble.bounds = CGRect(origin: .zero, size: image.size)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.1
        pop.toValue = 1
        pop.damping = 9
        pop.stiffness = 220
        pop.duration = pop.settlingDuration
        bubble.add(pop, forKey: "pop")
        guard plan == .help else { return }
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        pulse.values = [1, 1.18, 1]
        pulse.beginTime = bubble.convertTime(CACurrentMediaTime(), from: nil) + pop.duration
        run(pulse, on: bubble, every: 0.9, offset: 0)
    }

    /// As large as the marker, turning around `joint`.
    private func limb(at joint: CGPoint) -> CALayer {
        let layer = CALayer()
        layer.bounds = bounds
        layer.anchorPoint = CGPoint(x: joint.x / Self.side, y: joint.y / Self.side)
        layer.position = joint
        return layer
    }

    private func mitten(_ center: CGPoint, _ color: UIColor) -> CALayer {
        let layer = CAShapeLayer()
        layer.path = UIBezierPath(ovalIn: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)).cgPath
        layer.fillColor = color.cgColor
        layer.strokeColor = UIColor.white.cgColor
        layer.lineWidth = 1.5
        return layer
    }

    private func line(_ path: UIBezierPath, _ color: UIColor, _ width: Double) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.path = path.cgPath
        layer.fillColor = nil
        layer.strokeColor = color.cgColor
        layer.lineWidth = width
        layer.lineCap = .round
        layer.lineJoin = .round
        return layer
    }

    private func swing(_ layer: CALayer, _ degrees: Double, every seconds: Double, offset: Double = 0, from start: Double = 0) {
        let turn = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        turn.values = [0, 1, 0, -1, 0].map { ($0 * degrees + start) * .pi / 180 }
        turn.calculationMode = .cubic
        run(turn, on: layer, every: seconds, offset: offset)
    }

    private func run(_ animation: CAAnimation, on layer: CALayer, every seconds: Double, offset: Double) {
        animation.duration = seconds
        animation.timeOffset = offset
        animation.repeatCount = .infinity
        // Otherwise it ends when the app leaves the screen.
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: "act")
    }
}
