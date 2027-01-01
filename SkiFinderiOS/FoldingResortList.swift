import SwiftUI

/// Where every card is, for any scroll position. Up to five cards in the middle of the screen are open.
/// The rest lie behind the first and last open card like a stack of paper, with only their blank edges showing.
/// Open cards move with the finger like in any list, so only the stacked ones have to be held in place.
struct FoldingLayout: Equatable {
    var count: Int
    /// The height of a card and the gap below it.
    var full: CGFloat
    var header: CGFloat
    var viewport: CGFloat

    static let edge: CGFloat = 5, edges: CGFloat = 4
    /// The room a stack's edges take.
    var stack: CGFloat { Self.edge * Self.edges }

    /// Five where they fit. Fewer on a small iPhone or above the keyboard.
    var open: Int { min(count, max(2, min(5, Int((viewport - 2 * stack) / max(full, 1))))) }
    private var half: CGFloat { CGFloat(open - 1) / 2 }
    /// How far you scroll before cards start to stack: until the open ones are in the middle of the screen.
    var lead: CGFloat { max(0, header + stack + CGFloat(open) * full / 2 - viewport / 2) }
    /// The scroll position at which the last cards are open.
    var end: CGFloat { lead + CGFloat(count - open) * full }
    var height: CGFloat { CGFloat(count) * full + 2 * stack }

    /// The middle of the open cards, as a card number with a fraction.
    func focus(_ offset: CGFloat) -> CGFloat {
        half + min(max((offset - lead) / max(full, 1), 0), CGFloat(count - open))
    }

    /// How deep a card is in a stack (0 is open), and how far to move it from its place in the list to get there.
    /// `top` is where that place is on the screen now.
    func place(_ index: Int, top: CGFloat) -> (depth: CGFloat, shift: CGFloat) {
        let offset = header + stack + CGFloat(index) * full - top
        let distance = CGFloat(index) - focus(offset)
        let depth = abs(distance) - half
        guard depth > 0 else { return (0, 0) }
        let shift = min(depth, Self.edges) * Self.edge - depth * full
        return (depth, distance < 0 ? -shift : shift)
    }

    /// Stops between two cards would leave one half covered.
    func snapped(_ offset: CGFloat) -> CGFloat {
        guard offset > lead, offset < end else { return offset }
        return min(end, lead + ((offset - lead) / full).rounded() * full)
    }
}

private struct FoldingSnap: ScrollTargetBehavior {
    let layout: FoldingLayout
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        target.rect.origin.y = layout.snapped(target.rect.origin.y)
    }
}

/// Tells which card is in the middle, each time that changes.
private struct FocusReader: ViewModifier {
    let layout: FoldingLayout
    @Binding var focus: Int

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Int.self) { [layout] in
                Int(layout.focus($0.contentOffset.y + $0.contentInsets.top))
            } action: { focus = $1 }
        } else {
            content.background(ScrollWatcher {
                let now = Int(layout.focus($0))
                if now != focus { focus = now }
            })
        }
    }
}

/// iOS 17 has no way to ask a ScrollView, so this asks the UIScrollView behind it.
private struct ScrollWatcher: UIViewRepresentable {
    let changed: (CGFloat) -> Void

    final class Probe: UIView {
        var changed: ((CGFloat) -> Void)?
        private var watching: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard window != nil else { watching = nil; return }
            var parent = superview
            while let view = parent {
                if let scroll = Self.scrollView(in: view) {
                    watching = scroll.observe(\.contentOffset, options: [.initial, .new]) { [weak self] scroll, _ in
                        let y = scroll.contentOffset.y + scroll.adjustedContentInset.top
                        DispatchQueue.main.async { self?.changed?(y) }
                    }
                    return
                }
                parent = view.superview
            }
        }

        private static func scrollView(in view: UIView) -> UIScrollView? {
            for child in view.subviews {
                if let scroll = child as? UIScrollView { return scroll }
                if let scroll = scrollView(in: child) { return scroll }
            }
            return nil
        }
    }

    func makeUIView(context: Context) -> Probe { let probe = Probe(); probe.isUserInteractionEnabled = false; return probe }
    func updateUIView(_ view: Probe, context: Context) { view.changed = changed }
}

private struct HeaderKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A list that opens the cards in the middle of the screen and stacks the others behind them.
struct FoldingResortList<Header: View, Footer: View, Card: View>: View {
    let items: [RankedResort]
    /// The list goes back to the top when this changes.
    let topic: String
    @ViewBuilder let header: Header
    @ViewBuilder let footer: Footer
    @ViewBuilder let card: (RankedResort) -> Card

    @State private var focus = 0
    @State private var headerHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .headline) private var text: CGFloat = 68

    var body: some View {
        GeometryReader { screen in
            let layout = FoldingLayout(count: items.count, full: text + 58, header: headerHeight, viewport: screen.size.height)
            ScrollViewReader { reader in ScrollView {
                VStack(spacing: 0) {
                    header.id("top").background(GeometryReader { Color.clear.preference(key: HeaderKey.self, value: $0.size.height) })
                    cards(layout)
                    footer
                    // Enough room for the last cards to reach the middle of the screen.
                    Color.clear.frame(height: max(0, layout.end + screen.size.height - headerHeight - layout.height - 60))
                }
            }
            .modifier(FocusReader(layout: layout, focus: $focus))
            .scrollTargetBehavior(FoldingSnap(layout: layout))
            .onPreferenceChange(HeaderKey.self) { headerHeight = $0 }
            .onChange(of: topic) { reader.scrollTo("top", anchor: .top) }
            }
            .coordinateSpace(.named("resorts"))
        }
    }

    private func cards(_ layout: FoldingLayout) -> some View {
        let middle = min(focus, max(0, items.count - 1))
        let reach = layout.open / 2 + Int(FoldingLayout.edges) + 3
        let drawn = items.isEmpty ? 0..<0 : max(0, middle - reach)..<min(items.count, middle + reach + 1)
        return ZStack(alignment: .top) {
            Color.clear.frame(height: layout.height)
            ForEach(drawn.map { ($0, items[$0]) }, id: \.1.id) { index, item in
                card(item)
                    .frame(height: layout.full - 5, alignment: .top)
                    .visualEffect { content, proxy in
                        let place = layout.place(index, top: proxy.frame(in: .named("resorts")).minY)
                        let depth: CGFloat = min(place.depth, FoldingLayout.edges)
                        let gone: CGFloat = min(max(place.depth - FoldingLayout.edges, 0), 1)
                        return content
                            .brightness(Double(depth) * -0.012)
                            .scaleEffect(x: 1 - 0.016 * depth, y: 1)
                            .opacity(Double(1 - gone))
                            .offset(y: place.shift)
                    }
                    .offset(y: layout.stack + CGFloat(index) * layout.full)
                    // The closer to the middle, the higher in the stack.
                    .zIndex(Double(-abs(index - middle)))
            }
        }
        .frame(height: layout.height, alignment: .top)
    }
}
