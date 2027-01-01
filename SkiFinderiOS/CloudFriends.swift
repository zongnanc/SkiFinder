import CloudKit
import CoreLocation

/// Friendships in iCloud. Every pair of friends has a zone of its own, which only the two of them can open.
/// It holds one record for each: "owner" for the person who sent the invitation and "guest" for the one who
/// accepted. A record has the profile and, while sharing, the latest presence. Everything in it is encrypted.
actor CloudFriends: FriendService {
    private let container: CKContainer
    private var mine: CKDatabase { container.privateCloudDatabase }
    private var joined: CKDatabase { container.sharedCloudDatabase }
    /// Zones by friend id, and whether they're in this person's own iCloud.
    private var zones: [String: (id: CKRecordZone.ID, isMine: Bool)] = [:]

    /// Photos have records of their own, so they aren't sent and fetched again with every new position.
    private var photos: [String: (version: String, data: Data)] = [:]
    /// Which photo each friend can see. Nothing is known after a restart.
    private var sentPhotos: [String: String] = [:]

    private static let prefix = "friend-"
    private static let biggestPhoto = 200_000
    private static let type = "Skier"

    init(_ identifier: String) { container = CKContainer(identifier: identifier) }

    func friends() async throws -> [Friend] {
        async let own = mine.allRecordZones()
        async let others = joined.allRecordZones()
        var found: [String: (id: CKRecordZone.ID, isMine: Bool)] = [:]
        for zone in try await own where zone.zoneID.zoneName.hasPrefix(Self.prefix) { found[zone.zoneID.zoneName] = (zone.zoneID, true) }
        for zone in try await others where zone.zoneID.zoneName.hasPrefix(Self.prefix) { found[zone.zoneID.zoneName] = (zone.zoneID, false) }
        zones = found

        var result: [Friend] = []
        for isMine in [true, false] {
            var wanted: [CKRecord.ID: String] = [:]
            let theirs = found.values.filter { $0.isMine == isMine }.map { CKRecord.ID(recordName: isMine ? "guest" : "owner", zoneID: $0.id) }
            guard !theirs.isEmpty else { continue }
            for (id, answer) in try await (isMine ? mine : joined).records(for: theirs) {
                let name = id.zoneID.zoneName
                switch answer {
                case .success(let record):
                    if record.encryptedValues["left"] as Int? == 1 {
                        _ = try? await mine.deleteRecordZone(withID: id.zoneID)   // they ended the friendship
                        zones[name] = nil
                    } else {
                        result.append(Self.friend(name, record))
                        let version = record.encryptedValues["photo"] as String? ?? ""
                        if version.isEmpty { photos[name] = nil }
                        else if photos[name]?.version != version { wanted[Self.photoID(id)] = version }
                    }
                case .failure(let error as CKError) where error.code == .unknownItem:
                    result.append(Friend(id: name))   // invited, not accepted yet
                case .failure(let error):
                    throw error
                }
            }
            // A photo that can't be fetched is tried again next time. Until then friends have their avatar.
            if !wanted.isEmpty, let answers = try? await (isMine ? mine : joined).records(for: Array(wanted.keys)) {
                for (id, answer) in answers {
                    guard let data = (try? answer.get())?.encryptedValues["image"] as Data?, data.count <= Self.biggestPhoto else { continue }
                    photos[id.zoneID.zoneName] = (wanted[id]!, data)
                }
            }
        }
        for i in result.indices {
            guard let photo = photos[result[i].id] else { continue }
            result[i].profile?.photo = photo.data
            result[i].profile?.photoID = photo.version
        }
        return result.sorted { ($0.profile == nil ? 1 : 0, $0.profile?.name ?? "", $0.id) < ($1.profile == nil ? 1 : 0, $1.profile?.name ?? "", $1.id) }
    }

    func invite(as profile: SkierProfile) async throws -> URL {
        guard #available(iOS 18, *) else { throw FriendError.needsNewerSystem }
        let zone = CKRecordZone(zoneName: Self.prefix + UUID().uuidString)
        _ = try await mine.save(zone)
        do { return try await share(zone.zoneID, as: profile) } catch {
            _ = try? await mine.deleteRecordZone(withID: zone.zoneID)
            throw error
        }
    }

    /// Lets one more person into the zone: whoever opens the link first.
    /// One-time links need the "InProcessOneTimeLinks" entitlement. Without it CloudKit stops the app.
    @available(iOS 18, *)
    private func share(_ zone: CKRecordZone.ID, as profile: SkierProfile) async throws -> URL {
        let share = CKShare(recordZoneID: zone)
        share[CKShare.SystemFieldKey.title] = "Ski with \(profile.name) on SkiFinder"
        share.publicPermission = .none
        let friend = CKShare.Participant.oneTimeURLParticipant()
        friend.permission = .readWrite
        share.addParticipant(friend)
        let answer = try await mine.modifyRecords(saving: [share, Self.record("owner", zone, profile, nil)], deleting: [],
                                                  savePolicy: .allKeys, atomically: true)
        for result in answer.saveResults.values { _ = try result.get() }
        guard let saved = try answer.saveResults[share.recordID]?.get() as? CKShare,
              // The Swift name for this needs iOS 26, the original one iOS 18.
              let url = saved.__oneTimeURL(forParticipantID: friend.__participantID) else { throw FriendError.noLink }
        return url
    }

    /// The link of an invitation nobody has accepted yet. It stays the same for as long as the invitation exists.
    func link(for id: String, as profile: SkierProfile) async throws -> URL {
        guard #available(iOS 18, *) else { throw FriendError.needsNewerSystem }
        guard let zone = zones[id], zone.isMine else { throw FriendError.noLink }
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone.id)
        let found: CKRecord
        do { found = try await mine.record(for: shareID) } catch let error as CKError where error.code == .unknownItem {
            return try await share(zone.id, as: profile)   // interrupted before its link was made
        }
        guard let share = found as? CKShare,
              let friend = share.participants.first(where: { $0.role != .owner && $0.acceptanceStatus != .accepted }),
              let url = share.__oneTimeURL(forParticipantID: friend.__participantID) else { throw FriendError.noLink }
        return url
    }

    func accept(_ invitation: CKShare.Metadata, as profile: SkierProfile) async throws {
        guard invitation.participantRole != .owner else { throw FriendError.ownInvitation }
        if invitation.participantStatus != .accepted { _ = try await container.accept(invitation) }
        try await save([Self.record("guest", invitation.share.recordID.zoneID, profile, nil)], in: joined)
    }

    func publish(_ profile: SkierProfile, seen: Date?, to friends: [String: SkierPresence?]) async throws {
        for isMine in [true, false] {
            let records = friends.compactMap { id, presence -> CKRecord? in
                guard let zone = zones[id], zone.isMine == isMine else { return nil }
                return Self.record(isMine ? "owner" : "guest", zone.id, profile, presence, seen: seen)
            }
            guard !records.isEmpty else { continue }
            try await save(records, in: isMine ? mine : joined)   // first, because where you are matters more
            try await publishPhoto(of: profile, for: records.map(\.recordID), in: isMine ? mine : joined)
        }
    }

    private static func photoID(_ person: CKRecord.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: person.recordName + "-photo", zoneID: person.zoneID)
    }

    /// Replaces or deletes the photo where friends have another one.
    private func publishPhoto(of profile: SkierProfile, for people: [CKRecord.ID], in database: CKDatabase) async throws {
        let version = profile.photo == nil ? "" : profile.photoID ?? ""
        let old = people.filter { sentPhotos[$0.zoneID.zoneName] != version }
        guard !old.isEmpty else { return }
        if let photo = profile.photo, !version.isEmpty {
            try await save(old.map {
                let record = CKRecord(recordType: Self.type, recordID: Self.photoID($0))
                record.encryptedValues["image"] = photo
                return record
            }, in: database)
        } else {
            let answer = try await database.modifyRecords(saving: [], deleting: old.map(Self.photoID), atomically: false)
            for result in answer.deleteResults.values {
                do { try result.get() } catch let error as CKError where error.code == .unknownItem {}   // there was none
            }
        }
        for person in old { sentPhotos[person.zoneID.zoneName] = version }
    }

    func remove(_ id: String) async throws {
        guard let zone = zones[id] else { return }
        if !zone.isMine {
            // Tells the other iPhone, which then deletes the zone.
            let goodbye = Self.record("guest", zone.id, SkierProfile(id: "", name: "", symbol: "", color: 0), nil)
            goodbye.encryptedValues["left"] = 1
            try await save([goodbye], in: joined)
            _ = try? await joined.modifyRecords(saving: [], deleting: [Self.photoID(goodbye.recordID)], atomically: false)
        }
        _ = try await (zone.isMine ? mine : joined).deleteRecordZone(withID: zone.id)
        zones[id] = nil
        photos[id] = nil
        sentPhotos[id] = nil
    }

    private func save(_ records: [CKRecord], in database: CKDatabase) async throws {
        let answer = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys, atomically: false)
        for result in answer.saveResults.values { _ = try result.get() }
    }

    #if DEBUG
    /// Launch with `-listFriends YES` to see what's in iCloud, without changing anything.
    func list() async {
        setlinebuf(stdout)
        do {
            for zone in try await mine.allRecordZones() where zone.zoneID.zoneName.hasPrefix(Self.prefix) {
                let ids = ["owner", "guest", CKRecordNameZoneWideShare].map { CKRecord.ID(recordName: $0, zoneID: zone.zoneID) }
                let found = try await mine.records(for: ids)
                func record(_ i: Int) -> CKRecord? { try? found[ids[i]]?.get() }
                print("LIST", zone.zoneID.zoneName.suffix(6), "isTest", record(0)?.encryptedValues["name"] as String? == "Check", "owner", record(0)?.creationDate as Any,
                      "guest", record(1) != nil, "link", record(2)?.creationDate as Any)
            }
            print("LIST done")
        } catch { print("LIST FAIL", error) }
    }

    /// Launch with `-probeFriends YES` to try every kind of iCloud request on its own.
    func probe() async {
        setlinebuf(stdout)
        func attempt(_ name: String, _ job: () async throws -> String) async {
            do { print("PROBE ok  ", name, try await job()) } catch {
                let e = error as NSError
                print("PROBE FAIL", name, e.domain, e.code, (error as? CKError)?.retryAfterSeconds ?? 0, e.localizedDescription, e.userInfo[NSUnderlyingErrorKey] ?? "")
            }
        }
        print("PROBE container", container.containerIdentifier ?? "none")
        await attempt("account") { "\(try await container.accountStatus().rawValue)" }
        await attempt("user") { _ = try await container.userRecordID(); return "" }
        await attempt("default zone") { _ = try await mine.recordZone(for: CKRecordZone.default().zoneID); return "" }
        await attempt("list own zones") { "\(try await mine.allRecordZones().count)" }
        await attempt("list shared zones") { "\(try await joined.allRecordZones().count)" }
        let zone = CKRecordZone(zoneName: "probe-" + UUID().uuidString)
        await attempt("create zone") { _ = try await mine.save(zone); return "" }
        await attempt("delete zone") { _ = try await mine.deleteRecordZone(withID: zone.zoneID); return "" }
        print("PROBE done")
    }

    /// Launch with `-checkFriends YES` to send an invitation through iCloud, read it back and delete it again.
    func check() async {
        setlinebuf(stdout)
        do {
            let status = try await container.accountStatus()
            print("CHECK account", status.rawValue, "(1 is signed in)")
            guard status == .available else { return }
            var me = SkierProfile(name: "Check", sport: .snowboard)
            me.setPhoto(DemoFriends.photo)
            _ = try await friends()
            let before = Set(zones.keys)
            let link = try await invite(as: me)
            print("CHECK link", link.host ?? "none")
            let pending = try await friends().filter { $0.profile == nil }
            guard let id = Set(zones.keys).subtracting(before).first, let zone = zones[id]?.id else { return print("CHECK FAIL no zone") }
            print("CHECK invitation listed", pending.contains { $0.id == id })
            do { print("CHECK same link again", try await self.link(for: id, as: me) == link) } catch { print("CHECK FAIL link again", error) }
            do {
                let mineID = CKRecord.ID(recordName: "owner", zoneID: zone)
                let place = CLLocationCoordinate2D(latitude: 47.74, longitude: -121.09)
                try await publish(me, seen: Date(), to: [id: SkierPresence(resort: "stevens-pass", coordinate: place, at: Date(), activity: .lift, plan: SkierPlan(.food))])
                var saved = Self.friend(id, try await mine.record(for: mineID))
                print("CHECK shared", saved.presence?.resort ?? "nothing", saved.presence?.coordinate?.latitude ?? 0, saved.presence?.coordinate?.longitude ?? 0, "online", saved.isOnline(), "activity", saved.presence?.activity?.rawValue ?? "none", "plan", saved.presence?.plan?.kind.rawValue ?? "none", "sport", saved.profile?.sport?.rawValue ?? "none")
                let picture = try await mine.record(for: Self.photoID(mineID)).encryptedValues["image"] as Data?
                print("CHECK photo", picture == me.photo, picture?.count ?? 0, "bytes, version", try await mine.record(for: mineID).encryptedValues["photo"] as String? == me.photoID)
                me.setPhoto(nil)
                try await publish(me, seen: nil, to: [id: nil as SkierPresence?])
                do { _ = try await mine.record(for: Self.photoID(mineID)); print("CHECK FAIL photo still there") }
                catch let error as CKError where error.code == .unknownItem { print("CHECK photo deleted true") }
                saved = Self.friend(id, try await mine.record(for: mineID))
                print("CHECK stopped sharing", saved.presence == nil, "offline", !saved.isOnline())
            } catch { print("CHECK FAIL", error) }
            try await remove(id)
            _ = try await friends()
            print("CHECK removed", Set(zones.keys) == before)
        } catch { print("CHECK FAIL", error) }
    }
    #endif

    // MARK: Records

    /// Every field is always written, so an old position never stays behind.
    private static func record(_ name: String, _ zone: CKRecordZone.ID, _ profile: SkierProfile, _ presence: SkierPresence?, seen: Date? = nil) -> CKRecord {
        let record = CKRecord(recordType: type, recordID: CKRecord.ID(recordName: name, zoneID: zone))
        let values = record.encryptedValues
        values["person"] = profile.id
        values["name"] = profile.name
        values["symbol"] = profile.symbol
        values["color"] = profile.color
        values["sport"] = profile.sport?.rawValue ?? ""
        values["photo"] = profile.photo == nil ? "" : profile.photoID ?? ""
        values["left"] = 0
        values["resort"] = presence?.resort ?? ""
        // As text: iCloud fixes a field's type by its first value, and takes a coordinate of 0 for a whole number.
        values["position"] = presence?.coordinate.map { "\($0.latitude),\($0.longitude)" } ?? ""
        values["activity"] = presence?.activity?.rawValue ?? ""
        values["plan"] = presence?.plan?.code ?? ""
        values["at"] = presence?.at ?? Date(timeIntervalSince1970: 0)
        values["seen"] = seen ?? Date(timeIntervalSince1970: 0)
        return record
    }

    private static func friend(_ id: String, _ record: CKRecord) -> Friend {
        let values = record.encryptedValues
        // Written by someone else's iPhone, so nothing is taken for granted.
        let profile = SkierProfile(id: values["person"] ?? id, name: String((values["name"] as String? ?? "Friend").prefix(30)),
                                   symbol: (values["symbol"] as String?).flatMap { SkierProfile.symbols.contains($0) ? $0 : nil } ?? SkierProfile.symbols[0], color: values["color"] ?? 0,
                                   sport: (values["sport"] as String?).flatMap(SnowSport.init))
        var presence: SkierPresence?
        if let resort = values["resort"] as String?, !resort.isEmpty, let at = values["at"] as Date? {
            var place: CLLocationCoordinate2D?
            let numbers = (values["position"] as String? ?? "").split(separator: ",").compactMap { Double($0) }
            if numbers.count == 2 {
                let c = CLLocationCoordinate2D(latitude: numbers[0], longitude: numbers[1])
                if CLLocationCoordinate2DIsValid(c) { place = c }
            }
            presence = SkierPresence(resort: resort, coordinate: place, at: min(at, Date()),
                                     activity: place == nil ? nil : (values["activity"] as String?).flatMap(SkiActivity.init),
                                     plan: place == nil ? nil : (values["plan"] as String?).flatMap(SkierPlan.init(code:)).flatMap { $0.isCurrent() ? $0 : nil })
        }
        let seen = (values["seen"] as Date?).flatMap { $0.timeIntervalSince1970 > 0 ? min($0, Date()) : nil }
        return Friend(id: id, profile: profile, presence: presence, seen: seen)
    }
}
