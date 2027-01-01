import SwiftUI
import CoreLocation
import MapKit

/// A resort's trail map, opened from its page.
struct PhoneTrailMapView: View {
    let entry: TrailMaps.Entry
    @EnvironmentObject private var tracker: SkiTracker
    /// The height of the tracker's card, with the space below it.
    @State private var card = 0.0
    @State private var isNight = false

    var body: some View {
        ResortMap(entry: entry, card: tracker.resort == entry ? card : 0)
            .overlay(alignment: .bottom) {
                if tracker.resort == entry {
                    SkiTrackerStatus(convention: TrailMaps.map(for: entry)?.convention)
                        .padding(14)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                        .padding(.horizontal, 12).padding(.bottom, 4)
                        .onGeometryChange(for: Double.self) { $0.size.height } action: { card = $0 }
                        .environment(\.colorScheme, isNight ? .dark : .light)
                }
            }
            .onPreferenceChange(NightMap.self) { night in Task { @MainActor in isNight = night ?? false } }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            // The map fills the screen, and only the title and buttons are on top. They go with the map, which can be dark while the app is light, or the other way around.
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(isNight ? .dark : .light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(entry.name).font(.headline).lineLimit(1).foregroundStyle(isNight ? .white : .black)
                        .modifier(MapPrint(isNight: isNight))
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .topBarTrailing) { LegendButton(entry: entry) }
            }
    }
}

/// Whether the map on the page is dark right now. Nil without a map.
struct NightMap: PreferenceKey {
    static let defaultValue: Bool? = nil
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) { value = nextValue() ?? value }
}

/// A see-through circle for a button right on the map.
struct MapCircle: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(width: 44, height: 44).contentShape(Circle()).modifier(SeeThroughBar(isClear: true, shape: Circle()))
    }
}

/// A glow around print that lies right on the map, so it can be read over anything.
struct MapPrint: ViewModifier {
    let isNight: Bool
    var isOn = true

    func body(content: Content) -> some View {
        let edge = !isOn ? .clear : isNight ? Color(UIColor.nightEdge) : .white
        content.shadow(color: edge, radius: 1).shadow(color: edge, radius: 2).shadow(color: edge.opacity(0.9), radius: 6)
    }
}

struct LegendButton: View {
    let entry: TrailMaps.Entry
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: { Label("Legend", systemImage: "info.circle") }
            .popover(isPresented: $isOpen) {
                if let map = TrailMaps.map(for: entry) { TrailMapLegend(map: map).presentationCompactAdaptation(.popover) }
            }
    }
}

/// The trail map with you, your friends and the map buttons on it.
struct ResortMap: View {
    let entry: TrailMaps.Entry
    /// Room to leave at the bottom for a button over the map. 0 on a resort's own page.
    var bottomRoom: CGFloat = 0
    /// What a card over the map covers at the bottom.
    var card = 0.0
    /// What print over the map covers at the top.
    var header = 0.0
    @EnvironmentObject private var tracker: SkiTracker
    @State private var map: TrailMap?
    @State private var failed = false
    @State private var selection: TrailFeature?
    @AppStorage("trailMapFlat") private var isFlat = false
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    /// Zoomed in on your position right now.
    @State private var following = false
    /// Whether the map returns to the close-up by itself after you've looked around.
    @State private var autoFocus = true
    @State private var refocus: Task<Void, Never>?
    @EnvironmentObject private var friendStore: FriendStore
    @EnvironmentObject private var forecasts: ForecastStore
    @State private var resort: Resort?
    /// For the weather of this hour, and for day or night.
    @State private var now = Date()
    @AppStorage("mapLight") private var light: MapLight = .automatic
    @State private var focus: Friend.ID?
    @State private var focusRequest = 0
    @State private var fit = 0
    @State private var notice: String?
    @State private var isPlanning = false

    private var isHere: Bool { tracker.resort == entry }

    /// In the tab, Start draws the map on the snow and Stop wipes it off. A resort's own page always has the whole map.
    private var isDrawn: Bool { bottomRoom == 0 || tracker.isOn }

    private var friends: [Friend] { isHere ? friendStore.nearby : [] }

    private var dots: [FriendDot] {
        friends.compactMap { friend in
            guard let profile = friend.profile, let presence = friend.presence, let place = presence.coordinate else { return nil }
            return FriendDot(id: friend.id, name: profile.name, look: SkierLook(profile), coordinate: place, at: presence.at,
                             isStale: Date().timeIntervalSince(presence.at) > FriendSharing.stale, activity: presence.activity, plan: presence.plan?.kind)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let map {
                Group {
                    if !isFlat, map.elevation != nil { MountainMap(map: canvas(map)) } else { canvas(map) }
                }
                    .ignoresSafeArea()
                    .overlay {
                        // A tap anywhere else closes the list of plans.
                        if isPlanning {
                            Color.clear.contentShape(Rectangle())
                                .onTapGesture { withAnimation(.snappy(duration: 0.2)) { isPlanning = false } }
                                .accessibilityHidden(true)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) { buttons }
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 0) {
                            if !friends.isEmpty { FriendsBar(friends: friends, show: show) }
                            // On the flat map, Apple's distance scale is above it while you zoom.
                            if let hour { WeatherNote(hour: hour, unit: unit, backing: isFlat ? 0.8 : 0.5, isNight: isNight, isMoon: MapLight.isNight(at: now, in: resort?.clock ?? .current)).padding(.leading, 12).padding(.top, !friends.isEmpty ? 2 : isFlat ? 36 : 10) }
                        }
                    }
                    .overlay(alignment: .top) {
                        if let notice {
                            Text(notice).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                                .padding(.horizontal, 20).padding(.top, (friends.isEmpty ? 10 : 62) + (hour == nil ? 0 : 76))
                                .transition(.opacity)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let selection {
                            TrailFeatureLabel(feature: selection, convention: map.convention, elevation: map.elevation)
                                .padding(10)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                                .padding(.leading, 12).padding(.bottom, max(34, bottomRoom, card + 26)).padding(.trailing, 70)
                        }
                    }
                    // What lies on the map goes with it.
                    .environment(\.colorScheme, isNight ? .dark : .light)
            } else if failed {
                ContentUnavailableView("Map Unavailable", systemImage: "map", description: Text("This resort map couldn't be opened."))
            } else {
                Spacer()
            }
        }
        .onAppear {
            guard map == nil else { return }
            // Before the map, which opens light or dark.
            resort = TrailMaps.resort(for: entry)
            map = TrailMaps.map(for: entry)
            failed = map == nil
            following = isHere
        }
        .onChange(of: isHere) { _, here in
            refocus?.cancel()
            autoFocus = true
            following = here
            isPlanning = false
        }
        .onChange(of: friendStore.wanted, initial: true) { showWanted() }
        .onChange(of: isHere && !friendStore.isPaused && friendStore.friends.contains { $0.profile != nil }, initial: true) { _, canHear in
            if canHear { PlanNotifier.shared.askPermission() }
        }
        .onChange(of: isDrawn) { selection = nil }
        .onDisappear { refocus?.cancel() }
        .preference(key: NightMap.self, value: map == nil ? nil : isNight)
        .task(id: entry) {
            let here = TrailMaps.resort(for: entry)
            // The store asks for new hours at most every half hour. What falls changes when the next hour starts.
            // Night and day start on the hour too, but some clocks, such as Newfoundland's, are half an hour off.
            // Without a forecast, it tries again after a minute.
            while !Task.isCancelled {
                now = Date()
                await forecasts.loadHours(here)
                let rest = 1800 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1800)
                let isMissing = forecasts.hour(for: here, at: now) == nil
                try? await Task.sleep(for: .seconds(min(isMissing ? 60 : 10 * 60, rest + 1)))
            }
        }
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation { notice = nil } }
        }
    }

    private var isNight: Bool { resort.map { light.isNight(at: now, in: $0.clock) } ?? false }

    /// This hour's forecast.
    private var hour: ForecastHour? { resort.flatMap { forecasts.hour(for: $0, at: now) } }

    private func canvas(_ map: TrailMap) -> TrailMapCanvas {
        TrailMapCanvas(map: map, unit: unit, selection: $selection,
                       position: tracker.position, me: SkierLook(friendStore.profile), activity: tracker.activity, plan: friendStore.plan?.kind, sky: hour.flatMap(SkyWeather.init), friends: dots, isNight: isNight, isDrawn: isDrawn,
                       focus: focus, focusRequest: focusRequest, following: $following,
                       onHandsOff: refocusSoon, fitRequest: fit, covered: bottomRoom > 0 ? 76 : card, coveredTop: header)
    }

    private func show(_ friend: Friend) {
        following = false
        focus = friend.id
        focusRequest += 1
        refocusSoon()
    }

    /// The friend whose notification was tapped.
    private func showWanted() {
        guard let id = friendStore.wanted, isHere else { return }
        friendStore.wanted = nil
        // After the map has opened and zoomed in on you.
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            if let friend = friends.first(where: { $0.id == id }) { show(friend) }
        }
    }

    /// Zooms back in on you 5 seconds after the last touch.
    private func refocusSoon() {
        refocus?.cancel()
        guard isHere, autoFocus else { return }
        refocus = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, isHere, autoFocus { following = true }
        }
    }

    private func toggleFocus() {
        refocus?.cancel()
        autoFocus = !(autoFocus && following)
        following = autoFocus
    }

    private var buttons: some View {
        VStack(spacing: 0) {
            if isHere, friendStore.isAvailable {
                PlanButton(isOpen: $isPlanning) { text in withAnimation { notice = text } }
                Divider()
            }
            if map?.elevation != nil {
                button(isFlat ? "Show 3D map" : "Show flat map", isFlat ? "view.3d" : "view.2d") { isFlat.toggle() }
                Divider()
            }
            button("Show whole resort", "arrow.up.left.and.arrow.down.right") { following = false; fit += 1; refocusSoon() }
            if isHere {
                Divider()
                button(autoFocus && following ? "Stop following me" : "Zoom in on me", autoFocus ? "location.fill" : "location", action: toggleFocus)
            }
        }
        .frame(width: 44)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        .padding(.trailing, 10).padding(.bottom, max(34, card + 26))
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 44, height: 44) }
            .accessibilityLabel(title)
    }
}

/// This hour's weather in small print, in a corner of the map. The print goes with the map, which doesn't follow dark mode.
struct WeatherNote: View {
    let hour: ForecastHour
    let unit: DistanceUnit
    /// How strong the white behind it is. Trees on the flat map need more than the sky does.
    let backing: Double
    /// Whether the map is dark, and whether the moon is up, which can differ when the map is always light or dark.
    let isNight: Bool, isMoon: Bool

    private var imperial: Bool { unit == .miles }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            row(hour.symbol(isNight: isMoon), Units.temp(c: hour.tempC, imperial: imperial))
            row("wind", "\(Units.compass(hour.windDirection)) \(Units.speed(kmh: hour.windKmh, imperial: imperial))")
            if hour.hasSnow { row("snowflake", imperial ? inches(hour.snowfallCm / 2.54, 1) : String(format: "%.1f cm", hour.snowfallCm)) }
            if hour.hasRain { row("drop", imperial ? inches(hour.rainMm / 25.4, 2) : String(format: "%.1f mm", hour.rainMm)) }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Color(white: isNight ? 0.93 : 0.16))
        .padding(.leading, 5).padding(.trailing, 8).padding(.vertical, 5)
        .background((isNight ? Color(UIColor.nightEdge) : .white).opacity(backing), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .allowsHitTesting(false)
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).frame(width: 15)
            Text(text)
        }
    }

    /// Small amounts never read as none.
    private func inches(_ amount: Double, _ digits: Int) -> String {
        let least = pow(10, -Double(digits))
        return amount < least ? "<\(String(format: "%.\(digits)f", least)) in" : String(format: "%.\(digits)f in", amount)
    }

    private var spoken: String {
        var all = ["This hour's weather", Units.temp(c: hour.tempC, imperial: imperial),
                   "wind \(Units.compass(hour.windDirection)) \(Units.speed(kmh: hour.windKmh, imperial: imperial))"]
        if hour.hasSnow { all.append("snow") }
        if hour.hasRain { all.append("rain") }
        return all.joined(separator: ", ")
    }
}

/// What the ski tracker is doing right now, and where you are on the mountain.
struct SkiTrackerStatus: View {
    var convention: String?
    /// For print right on the map, where gray can't be read.
    var ink: Color?
    @EnvironmentObject private var friendStore: FriendStore
    @EnvironmentObject private var tracker: SkiTracker
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(status).font(.subheadline).modifier(SmallPrint(ink: ink))
            if tracker.state == .needsPermission || tracker.state == .needsPreciseLocation,
               let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }.font(.callout).buttonStyle(.borderless)
            }
            if let fix = tracker.position {
                HStack {
                    if let run = tracker.nearby { TrailFeatureLabel(feature: run, convention: convention ?? "north_america", ink: ink) }
                    else { Text("Between runs").font(.headline).foregroundStyle(ink ?? .secondary) }
                    Spacer()
                    stat("Speed", fix.speed >= 0 ? Units.speed(kmh: fix.speed * 3.6, imperial: unit == .miles) : "–")
                    stat("Elevation", tracker.elevation.map(unit.height) ?? "–")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var status: String {
        switch tracker.state {
        case .off: return "Tracker off"
        case .needsPermission: return "SkiFinder isn't allowed to use your location."
        case .needsPreciseLocation: return "Turn on Precise Location for SkiFinder in Settings."
        case .checking: return "Finding you…"
        case .outside: return "Tracker on, not at the runs yet"
        case .tracking:
            let names = friendStore.nearby.compactMap(\.profile?.name)
            return names.isEmpty ? "Tracking you" : "Tracking you, sharing with \(names.formatted(.list(type: .and)))"
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value).font(.subheadline.weight(.semibold).monospacedDigit())
            Text(title).font(.caption2).modifier(SmallPrint(ink: ink))
        }
        .padding(.leading, 10)
    }
}

extension SkierLook {
    init(_ profile: SkierProfile) { self.init(symbol: profile.symbol, photo: profile.image, color: profile.uiColor, sport: profile.sport ?? .ski) }
}
