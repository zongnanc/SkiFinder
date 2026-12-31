import SwiftUI

/// Compact drop-down shown from the menu bar icon: nearest resorts with a 7-day snow strip.
struct MenuBarPanel: View {
    @EnvironmentObject private var locator: LocationManager
    @EnvironmentObject private var forecasts: ForecastStore
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @AppStorage("passFilter") private var pass: PassFilter = .all
    @Environment(\.openWindow) private var openWindow
    @State private var resorts: [Resort] = ResortStore.load()

    @State private var searchText = ""

    private var isSearching: Bool { !ResortQuery(searchText).isEmpty }

    private var shown: [RankedResort] {
        isSearching
            ? RankedResort.search(ResortQuery(searchText), near: locator.location, in: resorts, pass: pass, count: 8)
            : RankedResort.nearest(to: locator.location, in: resorts, pass: pass, count: 8)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "mountain.2.fill").foregroundStyle(.blue)
                Text("Nearest Ski Resorts").font(.headline)
                Spacer()
                Picker("Pass", selection: $pass) {
                    ForEach(PassFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .fixedSize()
                .help("Show all resorts, or only Ikon or Epic Pass resorts")
                Button {
                    locator.requestLocation()
                } label: {
                    Image(systemName: "location.circle")
                }
                .buttonStyle(.borderless)
                .help("Get my current location again")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            ResortSearchField(text: $searchText)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            Divider()

            let items = shown
            if isSearching && items.isEmpty {
                NoSearchResults(text: searchText, pass: $pass)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if !isSearching && locator.location == nil {
                VStack(spacing: 8) {
                    if let message = locator.errorMessage {
                        Text(message).font(.callout).multilineTextAlignment(.center)
                        Button("Try Again") { locator.requestLocation() }
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Finding your location…").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 120)
                .padding()
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        row(item)
                            .task(id: item.resort.id) { await forecasts.load(item.resort) }
                        if item.rank < items.count { Divider().padding(.leading, 12) }
                    }
                }
            }

            Divider()
            HStack {
                Button("Open SkiFinder") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Text("Hover a day for details").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 600)
        .onAppear {
            if locator.location == nil { locator.requestLocation() }
        }
    }

    private func row(_ item: RankedResort) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.resort.name).font(.callout.weight(.semibold)).lineLimit(1)
                    PassBadges(resort: item.resort)
                }
                Text(item.distanceText(unit)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            ForecastStrip(days: forecasts.days(for: item.resort), imperial: unit == .miles)
            MapButton(resort: item.resort)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
