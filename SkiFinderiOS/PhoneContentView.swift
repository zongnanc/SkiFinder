import SwiftUI
import CoreLocation

struct PhoneContentView: View {
    @EnvironmentObject private var locator: LocationManager
    @EnvironmentObject private var forecasts: ForecastStore
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @AppStorage("passFilter") private var pass: PassFilter = .all
    @AppStorage("resultCount") private var resultCount = 15
    @AppStorage("mapsApp") private var mapsApp: MapsApp = .apple
    @State private var resorts: [Resort] = ResortStore.load()
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme
    @State private var searchText = ""
    @EnvironmentObject private var tracker: SkiTracker
    @EnvironmentObject private var friendStore: FriendStore
    private enum Tab { case resorts, tracker, profile }
    @State private var tab = Tab.resorts
    /// In the tracker, whether the map that fills the screen is dark. Nil without a map.
    @State private var nightMap: Bool?
    @State private var isSearchOpen = false
    /// The pages open on top of the list.
    @State private var pages = NavigationPath()
    /// Goes up when you tap the list's own button, to go back to the top.
    @State private var toTop = 0
    @FocusState private var isTyping: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize

    private var mapScheme: ColorScheme? { tab == .tracker ? nightMap.map { $0 ? .dark : .light } : nil }

    private var isSearching: Bool { !ResortQuery(searchText).isEmpty }

    var body: some View {
        NavigationStack(path: $pages) {
            ZStack {   // not a Group, which would make a new bottom bar, and close the keyboard, when the list changes
                switch tab {
                case .resorts: content.frame(maxWidth: .infinity, maxHeight: .infinity)
                case .tracker: TrackerView(close: { tab = .resorts }, resorts: resorts)
                case .profile: FriendsView { tab = .resorts }
                }
            }
            .onPreferenceChange(NightMap.self) { night in Task { @MainActor in nightMap = night } }
            .background(Color(.systemGroupedBackground))
            // Keeps the list from running into the clock. The tracker's map goes on behind it.
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: 0).background(mapScheme != nil ? AnyShapeStyle(.clear) : scheme == .dark ? AnyShapeStyle(.black) : AnyShapeStyle(.bar))
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            .onChange(of: friendStore.wanted, initial: true) { _, id in if id != nil { tab = .tracker } }
            .navigationTitle(tab == .profile ? "Profile" : tab == .tracker ? "Tracker" : "Resorts")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Resort.self) { resort in
                PhoneForecastView(resort: resort)
            }
            .navigationDestination(for: TrailMaps.Entry.self) { PhoneTrailMapView(entry: $0) }
        }
        .onAppear { if locator.location == nil { locator.requestLocation() } }
        // A visit to a resort ends the search. It clears once the page covers the list, so you never see it change.
        .task(id: pages.isEmpty) {
            guard isSearchOpen else { return }
            if !pages.isEmpty { try? await Task.sleep(for: .seconds(0.7)) }
            guard !Task.isCancelled else { return }
            closeSearch()
        }
    }

    private func closeSearch() {
        searchText = ""; isTyping = false; isSearchOpen = false
    }

    // MARK: Bottom bar

    /// See-through, over the list. Search turns it into the search field.
    private var bottomBar: some View {
        Group {
            if isSearchOpen {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Resort, state or country", text: $searchText)
                        .focused($isTyping).autocorrectionDisabled().submitLabel(.search)
                    Button {
                        withAnimation(.snappy) { closeSearch() }
                    } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                        // The whole end of the bar, not just the small circle.
                        .frame(width: 56, height: 58).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Close search")
                }
                .padding(.leading, 18)
                .onAppear { isTyping = true }
            } else {
                HStack(spacing: 0) {
                    Button {
                        tab = .resorts
                        withAnimation(.snappy) { isSearchOpen = true }
                    } label: { BarItem("Search", "magnifyingglass") }
                    ResortsButton(isOn: tab == .resorts) {
                        if tab == .resorts { toTop += 1 } else { tab = .resorts }
                    } showResorts: { tab = .resorts } refresh: { locator.requestLocation() }
                    Button { tab = .tracker } label: { BarItem("Tracker", "figure.skiing.downhill", isOn: tab == .tracker) }
                        .overlay {
                            // Still running while you look at something else.
                            if tracker.isOn { Circle().fill(.red).frame(width: 8, height: 8).offset(x: 15, y: -17).allowsHitTesting(false) }
                        }
                        .accessibilityAddTraits(tab == .tracker ? .isSelected : [])
                        .accessibilityValue(tracker.isOn ? "On" : "")
                    if friendStore.isAvailable {
                        Button { tab = tab == .profile ? .resorts : .profile } label: { BarItem("Profile", tab == .profile ? "person.crop.circle.fill" : "person.crop.circle", isOn: tab == .profile, photo: friendStore.profile.image) }
                            .accessibilityAddTraits(tab == .profile ? .isSelected : [])
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 58)
        .modifier(SeeThroughBar(isClear: mapScheme != nil, shape: Capsule()))
        .environment(\.colorScheme, mapScheme ?? scheme)
        .padding(.horizontal, 20).padding(.vertical, 6)
    }

    // MARK: Resorts

    @ViewBuilder
    private var content: some View {
        if isSearching {
            let results = RankedResort.search(ResortQuery(searchText), near: locator.location, in: resorts, pass: pass)
            if results.isEmpty {
                ContentUnavailableView {
                    Label("No Results", systemImage: "magnifyingglass")
                } description: {
                    Text("No \(pass == .all ? "" : "\(pass.title) Pass ")resorts match “\(searchText)”.")
                } actions: {
                    if pass != .all {
                        Button("Search All Resorts") { pass = .all }
                    }
                }
            } else {
                resortList(results)
            }
        } else if let message = locator.errorMessage, locator.location == nil {
            VStack(spacing: 14) {
                Image(systemName: "location.slash").font(.system(size: 44)).foregroundStyle(.secondary)
                Text(message).multilineTextAlignment(.center)
                if locator.isDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings") { openURL(url) }
                }
                Button("Try Again") { locator.requestLocation() }.buttonStyle(.borderedProminent)
            }
            .padding()
        } else if locator.location == nil {
            VStack(spacing: 12) {
                ProgressView()
                Text("Finding your location…").foregroundStyle(.secondary)
            }
        } else {
            resortList(RankedResort.nearest(to: locator.location, in: resorts, pass: pass, count: resultCount))
        }
    }

    /// VoiceOver and very large text get a plain list, where nothing folds.
    @ViewBuilder
    private func resortList(_ items: [RankedResort]) -> some View {
        if voiceOver || typeSize.isAccessibilitySize { plainList(items) } else { foldingList(items) }
    }

    private func foldingList(_ items: [RankedResort]) -> some View {
        FoldingResortList(items: items, topic: "\(pass.rawValue) \(searchText) \(toTop)") {
            HStack {
                Text(isSearching ? "Results" : "Nearest Resorts").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                about
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.top, 8).padding(.bottom, 4)
        } footer: {
            EmptyView()
        } card: { item in
            NavigationLink(value: item.resort) {
                PhoneResortRow(item: item, unit: unit, days: forecasts.days(for: item.resort), isCard: true)
            }
            .buttonStyle(.plain)
            .contextMenu { mapButtons(for: item.resort) }
            .overlay(alignment: .topTrailing) {
                Button { open(item.resort, in: mapsApp) } label: {
                    Image(systemName: "map").font(.subheadline).foregroundStyle(.tint).frame(width: 44, height: 32)
                }
                .padding(.top, 34).padding(.trailing, 4)
                .accessibilityLabel("Open \(item.resort.name) in \(mapsApp.title)")
            }
            .padding(.horizontal, 16)
            .task(id: item.resort.id) { await forecasts.load(item.resort) }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { locator.requestLocation() }
    }

    private func plainList(_ items: [RankedResort]) -> some View {
        List {
            Section {
                ForEach(items) { item in
                    NavigationLink(value: item.resort) {
                        PhoneResortRow(item: item, unit: unit, days: forecasts.days(for: item.resort))
                    }
                    .task(id: item.resort.id) { await forecasts.load(item.resort) }
                    .contextMenu { mapButtons(for: item.resort) }
                }
            } header: {
                HStack { Text(isSearching ? "Results" : "Nearest Resorts"); Spacer(); about }.textCase(nil)
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { locator.requestLocation() }
    }

    private var about: some View {
        InfoButton(title: "Resorts", notes: [
            InfoNote("hand.tap", "Tap a resort for its resort map and 14-day forecast."),
            InfoNote("map", "Tap the small map to open the resort in \(mapsApp.title)."),
            InfoNote("line.3.horizontal.decrease", "Hold the three lines at the bottom to filter by pass, or to change units."),
            InfoNote("snowflake", "Numbers are new snow that day. The colors show the snow at the resort:"),
        ] + InfoNote.snowColors) { DataCredits() }
    }

    @ViewBuilder
    private func mapButtons(for resort: Resort) -> some View {
        ForEach(MapsApp.allCases) { app in
            Button {
                open(resort, in: app)
            } label: {
                Label("Open in \(app.title)", systemImage: "map")
            }
        }
    }

    private func open(_ resort: Resort, in app: MapsApp) {
        if let url = app.url(for: resort) { openURL(url) }
    }
}

/// See-through glass on iOS 26, a see-through blur before that.
struct SeeThroughBar<Outline: InsettableShape>: ViewModifier {
    /// Right on a map that fills the screen. Glass turns white over snow, so there it's only a thin edge and a hint of a fill.
    var isClear = false
    let shape: Outline
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let edge = scheme == .dark ? Color(UIColor.nightEdge) : .white
        // Never two versions of the content, which would close an open menu when the bar changes.
        let print = content.modifier(MapPrint(isNight: scheme == .dark, isOn: isClear)).background {
            if isClear { shape.fill(edge.opacity(0.3)).overlay(shape.strokeBorder((scheme == .dark ? Color.white : .black).opacity(0.13), lineWidth: 1)) }
        }
        if #available(iOS 26, *) {
            // The tint can't be seen. Without a change in it, the glass stays light when the app turns black.
            print.glassEffect(isClear ? .identity : .regular.interactive().tint((scheme == .dark ? Color.black : .white).opacity(0.01)), in: shape)
        } else {
            print.background(.ultraThinMaterial.opacity(isClear ? 0 : 1), in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(isClear ? 0 : 0.1)))
                .shadow(color: .black.opacity(isClear ? 0 : 0.15), radius: 10, y: 3)
        }
    }
}

struct PhoneResortRow: View {
    let item: RankedResort
    let unit: DistanceUnit
    let days: [ForecastDay]?
    /// False in a plain list, which draws its own background.
    var isCard = false

    var body: some View {
        if isCard {
            let sheet = RoundedRectangle(cornerRadius: 16)
            content(spacing: 8)
                .padding(.horizontal, 14).padding(.top, 11)
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipShape(sheet)
                // Solid, because it covers the cards behind it. The edge and shadow separate them.
                .background {
                    sheet.fill(Color(.secondarySystemGroupedBackground)).shadow(color: .black.opacity(0.14), radius: 2)
                }
                .overlay { sheet.strokeBorder(Color(.separator).opacity(0.6), lineWidth: 0.5) }
                .contentShape(sheet)
        } else {
            content(spacing: 6).padding(.vertical, 2)
        }
    }

    private func content(spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.resort.name).font(.headline).lineLimit(1)
                PassBadges(resort: item.resort)
                Spacer()
                Text(item.distanceText(unit))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("\(item.resort.region), \(item.resort.country)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.trailing, isCard ? 40 : 0)
                PhoneForecastStrip(days: days, imperial: unit == .miles)
            }
        }
    }
}

/// iPhone row strip: 7 days visible, swipe sideways to page to the next week.
struct PhoneForecastStrip: View {
    let days: [ForecastDay]?
    let imperial: Bool

    var body: some View {
        if let days, !days.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(days) { day in
                        cell(day)
                            .containerRelativeFrame(.horizontal, count: 7, spacing: 0)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .frame(height: 52)
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 52)
        }
    }

    private func cell(_ day: ForecastDay) -> some View {
        let snowy = day.snowfallCm >= (imperial ? 1.27 : 0.5)
        let isToday = Calendar.current.isDateInToday(day.date)
        return VStack(spacing: 2) {
            let nextWeek = day.date > Calendar.current.date(byAdding: .day, value: 6, to: .now)!
            Text(isToday ? "Today" : nextWeek ? day.date.formatted(.dateTime.weekday(.abbreviated).day())
                                              : day.date.formatted(.dateTime.weekday(.abbreviated)))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isToday ? Color.accentColor : .secondary)
            WeatherSymbol.image(for: day.weatherCode)
                .font(.system(size: 17))
                .frame(height: 20)
            if snowy {
                Text(Units.snow(cm: day.snowfallCm, imperial: imperial))
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(QualityKey(day: day).color)
            } else {
                Circle().fill(QualityKey(day: day).color.opacity(0.8)).frame(width: 5, height: 5).frame(height: 13)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// A button in the bar at the bottom.
private struct BarItem: View {
    let title: String, symbol: String
    var isOn = false
    var photo: UIImage?

    init(_ title: String, _ symbol: String, isOn: Bool = false, photo: UIImage? = nil) {
        (self.title, self.symbol, self.isOn, self.photo) = (title, symbol, isOn, photo)
    }

    var body: some View {
        VStack(spacing: 3) {
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill().frame(width: 25, height: 25).clipShape(Circle())
                    .overlay(Circle().strokeBorder(isOn ? Color.accentColor : .clear, lineWidth: 2)).frame(height: 24)
            } else {
                Image(systemName: symbol).font(.system(size: 20, weight: .medium)).frame(height: 24)
            }
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(isOn ? Color.accentColor : .primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

/// A tap goes to the resorts. Holding it opens the filters.
private struct ResortsButton: View {
    let isOn: Bool
    let open: () -> Void, showResorts: () -> Void, refresh: () -> Void
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @AppStorage("passFilter") private var pass: PassFilter = .all
    @AppStorage("resultCount") private var count = 15
    @AppStorage("mapsApp") private var app: MapsApp = .apple
    @AppStorage("mapLight") private var light: MapLight = .automatic

    var body: some View {
        BarItem(pass == .all ? "Resorts" : pass.title, "line.3.horizontal.decrease", isOn: isOn)
            .accessibilityHidden(true)
            .overlay {
                HoldMenu(choices: .init(pass: pass, count: count, unit: unit, app: app, light: light), isOn: isOn, tap: open, refresh: refresh) { new in
                    if new.pass != pass { pass = new.pass; showResorts() }
                    (count, unit, app, light) = (new.count, new.unit, new.app, new.light)
                }
            }
    }
}

/// The invisible button that opens the filters. It's made with UIKit because a SwiftUI menu folds an open list of choices whenever the page is drawn again,
/// which happens with every new position while the tracker is on. Here the menu only changes when a choice does.
private struct HoldMenu: UIViewRepresentable {
    struct Choices: Equatable {
        var pass: PassFilter, count: Int, unit: DistanceUnit, app: MapsApp, light: MapLight
    }

    let choices: Choices
    let isOn: Bool
    let tap: () -> Void, refresh: () -> Void
    let choose: (Choices) -> Void

    @MainActor
    final class Coordinator {
        var now: HoldMenu
        var shown: Choices?
        init(_ now: HoldMenu) { self.now = now }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom), coordinator = context.coordinator
        button.addAction(UIAction { [weak coordinator] _ in coordinator?.now.tap() }, for: .touchUpInside)
        button.isAccessibilityElement = true
        button.accessibilityHint = "Hold for filters"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.now = self
        button.accessibilityLabel = choices.pass == .all ? "Resorts" : "Resorts, \(choices.pass.title) Pass only"
        button.accessibilityTraits = isOn ? [.button, .selected] : .button
        guard context.coordinator.shown != choices else { return }
        context.coordinator.shown = choices
        button.menu = menu(context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }

    private func menu(_ coordinator: Coordinator) -> UIMenu {
        func list<Value: Equatable>(_ title: String, _ key: WritableKeyPath<Choices, Value>, _ all: [(Value, String)], isInline: Bool = false) -> UIMenu {
            UIMenu(title: title, options: isInline ? [.displayInline, .singleSelection] : .singleSelection, children: all.map { value, name in
                UIAction(title: name, state: choices[keyPath: key] == value ? .on : .off) { [weak coordinator] _ in
                    guard let now = coordinator?.now else { return }
                    var new = now.choices
                    new[keyPath: key] = value
                    now.choose(new)
                }
            })
        }
        return UIMenu(children: [
            list("", \.pass, PassFilter.allCases.map { ($0, $0 == .all ? "All resorts" : "\($0.title) Pass only") }, isInline: true),
            list("Show", \.count, [10, 15, 25, 50].map { ($0, "\($0) resorts") }),
            list("Units", \.unit, DistanceUnit.allCases.map { ($0, $0 == .miles ? "Miles, °F, inches" : "Kilometers, °C, cm") }),
            list("Map opens in", \.app, MapsApp.allCases.map { ($0, $0.title) }),
            list("Day and night", \.light, MapLight.allCases.map { ($0, $0.title) }),
            UIAction(title: "Refresh Location", image: UIImage(systemName: "location")) { [weak coordinator] _ in coordinator?.now.refresh() },
        ])
    }
}
