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
    @State private var searchText = ""
    @EnvironmentObject private var tracker: SkiTracker

    private var trackedConvention: String {
        tracker.resort.flatMap(TrailMaps.map)?.convention ?? "north_america"
    }

    private var isSearching: Bool { !ResortQuery(searchText).isEmpty }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Nearest Resorts")
                .toolbar { toolbar }
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Resort, state or country")
                .autocorrectionDisabled()
                .navigationDestination(for: Resort.self) { resort in
                    PhoneForecastView(resort: resort)
                }
                .navigationDestination(for: TrailMaps.Entry.self) { PhoneTrailMapView(entry: $0) }
        }
        .onAppear { if locator.location == nil { locator.requestLocation() } }
    }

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

    private func resortList(_ items: [RankedResort]) -> some View {
        List {
            if !isSearching {
                Section {
                    SkiTrackerCard(convention: trackedConvention)
                    if let here = tracker.resort {
                        NavigationLink(value: here) { Label("Show Me on the Trail Map", systemImage: "map") }
                    }
                }
            }
            Section {
                ForEach(items) { item in
                    NavigationLink(value: item.resort) {
                        PhoneResortRow(item: item, unit: unit, days: forecasts.days(for: item.resort))
                    }
                    .task(id: item.resort.id) { await forecasts.load(item.resort) }
                    .contextMenu { mapButtons(for: item.resort) }
                    .swipeActions(edge: .trailing) {
                        Button {
                            open(item.resort, in: mapsApp)
                        } label: {
                            Label("Map", systemImage: "map")
                        }
                        .tint(.blue)
                    }
                }
            } header: {
                QualityLegend(fontSize: 11).textCase(nil)
            } footer: {
                Text("Resorts © OpenSkiMap contributors (ODbL). Weather by Open-Meteo.com (CC BY 4.0). Tap a resort for its trail map and 14-day forecast; swipe left to open the map.")
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { locator.requestLocation() }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Pass", selection: $pass) {
                    ForEach(PassFilter.allCases) { Text($0 == .all ? "All resorts" : "\($0.title) Pass only").tag($0) }
                }
            } label: {
                switch pass {
                case .all: Label("All passes", systemImage: "ticket").labelStyle(.titleAndIcon).font(.subheadline.weight(.semibold))
                case .ikon: IkonBadge()
                case .epic: EpicBadge()
                }
            }
            .accessibilityLabel("Filter by ski pass")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Units", selection: $unit) {
                    ForEach(DistanceUnit.allCases) { Text($0 == .miles ? "Miles, °F, inches" : "Kilometers, °C, cm").tag($0) }
                }
                Picker("Map opens in", selection: $mapsApp) {
                    ForEach(MapsApp.allCases) { Text($0.title).tag($0) }
                }
                Picker("Show", selection: $resultCount) {
                    ForEach([10, 15, 25, 50], id: \.self) { Text("\($0) resorts").tag($0) }
                }
                Button {
                    locator.requestLocation()
                } label: {
                    Label("Refresh Location", systemImage: "location")
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
        }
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

struct PhoneResortRow: View {
    let item: RankedResort
    let unit: DistanceUnit
    let days: [ForecastDay]?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.resort.name).font(.headline).lineLimit(1)
                PassBadges(resort: item.resort)
                Spacer()
                Text(item.distanceText(unit))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("\(item.resort.region), \(item.resort.country)")
                .font(.caption).foregroundStyle(.secondary)
            PhoneForecastStrip(days: days, imperial: unit == .miles)
        }
        .padding(.vertical, 2)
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
