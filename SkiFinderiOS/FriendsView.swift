import SwiftUI
import CloudKit
import PhotosUI

struct SkierBadge: View {
    let profile: SkierProfile
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let photo = profile.image {
                Image(uiImage: photo).resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
            } else {
                Image(systemName: profile.symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Color(profile.uiColor), in: Circle())
            }
        }
        .accessibilityHidden(true)
    }
}

/// The profile tab: you, and your friends with who's online.
struct FriendsView: View {
    /// Back to the resorts.
    let close: () -> Void
    @EnvironmentObject private var store: FriendStore
    @EnvironmentObject private var tracker: SkiTracker
    @State private var link: URL?
    @State private var editing = false
    @State private var removing: Friend?
    /// The pass you have. Stays on this iPhone.
    @AppStorage("skiPass") private var pass: PassFilter = .all

    /// Online first, invitations last.
    private var people: [Friend] {
        let all = store.people
        return all.filter { $0.isOnline() } + all.filter { $0.profile != nil && !$0.isOnline() } + all.filter { $0.profile == nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: close) { Label("Resorts", systemImage: "chevron.left").frame(minHeight: 36) }.padding(.horizontal, 18)
            Text("Profile").font(.largeTitle.bold()).padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
            List {
                Section {
                    if store.hasProfile {
                        Button { editing = true } label: {
                            HStack(spacing: 12) {
                                SkierBadge(profile: store.profile)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(store.profile.name).font(.headline).foregroundStyle(Color.primary)
                                    HStack(spacing: 6) {
                                        Text((store.profile.sport ?? .ski).title).font(.caption).foregroundStyle(Color.secondary)
                                        switch pass {
                                        case .ikon: IkonBadge()
                                        case .epic: EpicBadge()
                                        case .all: EmptyView()
                                        }
                                    }
                                }
                                Spacer()
                                Text("Edit")
                            }
                        }
                    } else {
                        Button { editing = true } label: {
                            HStack(spacing: 12) {
                                SkierBadge(profile: store.profile)
                                Text("Create Your Profile")
                            }
                        }
                    }
                }
                Section {
                    ForEach(people) { friend in
                        Group {
                            if friend.profile == nil {
                                Button { Task { link = await store.link(for: friend) } } label: { row(friend) }
                                    .foregroundStyle(Color.primary).disabled(store.isWorking)
                            } else { row(friend) }
                        }
                        .swipeActions {
                            Button(friend.profile == nil ? "Cancel" : "Remove") { removing = friend }.tint(.red)
                        }
                    }
                    Button { Task { link = await store.invite() } } label: {
                        HStack {
                            Label("Add a Friend", systemImage: "person.badge.plus")
                            if store.isWorking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!store.hasProfile || store.isWorking)
                } header: {
                    let online = store.people.filter { $0.isOnline() }.count
                    HStack {
                        Text(online == 0 ? "Friends" : "Friends · \(online) online")
                        Spacer()
                        InfoButton("Friends", [
                            InfoNote("person.badge.plus", "Tap Add a Friend to make an invitation link. Each link works for one person."),
                            InfoNote("square.and.arrow.up", "Tap an invitation in the list to send its link again."),
                            InfoNote("icloud", "Your friend needs SkiFinder and iCloud."),
                            InfoNote("circle.fill", "Green means they're online. Gray means they're not.", color: .green),
                            InfoNote("hand.draw", "Swipe left on a friend to remove them, or on an invitation to cancel it."),
                        ])
                    }
                }
                Section {
                    HStack {
                        Text("Share status and location")
                        InfoButton("Sharing", [
                            InfoNote("circle.fill", "Friends see a green dot while you have SkiFinder open or the ski tracker is following you.", color: .green),
                            InfoNote("map", "When you're both tracking at the same resort, you see each other on the resort map, with what you're doing and any status you pick."),
                            InfoNote("stop.circle", "It stops when either of you leaves or turns the tracker off."),
                            InfoNote("mountain.2", "While you're tracking, friends' iPhones also receive which resort you're at, to tell whether you're at the same one."),
                        ])
                        Spacer(minLength: 0)
                        Toggle("Share status and location", isOn: Binding(get: { !store.isPaused }, set: { store.isPaused = !$0 })).labelsHidden()
                    }
                    HStack(spacing: 0) {
                        Text("Sync every")
                        InfoButton("Sync", [
                            InfoNote("arrow.triangle.2.circlepath", "How often your location is sent and your friends' locations are updated, while you're tracking together at a resort."),
                            InfoNote("battery.75percent", "A shorter time is fresher but uses more battery."),
                            InfoNote("person.2", "Your friend's own setting counts too. For the freshest map, both pick a short time."),
                        ])
                        Spacer(minLength: 12)
                        Picker("Sync every", selection: $store.pace) {
                            ForEach(SyncPace.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).fixedSize()
                    }
                    .disabled(store.isPaused)
                }
                if let message = store.message {
                    Section { Label(message, systemImage: "exclamationmark.icloud").foregroundStyle(.secondary) }
                }
            }
            .refreshable { await store.sync() }
            .task { await store.sync() }
            .sheet(isPresented: $editing) { ProfileEditor(profile: store.profile) }
            .sheet(item: $link) { InvitationSheet(link: $0) }
            .confirmationDialog(removing?.profile.map { "Remove \($0.name)?" } ?? "Cancel this invitation?",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { friend in
                Button(friend.profile == nil ? "Cancel Invitation" : "Remove Friend", role: .destructive) {
                    Task { await store.remove(friend) }
                }
                Button("Keep", role: .cancel) {}
            } message: { friend in
                Text(friend.profile == nil ? "The link will stop working." : "You'll no longer see each other on the resort map.")
            }
        }
    }

    private func row(_ friend: Friend) -> some View {
        HStack(spacing: 12) {
            if let profile = friend.profile {
                SkierBadge(profile: profile).overlay(alignment: .bottomTrailing) {
                    Circle().fill(friend.isOnline() ? Color.green : Color(.systemGray3)).frame(width: 13, height: 13)
                        .overlay(Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 2)).offset(x: 2, y: 2)
                }
            } else {
                Image(systemName: "envelope").frame(width: 40, height: 40).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.profile?.name ?? "Invitation").font(.headline)
                Text(status(friend)).font(.caption).foregroundStyle(.secondary)
            }
            if friend.profile == nil {
                Spacer()
                Image(systemName: "square.and.arrow.up").foregroundStyle(.tint).accessibilityLabel("Send the link")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func status(_ friend: Friend) -> String {
        if friend.profile == nil { return "Not accepted yet" }
        if let at = friend.presence?.at, store.nearby.contains(where: { $0.id == friend.id }) { return "\(friend.profile?.sport == .snowboard ? "Snowboarding" : "Skiing") here with you · \(FriendDot.age(at))" }
        return friend.isOnline() ? "Online" : "Offline"
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

private struct InvitationSheet: View {
    let link: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.2.fill").font(.system(size: 40)).foregroundStyle(.tint)
            HStack(spacing: 0) {
                Text("Invitation Ready").font(.title2.bold())
                InfoButton("Invitation", [
                    InfoNote("person", "Send this link to one friend."),
                    InfoNote("person.3", "The first person who opens it becomes your friend, so don't post it in a group."),
                ])
            }
            .padding(.leading, 44)   // keeps the title in the middle
            ShareLink(item: link, message: Text("Let's find each other on the slopes. Install SkiFinder first, then open this link on your iPhone.")) {
                Label("Send Invitation", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            Button("Done") { dismiss() }
        }
        .padding(24)
        .presentationDetents([.medium])
    }
}

struct ProfileEditor: View {
    @EnvironmentObject private var store: FriendStore
    @Environment(\.dismiss) private var dismiss
    @State var profile: SkierProfile
    @State private var picked: PhotosPickerItem?
    @State private var cropping: PickedPhoto?
    @State private var isLoading = false
    @State private var failed = false
    @AppStorage("skiPass") private var savedPass: PassFilter = .all
    /// What the resort list shows. Follows your pass, and can be changed there for a while.
    @AppStorage("passFilter") private var filter: PassFilter = .all
    /// Nil until you pick another one.
    @State private var newPass: PassFilter?

    private var name: String { profile.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func isAvatar(_ symbol: String) -> Bool { profile.photo == nil && profile.symbol == symbol }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        PhotosPicker(selection: $picked, matching: .images) {
                            SkierBadge(profile: profile, size: 112)
                                .overlay { if isLoading { ProgressView().controlSize(.large) } }
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: "camera.fill").font(.system(size: 15)).foregroundStyle(.white)
                                        .frame(width: 34, height: 34).background(Color.accentColor, in: Circle())
                                        .overlay(Circle().strokeBorder(Color(.systemGroupedBackground), lineWidth: 3))
                                }
                        }
                        .accessibilityLabel("Choose a photo")
                        PhotosPicker(profile.photo == nil ? "Choose Photo" : "Change Photo", selection: $picked, matching: .images)
                        if profile.photo != nil { Button("Remove Photo", role: .destructive) { profile.setPhoto(nil) } }
                        if failed { Text("That photo couldn't be opened. Try another one.").font(.footnote).foregroundStyle(.red) }
                    }
                    .buttonStyle(.borderless)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    HStack {
                        TextField("Name", text: $profile.name).textContentType(.givenName)
                        .onChange(of: profile.name) { _, new in if new.count > 30 { profile.name = String(new.prefix(30)) } }
                        InfoButton("Your Profile", [
                            InfoNote("eye", "Only friends you add can see your name, your picture, and whether you ski or snowboard."),
                            InfoNote("photo", "SkiFinder sees only the photo you pick, and keeps a small copy of it."),
                        ])
                    }
                }
                Section {
                    HStack {
                        Text("I ride")
                        Spacer(minLength: 12)
                        Picker("I ride", selection: Binding(get: { profile.sport ?? .ski }, set: { profile.sport = $0 })) {
                            ForEach(SnowSport.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).fixedSize()
                    }
                    HStack(spacing: 0) {
                        Text("Pass")
                        InfoButton("Your Pass", [
                            InfoNote("ticket", "The resort list shows the resorts on your pass. With None, it shows them all."),
                            InfoNote("line.3.horizontal.decrease", "To see others for a while, hold the three lines at the bottom. Your pass stays the same."),
                            InfoNote("eye.slash", "Friends don't see your pass."),
                        ])
                        Spacer(minLength: 12)
                        Picker("Pass", selection: Binding(get: { newPass ?? savedPass }, set: { newPass = $0 })) {
                            ForEach(PassFilter.allCases) { Text($0 == .all ? "None" : $0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).fixedSize()
                    }
                }
                Section(profile.photo == nil ? "Avatar" : "Or use an avatar") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 12) {
                        ForEach(SkierProfile.symbols, id: \.self) { symbol in
                            Button { profile.symbol = symbol; profile.setPhoto(nil) } label: {
                                Image(systemName: symbol).font(.title2).frame(width: 44, height: 44)
                                    .background(isAvatar(symbol) ? Color.accentColor.opacity(0.25) : .clear, in: Circle())
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Avatar \((SkierProfile.symbols.firstIndex(of: symbol) ?? 0) + 1)")
                            .accessibilityAddTraits(isAvatar(symbol) ? .isSelected : [])
                        }
                    }
                    .buttonStyle(.plain)
                }
                Section("Color") {
                    HStack {
                        ForEach(SkierProfile.colors.indices, id: \.self) { i in
                            Button { profile.color = i } label: {
                                Circle().fill(Color(SkierProfile.colors[i])).frame(width: 34, height: 34)
                                    .overlay { if profile.color == i { Image(systemName: "checkmark").font(.headline).foregroundStyle(.white) } }
                                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel("Color \(i + 1)")
                            .accessibilityAddTraits(profile.color == i ? .isSelected : [])
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .onChange(of: picked) { _, item in
                guard let item else { return }
                failed = false
                isLoading = true
                Task {
                    let data = try? await item.loadTransferable(type: Data.self)
                    isLoading = false
                    picked = nil   // so the same photo can be picked again
                    if let image = data.flatMap({ ProfilePhoto.load($0, pixels: 1600) }) { cropping = PickedPhoto(image: image) } else { failed = true }
                }
            }
            .fullScreenCover(item: $cropping) { photo in
                PhotoCropper(image: photo.image) { profile.setPhoto($0) }
            }
            .navigationTitle("Your Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        profile.name = name
                        store.profile = profile
                        if let newPass, newPass != savedPass { savedPass = newPass; filter = newPass }
                        store.syncSoon()
                        dismiss()
                    }
                    .disabled(name.isEmpty)
                }
            }
        }
    }
}

/// Asks before a friendship starts, because it shares your location.
struct AcceptInvitationView: View {
    let invitation: CKShare.Metadata
    @EnvironmentObject private var store: FriendStore
    @State private var editing = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.2.fill").font(.system(size: 40)).foregroundStyle(.tint)
            Text(invitation.share[CKShare.SystemFieldKey.title] as? String ?? "Ski with a friend on SkiFinder")
                .font(.title2.bold()).multilineTextAlignment(.center)
            // Stays in sight, because accepting shares your location.
            Text("You'll see where each other is while you're both tracking at the same resort. Accept only if you know who sent this.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            if let message = store.message { Text(message).font(.callout).foregroundStyle(.red) }
            Button {
                if store.hasProfile { Task { await store.acceptInvitation() } } else { editing = true }
            } label: {
                Group { if store.isWorking { ProgressView() } else { Text(store.hasProfile ? "Accept" : "Create Your Profile to Accept") } }
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(store.isWorking)
            Button("Not Now") { store.invitation = nil }
        }
        .padding(24)
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $editing) { ProfileEditor(profile: store.profile) }
    }
}

/// Friends at your resort, above the trail map. Tap one to find them.
struct FriendsBar: View {
    let friends: [Friend]
    let show: (Friend) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(friends) { friend in
                    if let profile = friend.profile {
                        Button { show(friend) } label: {
                            HStack(spacing: 6) {
                                SkierBadge(profile: profile, size: 28)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(profile.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                                    if let kind = friend.presence?.plan?.kind {
                                        Label(kind.short, systemImage: kind.symbol).labelStyle(PlanLabelStyle()).font(.caption2.weight(.semibold)).foregroundStyle(Color(kind.color))
                                    } else if let at = friend.presence?.at { Text(FriendDot.age(at)).font(.caption2).foregroundStyle(.secondary) }
                                }
                            }
                            .padding(.leading, 5).padding(.trailing, 12).padding(.vertical, 4)
                            .background(.regularMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows them on the map")
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .padding(.trailing, 64)   // room for the compass
    }
}

private struct PlanLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}
