import SwiftUI
import Combine
import CoreLocation
import CloudKit
import MapKit

/// What you ride. Your avatar acts it out on the trail map.
enum SnowSport: String, Codable, CaseIterable, Identifiable {
    case ski, snowboard
    var id: String { rawValue }
    var title: String { self == .ski ? "Ski" : "Snowboard" }
}

/// How your friends see you.
struct SkierProfile: Codable, Equatable {
    /// Made up on this iPhone, to notice when the same friend is added twice.
    var id = UUID().uuidString
    var name = ""
    /// The avatar, for as long as there's no photo.
    var symbol = SkierProfile.symbols[0]
    var color = 1
    /// A small square JPEG, shown as a circle. Optional, like its id, because older versions saved profiles without them.
    var photo: Data?
    /// Changes with the photo, so friends' iPhones fetch it only when there's a new one.
    var photoID: String?
    /// Nil in profiles from before there was a choice, and that's skiing.
    var sport: SnowSport?

    mutating func setPhoto(_ new: Data?) {
        photo = new
        photoID = new == nil ? nil : UUID().uuidString
    }

    private static let images = NSCache<NSString, UIImage>()

    var image: UIImage? {
        guard let photo, let photoID else { return nil }
        let key = "\(id) \(photoID)" as NSString
        if let known = Self.images.object(forKey: key) { return known }
        // Friends' photos come from their iPhones, so never at more than this size.
        guard let made = ProfilePhoto.load(photo, pixels: ProfilePhoto.pixels) else { return nil }
        Self.images.setObject(made, forKey: key)
        return made
    }

    static let symbols = ["person.fill", "figure.skiing.downhill", "figure.snowboarding", "snowflake", "mountain.2.fill", "hare.fill", "tortoise.fill",
                          "bird.fill", "pawprint.fill", "flame.fill", "bolt.fill", "star.fill", "heart.fill"]
    static let colors: [UIColor] = [.systemPink, .systemTeal, .systemIndigo, .systemGreen, .systemBrown, .systemRed]
    var uiColor: UIColor { Self.colors[((color % Self.colors.count) + Self.colors.count) % Self.colors.count] }
}

/// What one friend can see of another: which resort they're tracking at and, only when both are there, where.
struct SkierPresence: Equatable {
    var resort: String
    var coordinate: CLLocationCoordinate2D?
    var at: Date
    /// Sent only together with the position.
    var activity: SkiActivity? = nil
    /// The same goes for this.
    var plan: SkierPlan? = nil

    static func == (a: Self, b: Self) -> Bool {
        a.resort == b.resort && a.at == b.at && a.activity == b.activity && a.plan == b.plan && a.coordinate?.latitude == b.coordinate?.latitude && a.coordinate?.longitude == b.coordinate?.longitude
    }
}

struct Friend: Identifiable {
    let id: String
    /// Nil until they accept the invitation.
    var profile: SkierProfile?
    var presence: SkierPresence?
    /// When they last had SkiFinder open or were tracking. Nil when they've closed it.
    var seen: Date?

    func isOnline(now: Date = Date()) -> Bool {
        guard profile != nil, let seen else { return false }
        return now.timeIntervalSince(seen) < FriendSharing.onlineFor
    }
}

/// How often your position goes out and friends' positions come in, while you're tracking at a resort.
enum SyncPace: Int, CaseIterable, Identifiable {
    case fast = 15, usual = 30, slow = 60

    var id: Self { self }
    var seconds: TimeInterval { TimeInterval(rawValue) }
    var title: String {
        switch self {
        case .fast: "15 sec"
        case .usual: "30 sec"
        case .slow: "1 min"
        }
    }

    static var saved: SyncPace { SyncPace(rawValue: UserDefaults.standard.integer(forKey: "friendsPace")) ?? .usual }
}

/// The sharing rules. Your position goes to a friend only while both of you track at the same resort.
enum FriendSharing {
    /// Longer than a chairlift ride without a signal. Older news no longer counts.
    static let expires: TimeInterval = 30 * 60
    static let stale: TimeInterval = 3 * 60
    /// Being online is announced again every 90 seconds, so a friend whose app stopped goes grey after this.
    static let onlineFor: TimeInterval = 4 * 60
    static let announceEvery: TimeInterval = 90

    static func isCurrent(_ presence: SkierPresence?, now: Date) -> Bool {
        guard let presence else { return false }
        return now.timeIntervalSince(presence.at) < expires
    }

    /// What `friend` gets to see. Nil means nothing at all.
    static func presence(for friend: Friend, resort: String?, position: CLLocationCoordinate2D?, activity: SkiActivity? = nil, plan: SkierPlan? = nil, paused: Bool, now: Date,
                         together: (String, String) -> Bool) -> SkierPresence? {
        guard !paused, let resort, friend.profile != nil else { return nil }
        let isHere = isCurrent(friend.presence, now: now) && together(friend.presence!.resort, resort)
        return SkierPresence(resort: resort, coordinate: isHere ? position : nil, at: now, activity: isHere ? activity : nil, plan: isHere ? plan : nil)
    }

    /// Whether `friend` belongs on your map.
    static func isVisible(_ friend: Friend, resort: String?, paused: Bool, now: Date, together: (String, String) -> Bool) -> Bool {
        guard !paused, let resort, let theirs = friend.presence, theirs.coordinate != nil else { return false }
        return isCurrent(theirs, now: now) && together(theirs.resort, resort)
    }

    /// Whether the difference is worth sending.
    static func shouldSend(_ new: SkierPresence?, after old: SkierPresence?, pace: SyncPace) -> Bool {
        guard let new, let old else { return (new == nil) != (old == nil) }
        if new.resort != old.resort || (new.coordinate == nil) != (old.coordinate == nil) || new.activity != old.activity || new.plan != old.plan { return true }
        // Someone who stands still is heard from every 2 minutes at least, so their news never gets stale.
        if new.at.timeIntervalSince(old.at) >= 120 - pace.seconds { return true }
        guard let a = new.coordinate, let b = old.coordinate else { return false }
        return CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) > 15
    }
}

/// Where friendships are kept. The app uses iCloud; tests use pretend friends.
protocol FriendService: Sendable {
    func friends() async throws -> [Friend]
    /// Makes a link that one person can use once.
    func invite(as profile: SkierProfile) async throws -> URL
    /// The link of an invitation nobody has accepted yet.
    func link(for id: String, as profile: SkierProfile) async throws -> URL
    func accept(_ invitation: CKShare.Metadata, as profile: SkierProfile) async throws
    /// Replaces what each of these friends can see.
    func publish(_ profile: SkierProfile, seen: Date?, to friends: [String: SkierPresence?]) async throws
    func remove(_ id: String) async throws
}

@MainActor
final class FriendStore: ObservableObject {
    static let shared = FriendStore()

    @Published private(set) var friends: [Friend] = []
    @Published private(set) var message: String?
    @Published private(set) var isWorking = false
    @Published var invitation: CKShare.Metadata?
    /// What you're telling friends at the resort.
    @Published private(set) var plan: SkierPlan?
    /// The friend whose notification you tapped.
    @Published var wanted: String?
    @Published var profile: SkierProfile { didSet { if profile != oldValue { save(); profileChanged = true } } }
    @Published var isPaused = UserDefaults.standard.bool(forKey: "friendsPaused") {
        didSet { UserDefaults.standard.set(isPaused, forKey: "friendsPaused"); syncSoon() }
    }
    @Published var pace = SyncPace.saved {
        didSet { if pace != oldValue { UserDefaults.standard.set(pace.rawValue, forKey: "friendsPace"); syncSoon() } }
    }

    /// Nil when this build has no iCloud, and then the app shows nothing about friends.
    let service: FriendService?
    var isAvailable: Bool { service != nil }
    var hasProfile: Bool { !profile.name.trimmingCharacters(in: .whitespaces).isEmpty }

    private weak var tracker: SkiTracker?
    private var watching: AnyCancellable?
    private var sent: [String: SkierPresence?] = [:]
    /// When friends last heard you're online. Nil inside means they've been told you're not.
    private var announced: Date??
    private var profileChanged = false
    private var isActive = false
    private var isSyncing = false
    private var syncAgain = false
    private var loop: Task<Void, Never>?
    /// iCloud sometimes asks apps to wait. Asking again earlier fails, and can make the wait longer.
    private(set) var waitUntil: Date?
    private var retry: Task<Void, Never>?

    init(service: FriendService? = nil) {
        self.service = service ?? Self.defaultService()
        profile = UserDefaults.standard.data(forKey: "skierProfile").flatMap { try? JSONDecoder().decode(SkierProfile.self, from: $0) } ?? SkierProfile()
    }

    private static func defaultService() -> FriendService? {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "demoFriends") { return DemoFriends() }
        #endif
        return (Bundle.main.object(forInfoDictionaryKey: "FriendsContainer") as? String).map(CloudFriends.init)
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(profile), forKey: "skierProfile") }

    // MARK: Keeping up to date

    func attach(_ tracker: SkiTracker) {
        guard isAvailable, self.tracker == nil else { return }
        self.tracker = tracker
        watching = tracker.$state.map { state -> String? in if case .tracking(let entry) = state { return entry.file } else { return nil } }
            .removeDuplicates().dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] resort in
                if resort == nil { self?.plan = nil }
                self?.syncSoon()
            }
    }

    func tell(_ kind: SkierPlan.Kind?) {
        plan = kind.map { SkierPlan($0) }
        syncSoon()
    }

    func setActive(_ active: Bool) {
        isActive = active
        guard isAvailable, hasProfile else { return }
        syncSoon()
    }

    /// Syncs now, and keeps going for as long as you're tracking at a resort.
    func syncSoon() {
        guard isAvailable, hasProfile else { return }
        loop?.cancel()
        loop = Task {
            // Lets the last message, "stopped sharing", get out after the app leaves the screen.
            let job = UIApplication.shared.beginBackgroundTask()
            await finishSync()
            UIApplication.shared.endBackgroundTask(job)
            while !Task.isCancelled, tracker?.resort != nil || (isActive && friends.contains { $0.profile != nil }) {
                try? await Task.sleep(for: .seconds(tracker?.resort == nil ? 45 : isMeeting ? SyncPace.fast.seconds : pace.seconds))
                if !Task.isCancelled { await finishSync() }
            }
        }
    }

    /// A friend is at your resort but hasn't sent a position yet, because their iPhone is only now hearing that you're there too.
    /// Until they're on your map it's worth asking more often.
    private var isMeeting: Bool {
        guard !isPaused, let resort = tracker?.resort?.file else { return false }
        return friends.contains {
            guard let theirs = $0.presence, theirs.coordinate == nil else { return false }
            return Date().timeIntervalSince(theirs.at) < FriendSharing.stale && Self.together(theirs.resort, resort)
        }
    }

    /// Starting over must not break off a message to iCloud that's on its way.
    private func finishSync() async { await Task { await sync() }.value }

    func sync() async {
        guard let service, hasProfile else { return }
        if let waitUntil, waitUntil > Date() { message = Self.waiting(waitUntil); return }
        if isSyncing { syncAgain = true; return }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            syncAgain = false
            // Forgotten up front, so a change made while this is on its way is sent next.
            let isNewProfile = profileChanged
            profileChanged = false
            do {
                friends = try await service.friends()
                message = nil
                waitUntil = nil
                let now = Date()
                if plan?.isCurrent(now) == false { plan = nil }
                if tracker?.resort != nil, !isPaused {
                    PlanNotifier.shared.update(nearby, from: tracker?.position?.coordinate, now: now)
                }
                let seen = !isPaused && (isActive || tracker?.resort != nil) ? now : nil
                let announce: Bool
                if let announced {
                    if let last = announced, let seen { announce = seen.timeIntervalSince(last) >= FriendSharing.announceEvery }
                    else { announce = (announced == nil) != (seen == nil) }
                } else { announce = true }
                var changes: [String: SkierPresence?] = [:]
                for friend in friends where friend.profile != nil {
                    let new = FriendSharing.presence(for: friend, resort: tracker?.resort?.file, position: tracker?.position?.coordinate, activity: tracker?.activity, plan: plan,
                                                     paused: isPaused, now: now, together: Self.together)
                    // After a restart nothing is known about what friends can still see, so it's always replaced.
                    let known = sent[friend.id]
                    if known == nil || isNewProfile || announce || FriendSharing.shouldSend(new, after: known!, pace: pace) { changes.updateValue(new, forKey: friend.id) }
                }
                if !changes.isEmpty {
                    try await service.publish(profile, seen: seen, to: changes)
                    sent.merge(changes) { $1 }
                    if announce { announced = .some(seen) }
                }
            } catch {
                if isNewProfile { profileChanged = true }
                failed(error)
            }
        } while syncAgain && waitUntil == nil
    }

    /// Friends on your map right now.
    var nearby: [Friend] {
        FriendStore.unique(friends).filter {
            FriendSharing.isVisible($0, resort: tracker?.resort?.file, paused: isPaused, now: Date(), together: Self.together)
        }
    }

    /// Everyone once, also when two people invited each other.
    var people: [Friend] { FriendStore.unique(friends) }

    static func unique(_ all: [Friend]) -> [Friend] {
        var best: [String: Friend] = [:], order: [String] = []
        for friend in all {
            let key = friend.profile?.id ?? friend.id
            if let known = best[key] {
                if (friend.presence?.at ?? .distantPast) > (known.presence?.at ?? .distantPast) { best[key] = friend }
            } else { best[key] = friend; order.append(key) }
        }
        return order.compactMap { best[$0] }
    }

    /// The same resort, or two that are connected, such as Alta and Snowbird.
    static func together(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let one = TrailMaps.entries.first(where: { $0.file == a }), let two = TrailMaps.entries.first(where: { $0.file == b }) else { return false }
        return one.box[0] < two.box[2] && two.box[0] < one.box[2] && one.box[1] < two.box[3] && two.box[1] < one.box[3]
    }

    // MARK: Adding and removing

    func invite() async -> URL? {
        guard let service else { return nil }
        return await work { try await service.invite(as: self.profile) }
    }

    /// The link of an invitation that's already in the list, to send it now or once more.
    func link(for friend: Friend) async -> URL? {
        guard let service else { return nil }
        return await work { try await service.link(for: friend.id, as: self.profile) }
    }

    func acceptInvitation() async {
        guard let service, let invitation else { return }
        if await work({ try await service.accept(invitation, as: self.profile) }) != nil { self.invitation = nil }
    }

    func remove(_ friend: Friend) async {
        guard let service else { return }
        let same = friends.filter { $0.id == friend.id || ($0.profile != nil && $0.profile?.id == friend.profile?.id) }
        _ = await work { for one in same { try await service.remove(one.id) } }
        for one in same { sent[one.id] = nil }
    }

    private func work<T>(_ job: @escaping () async throws -> T) async -> T? {
        if let waitUntil, waitUntil > Date() { message = Self.waiting(waitUntil); return nil }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await job()
            await sync()
            return result
        } catch {
            failed(error)
            return nil
        }
    }

    private func failed(_ error: Error) {
        print("Friends:", error)
        guard let error = error as? CKError, let seconds = error.retryAfterSeconds else { return message = Self.explain(error) }
        let until = Date().addingTimeInterval(max(seconds, 1) + 1)
        waitUntil = until
        message = Self.waiting(until)
        retry?.cancel()
        retry = Task {
            try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow))
            if !Task.isCancelled { syncSoon() }
        }
    }

    private static func waiting(_ until: Date) -> String {
        until.timeIntervalSinceNow < 60 ? "iCloud is busy. SkiFinder will try again in a moment."
            : "iCloud is busy and asked SkiFinder to wait until \(until.addingTimeInterval(60).formatted(date: .omitted, time: .shortened)). Try again then."
    }

    private static func explain(_ error: Error) -> String {
        if let error = error as? FriendError { return error.text }
        switch (error as? CKError)?.code {
        case .notAuthenticated: return "Sign in to iCloud in Settings to use friends."
        case .networkUnavailable, .networkFailure: return "No connection. Friends will update when you have a signal."
        case .quotaExceeded: return "Your iCloud storage is full."
        case .requestRateLimited, .serviceUnavailable, .zoneBusy: return "iCloud is busy. SkiFinder will try again."
        default: return "Couldn't reach iCloud. SkiFinder will try again."
        }
    }
}

enum FriendError: Error {
    case needsNewerSystem, ownInvitation, noLink
    var text: String {
        switch self {
        case .needsNewerSystem: "Inviting friends needs iOS 18 or later."
        case .ownInvitation: "That's your own invitation. Send it to a friend."
        case .noLink: "iCloud didn't return a link. Try again."
        }
    }
}

#if DEBUG
/// Pretend friends at Stevens Pass, for the simulator: launch with -demoFriends YES.
actor DemoFriends: FriendService {
    private var gone: Set<String> = []
    private(set) var published: [String: SkierPresence?] = [:]
    private let start = Date()
    static let photo = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 240)).jpegData(withCompressionQuality: 0.7) { c in
        UIColor.systemOrange.setFill(); c.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
        UIColor.systemYellow.setFill(); c.cgContext.fillEllipse(in: CGRect(x: 60, y: 40, width: 120, height: 120))
        UIColor.systemBlue.setFill(); c.fill(CGRect(x: 0, y: 180, width: 240, height: 60))
    }

    func friends() -> [Friend] {
        let now = Date(), t = now.timeIntervalSince(start)
        func at(_ la: Double, _ lo: Double, _ age: Double = 0, _ activity: SkiActivity? = nil, _ plan: SkierPlan? = nil) -> SkierPresence {
            SkierPresence(resort: "stevens-pass", coordinate: .init(latitude: la, longitude: lo), at: now.addingTimeInterval(-age), activity: activity, plan: plan)
        }
        // Like the real thing, positions come only after you've told them you're here.
        func answer(_ id: String, _ full: SkierPresence) -> SkierPresence {
            var out = full
            if (published[id] ?? nil) == nil { out.coordinate = nil; out.activity = nil; out.plan = nil }
            return out
        }
        if UserDefaults.standard.bool(forKey: "demoLift") {
            func rider(_ id: String, _ name: String, _ symbol: String, _ color: Int, _ presence: SkierPresence?, photo: Data? = nil) -> Friend {
                Friend(id: id, profile: SkierProfile(id: id, name: name, symbol: symbol, color: color, photo: photo, photoID: photo == nil ? nil : "1", sport: symbol == "figure.snowboarding" ? .snowboard : .ski),
                       presence: presence ?? SkierPresence(resort: "stevens-pass", coordinate: nil, at: now), seen: now)
            }
            // On the chairs in front of you, 35 m apart.
            func ahead(_ chairs: Double) -> SkierPresence? {
                (published["e"] ?? nil).flatMap { you in you.coordinate.map {
                    SkierPresence(resort: you.resort, coordinate: .init(latitude: $0.latitude + chairs * -0.00028221, longitude: $0.longitude + chairs * -0.00020612), at: you.at, activity: .lift)
                } }
            }
            var alex = ahead(4)
            if t > 45 { alex?.plan = SkierPlan(.food, at: start.addingTimeInterval(45)) }
            return [rider("a", "Alex", "figure.snowboarding", 0, alex, photo: Self.photo), rider("e", "Kim", "pawprint.fill", 3, ahead(2.5)),
                    rider("f", "Max", "bird.fill", 4, answer("f", at(47.74150, -121.09250, 0, .lift, SkierPlan(.rest, at: start)))),
                    rider("b", "Sam", "hare.fill", 2, answer("b", at(47.74155, -121.09245, 0, .lift)))]
        }
        return [
            Friend(id: "a", profile: SkierProfile(id: "a", name: "Alex", symbol: "figure.snowboarding", color: 0, photo: Self.photo, photoID: "1", sport: .snowboard), presence: answer("a", at(47.7385 + t * 0.00001, -121.0905, 0, .riding, t > 40 ? SkierPlan(.food, at: start.addingTimeInterval(40)) : nil)), seen: now),
            Friend(id: "e", profile: SkierProfile(id: "e", name: "Kim", symbol: "pawprint.fill", color: 3), presence: answer("e", at(47.7391, -121.0915, 0, .lift, t > 90 ? SkierPlan(.help, at: start.addingTimeInterval(90)) : nil)), seen: now),
            Friend(id: "f", profile: SkierProfile(id: "f", name: "Max", symbol: "bird.fill", color: 4), presence: answer("f", at(47.7379, -121.0915, 0, .stopped, SkierPlan(.rest, at: start))), seen: now),
            Friend(id: "b", profile: SkierProfile(id: "b", name: "Sam", symbol: "hare.fill", color: 2), presence: answer("b", at(47.7420, -121.0935, 400))),
            Friend(id: "g", profile: SkierProfile(id: "g", name: "Jo", symbol: "star.fill", color: 5), presence: answer("g", at(47.7391 - t * 0.00001, -121.0899, 0, .riding)), seen: now),
            Friend(id: "c", profile: SkierProfile(id: "c", name: "Robin", symbol: "bird.fill", color: 1),
                   presence: SkierPresence(resort: "vail", coordinate: nil, at: now), seen: now),
            Friend(id: "d", profile: nil, presence: nil),
        ].filter { !gone.contains($0.id) }
    }
    func invite(as profile: SkierProfile) -> URL { URL(string: "https://www.icloud.com/share/demo")! }
    func link(for id: String, as profile: SkierProfile) -> URL { URL(string: "https://www.icloud.com/share/demo-\(id)")! }
    func accept(_ invitation: CKShare.Metadata, as profile: SkierProfile) {}
    func publish(_ profile: SkierProfile, seen: Date?, to friends: [String: SkierPresence?]) {
        print("DEMO online:", seen != nil)
        published.merge(friends) { $1 }
        for (id, p) in friends.sorted(by: { $0.key < $1.key }) {
            print("DEMO publish to \(id): \(p.map { "\($0.resort) \($0.coordinate.map { "\($0.latitude),\($0.longitude)" } ?? "no position") \($0.plan?.code ?? "no plan")" } ?? "nothing")")
        }
    }
    func remove(_ id: String) { gone.insert(id) }
}
#endif
