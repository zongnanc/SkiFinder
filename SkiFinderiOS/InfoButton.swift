import SwiftUI

/// One short explanation.
struct InfoNote: Identifiable {
    let symbol: String
    let text: String
    var color: Color = .accentColor
    var id: String { text }

    init(_ symbol: String, _ text: String, color: Color = .accentColor) {
        self.symbol = symbol
        self.text = text
        self.color = color
    }
}

/// A circle "i". Explanations wait behind it, so screens show only what you came for.
/// Problems, and questions about sharing your location, don't belong in here.
struct InfoButton<Extra: View>: View {
    let title: String
    let notes: [InfoNote]
    /// Right on a map, where it gets a see-through circle.
    var isOnMap = false
    @ViewBuilder let extra: Extra
    @State private var isOpen = false
    /// In the lower half of the screen, where there's more room above.
    @State private var isLow = false

    var body: some View {
        Button { isOpen = true } label: {
            if isOnMap {
                Image(systemName: "info").font(.title3.weight(.medium)).modifier(MapCircle())
            } else {
                Image(systemName: "info.circle").imageScale(.large).frame(width: 44, height: 36).contentShape(Rectangle())
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel("About \(title)")
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).midY > UIScreen.main.bounds.midY } action: { isLow = $0 }
        .popover(isPresented: $isOpen, arrowEdge: isLow ? .bottom : .top) {
            // Scrolls only when it's too tall, such as with very large text.
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
            .presentationCompactAdaptation(.popover)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(notes) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: note.symbol).foregroundStyle(note.color).frame(width: 22).accessibilityHidden(true)
                        Text(note.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
            extra
        }
        .frame(width: 310, alignment: .leading)
        .foregroundStyle(Color.primary)
        .textCase(nil)
        .multilineTextAlignment(.leading)
    }
}

extension InfoButton where Extra == EmptyView {
    init(_ title: String, _ notes: [InfoNote]) {
        self.init(title: title, notes: notes) { EmptyView() }
    }
}

extension InfoNote {
    /// What the snow colors mean, the same everywhere.
    static let snowColors = [
        InfoNote("circle.fill", "Powder: 6 inches (15 cm) or more of new snow", color: QualityKey.powder.color),
        InfoNote("circle.fill", "Good: a base of 40 inches (1 m) or more", color: QualityKey.good.color),
        InfoNote("circle.fill", "Fair: a base of 20 to 40 inches (50 cm to 1 m), or not known", color: QualityKey.fair.color),
        InfoNote("circle.fill", "Thin: a base under 20 inches (50 cm)", color: QualityKey.poor.color),
    ]
}

/// Who the data comes from.
struct DataCredits: View {
    var resorts = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if resorts { CreditLink("Resorts © OpenSkiMap contributors (ODbL)", "https://openskimap.org") }
            CreditLink("Weather by Open-Meteo.com (CC BY 4.0)", "https://open-meteo.com")
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
    }
}
