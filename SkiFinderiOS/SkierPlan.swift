import SwiftUI
import CoreLocation
import UserNotifications

/// What you tell your friends at the resort you're about to do.
struct SkierPlan: Equatable {
    /// The names are part of what's stored in iCloud.
    enum Kind: String, CaseIterable, Identifiable {
        case food, rest, home, toilet, help
        var id: Self { self }

        /// In the list, after "I'm planning to".
        var title: String {
            switch self {
            case .food: "Get food"
            case .rest: "Rest"
            case .home: "Head home"
            case .toilet: "Use the toilet"
            case .help: "Need help"
            }
        }
        /// On the map.
        var short: String {
            switch self {
            case .food: "Food"
            case .rest: "Rest"
            case .home: "Home"
            case .toilet: "Toilet"
            case .help: "Help!"
            }
        }
        /// After a friend's name.
        var news: String {
            switch self {
            case .food: "is getting food"
            case .rest: "is taking a rest"
            case .home: "is heading home"
            case .toilet: "is going to the toilet"
            case .help: "needs help"
            }
        }
        var symbol: String {
            switch self {
            case .food: "fork.knife"
            case .rest: "cup.and.saucer.fill"
            case .home: "house.fill"
            case .toilet: "toilet.fill"
            case .help: "exclamationmark.triangle.fill"
            }
        }
        var color: UIColor {
            switch self {
            case .food: .systemOrange
            case .rest: .systemIndigo
            case .home: .systemGreen
            case .toilet: .systemTeal
            case .help: .systemRed
            }
        }
    }

    var kind: Kind
    var at: Date

    /// Plans end by themselves. A call for help stays until it's cleared or tracking stops.
    static let lasts: TimeInterval = 30 * 60

    func isCurrent(_ now: Date = Date()) -> Bool { kind == .help || now.timeIntervalSince(at) < Self.lasts }

    /// One text field in iCloud, such as "food 1798745000".
    var code: String { "\(kind.rawValue) \(Int(at.timeIntervalSince1970))" }

    init(_ kind: Kind, at: Date = Date()) {
        self.kind = kind
        self.at = at
    }

    init?(code: String) {
        let parts = code.split(separator: " ")
        guard parts.count == 2, let kind = Kind(rawValue: String(parts[0])), let seconds = Double(parts[1]) else { return nil }
        self.init(kind, at: min(Date(timeIntervalSince1970: seconds), Date()))
    }
}

// MARK: Notifications

/// Tells you when a friend on your map shares a plan. SkiFinder keeps running while it tracks you, also with the
/// iPhone in your pocket, so it can make these notifications itself.
@MainActor
final class PlanNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PlanNotifier()

    private var center: UNUserNotificationCenter { .current() }
    /// The last plan of each friend you've been told about, so it's said only once, also after a restart.
    private var told: [String: String] = UserDefaults.standard.dictionary(forKey: "toldPlans") as? [String: String] ?? [:]
    private var asked = false

    func start() { center.delegate = self }

    /// iOS asks only the first time.
    func askPermission() {
        guard !asked else { return }
        asked = true
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func update(_ friends: [Friend], from here: CLLocationCoordinate2D?, now: Date = Date()) {
        var changed = false
        for friend in friends {
            let plan = friend.presence?.plan
            guard told[friend.id] != plan?.code else { continue }
            told[friend.id] = plan?.code
            changed = true
            // They changed their mind, or it's over.
            guard let plan, let name = friend.profile?.name else { center.removeDeliveredNotifications(withIdentifiers: [friend.id]); continue }
            // Old news, from before you got here.
            guard plan.kind == .help || now.timeIntervalSince(plan.at) < 10 * 60 else { continue }
            let content = UNMutableNotificationContent()
            content.title = "\(name) \(plan.kind.news)"
            content.body = Self.place(of: friend, from: here)
            content.sound = .default
            content.userInfo = ["friend": friend.id]
            center.add(UNNotificationRequest(identifier: friend.id, content: content, trigger: nil))
        }
        if changed { UserDefaults.standard.set(told, forKey: "toldPlans") }
    }

    /// "Near Hogsback Express, 0.3 mi from you"
    private static func place(of friend: Friend, from here: CLLocationCoordinate2D?) -> String {
        guard let presence = friend.presence, let there = presence.coordinate else { return "" }
        let entry = TrailMaps.entries.first { $0.file == presence.resort }
        var parts: [String] = []
        if let near = entry.flatMap(TrailMaps.map)?.nearest(to: there, where: { $0.name != nil }), near.meters < 200, let name = near.feature.name {
            parts.append("Near \(name)")
        } else if let entry { parts.append("At \(entry.name)") }
        if let here {
            let meters = CLLocation(latitude: here.latitude, longitude: here.longitude).distance(from: CLLocation(latitude: there.latitude, longitude: there.longitude))
            let unit = UserDefaults.standard.string(forKey: "distanceUnit").flatMap(DistanceUnit.init) ?? .miles
            let distance = switch unit {
            case .miles: meters < 300 ? "\(Int(meters * 3.28084 / 50) * 50 + 50) ft" : String(format: "%.1f mi", meters / 1609.344)
            case .kilometers: meters < 1000 ? "\(Int(meters / 20) * 20 + 20) m" : String(format: "%.1f km", meters / 1000)
            }
            parts.append("\(distance) from you")
        }
        return parts.joined(separator: ", ")
    }

    // Also while SkiFinder is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    /// Shows the friend on the map. iOS stops the app if `done` is called off the main thread, which the async
    /// version of this method does.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["friend"] as? String
        DispatchQueue.main.async {
            FriendStore.shared.wanted = id
            done()
        }
    }
}

// MARK: The button

/// Hold it to open the list, then slide to a plan and let go, or let go and tap one.
struct PlanButton: View {
    @Binding var isOpen: Bool
    /// What happened, in words.
    let say: (String) -> Void
    @EnvironmentObject private var store: FriendStore
    @State private var under: Row?
    @State private var frames: [Row: CGRect] = [:]
    @State private var askingForHelp = false
    /// Whether this touch has already opened the list by holding.
    @State private var held = false

    private enum Row: Hashable { case plan(SkierPlan.Kind), clear }

    private var rows: [Row] { SkierPlan.Kind.allCases.map(Row.plan) + (store.plan == nil ? [] : [.clear]) }

    var body: some View {
        icon
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .gesture(hold)
            // Waiting for the hold to fail first would lose the tap.
            .simultaneousGesture(TapGesture().onEnded { if !held { toggle() } })
            .sensoryFeedback(.impact, trigger: isOpen) { _, open in open }
            .sensoryFeedback(.selection, trigger: under) { _, row in row != nil }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Tell friends your plan")
            .accessibilityValue(store.plan?.kind.title ?? "")
            .accessibilityAction { toggle() }
            .overlay(alignment: .bottomTrailing) {
                if isOpen {
                    list.fixedSize().offset(x: -52)
                        .transition(.scale(scale: 0.3, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            .confirmationDialog("Ask your friends for help?", isPresented: $askingForHelp, titleVisibility: .visible) {
                Button("Tell Friends I Need Help", role: .destructive) { set(.help) }
            } message: {
                Text("Friends tracking at this resort see where you are and get a notification, usually within a minute. In an emergency, call ski patrol or the local emergency number.")
            }
    }

    @ViewBuilder
    private var icon: some View {
        if let kind = store.plan?.kind {
            Image(systemName: kind.symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(Color(kind.color), in: Circle())
        } else {
            Image(systemName: isOpen ? "bubble.left.fill" : "bubble.left").foregroundStyle(Color.accentColor)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("I'm planning to…").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 3)
            ForEach(rows, id: \.self) { row in
                Button { pick(row) } label: { label(row) }
                    .buttonStyle(.plain)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames[row] = $0 }
            }
        }
        .padding(.bottom, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
    }

    private func label(_ row: Row) -> some View {
        HStack(spacing: 10) {
            switch row {
            case .plan(let kind):
                Image(systemName: kind.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 28, height: 28).background(Color(kind.color), in: Circle())
                Text(kind.title).fontWeight(kind == .help ? .semibold : .regular).foregroundStyle(kind == .help ? Color.red : .primary)
                Spacer(minLength: 8)
                if store.plan?.kind == kind { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.secondary) }
            case .clear:
                Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 28, height: 28).background(Color.secondary.opacity(0.2), in: Circle())
                Text("Clear status").foregroundStyle(.secondary)
                Spacer(minLength: 8)
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(width: 204, height: 40)
        .background(under == row ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }

    private var hold: some Gesture {
        LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .onChanged { value in
                guard case .second(true, let drag) = value else { return held = false }
                held = true
                if !isOpen { withAnimation(.snappy(duration: 0.2)) { isOpen = true } }
                let now = drag.flatMap { drag in frames.first { rows.contains($0.key) && $0.value.contains(drag.location) }?.key }
                if under != now { under = now }
            }
            .onEnded { _ in
                if let under { pick(under) }
                under = nil
            }
    }

    private func toggle() { withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() } }

    private func pick(_ row: Row) {
        withAnimation(.snappy(duration: 0.2)) { isOpen = false }
        switch row {
        case .plan(.help): askingForHelp = true
        case .plan(let kind): set(kind)
        case .clear:
            store.tell(nil)
            say("Status cleared")
        }
    }

    private func set(_ kind: SkierPlan.Kind) {
        store.tell(kind)
        let names = store.nearby.compactMap(\.profile?.name)
        if store.isPaused { say("Sharing is off, so friends can't see this") }
        else if names.isEmpty { say("No friends are tracking here yet") }
        else { say("Telling \(names.formatted(.list(type: .and)))") }
    }
}
