import SwiftUI
import CloudKit

@main
struct SkiFinderiOSApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var locator = LocationManager()
    @StateObject private var forecasts = ForecastStore()
    @StateObject private var tracker = SkiTracker()
    @StateObject private var friends = FriendStore.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PhoneContentView()
                .sheet(isPresented: Binding(get: { friends.invitation != nil }, set: { if !$0 { friends.invitation = nil } })) {
                    if let invitation = friends.invitation { AcceptInvitationView(invitation: invitation) }
                }
                .modifier(DayAndNight())
                .environmentObject(locator)
                .environmentObject(forecasts)
                .environmentObject(tracker)
                .environmentObject(friends)
                #if DEBUG
                .task {
                    guard let name = Bundle.main.object(forInfoDictionaryKey: "FriendsContainer") as? String else { return }
                    if UserDefaults.standard.bool(forKey: "checkFriends") { await CloudFriends(name).check() }
                    if UserDefaults.standard.bool(forKey: "listFriends") { await CloudFriends(name).list() }
                    if UserDefaults.standard.bool(forKey: "probeFriends") { await CloudFriends(name).probe() }
                }
                #endif
                .onChange(of: phase, initial: true) { _, now in
                    guard now != .inactive else { return }
                    friends.attach(tracker)
                    tracker.setActive(now == .active)
                    friends.setActive(now == .active)
                }
        }
    }
}

/// Receives friends' invitation links, which iCloud hands to the scene.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        PlanNotifier.shared.start()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let invitation = options.cloudKitShareMetadata { FriendStore.shared.invitation = invitation }
    }

    func windowScene(_ scene: UIWindowScene, userDidAcceptCloudKitShareWith invitation: CKShare.Metadata) {
        FriendStore.shared.invitation = invitation
    }
}
