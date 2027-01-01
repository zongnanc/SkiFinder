import SwiftUI
import ImageIO

enum ProfilePhoto {
    /// Sharp at every size the app shows, and only about 20 KB.
    static let pixels = 320

    /// Opens a photo the right way up, at no more than this size, without loading a huge one into memory.
    static func load(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Draws the chosen part as a new picture, which leaves out details such as where the photo was taken.
    /// `rect` is where the whole photo goes on a square of 1 by 1.
    static func crop(_ image: UIImage, to rect: CGRect) -> Data {
        let side = CGFloat(pixels)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(withCompressionQuality: 0.7) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            image.draw(in: CGRect(x: rect.minX * side, y: rect.minY * side, width: rect.width * side, height: rect.height * side))
        }
    }
}

struct PickedPhoto: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Move and zoom a photo until the right part is in the circle.
struct PhotoCropper: View {
    let image: UIImage
    let done: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    private static let zooms: ClosedRange<CGFloat> = 1...5

    var body: some View {
        GeometryReader { screen in
            let side = max(min(screen.size.width, screen.size.height) - 40, 1)
            let zoom = limit(self.zoom * pinch)
            let offset = limit(CGSize(width: self.offset.width + drag.width, height: self.offset.height + drag.height), side, zoom)
            let size = shown(side, zoom)
            // Overlays, because a wide photo would make a stack wider than the screen and move the circle.
            Color.black.overlay {
                Image(uiImage: image).resizable().frame(width: size.width, height: size.height).offset(offset)
                    .accessibilityLabel("Your photo")
            }
            .overlay {
                Path { path in
                    path.addRect(CGRect(x: -500, y: -500, width: screen.size.width + 1000, height: screen.size.height + 1000))
                    path.addEllipse(in: CGRect(x: (screen.size.width - side) / 2, y: (screen.size.height - side) / 2, width: side, height: side))
                }
                .fill(.black.opacity(0.6), style: FillStyle(eoFill: true)).allowsHitTesting(false)
            }
            .overlay {
                Circle().strokeBorder(.white, lineWidth: 2).frame(width: side, height: side).allowsHitTesting(false)
            }
            .frame(width: screen.size.width, height: screen.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture().updating($drag) { now, drag, _ in drag = now.translation }
                    .onEnded { end in
                        self.offset = limit(CGSize(width: self.offset.width + end.translation.width, height: self.offset.height + end.translation.height), side, self.zoom)
                    }
                    .simultaneously(with: MagnifyGesture().updating($pinch) { now, pinch, _ in pinch = now.magnification }
                        .onEnded { end in
                            self.zoom = limit(self.zoom * end.magnification)
                            self.offset = limit(self.offset, side, self.zoom)
                        })
            )
            .overlay(alignment: .bottom) {
                VStack(spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "minus.magnifyingglass")
                        Slider(value: Binding(get: { self.zoom }, set: { self.zoom = $0; self.offset = limit(self.offset, side, $0) }), in: Self.zooms)
                            .accessibilityLabel("Zoom")
                        Image(systemName: "plus.magnifyingglass")
                    }
                    HStack {
                        Button("Cancel") { dismiss() }.frame(minWidth: 80, minHeight: 44)
                        Spacer()
                        Button("Use Photo") {
                            let size = shown(side, self.zoom)
                            done(ProfilePhoto.crop(image, to: CGRect(x: 0.5 + (self.offset.width - size.width / 2) / side,
                                                                     y: 0.5 + (self.offset.height - size.height / 2) / side,
                                                                     width: size.width / side, height: size.height / side)))
                            dismiss()
                        }
                        .fontWeight(.semibold).frame(minWidth: 80, minHeight: 44)
                    }
                }
                .foregroundStyle(.white).tint(.white)
                .padding(.horizontal, 24).padding(.bottom, 12)
            }
            .overlay(alignment: .top) { Text("Move and Zoom").font(.headline).foregroundStyle(.white).padding(.top, 16).accessibilityAddTraits(.isHeader) }
        }
        .background(.black)
        .statusBarHidden()
    }

    /// The whole photo, with its short side filling the circle at zoom 1.
    private func shown(_ side: CGFloat, _ zoom: CGFloat) -> CGSize {
        let scale = side / max(min(image.size.width, image.size.height), 1) * zoom
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    private func limit(_ zoom: CGFloat) -> CGFloat { min(max(zoom, Self.zooms.lowerBound), Self.zooms.upperBound) }

    /// Keeps the circle filled.
    private func limit(_ offset: CGSize, _ side: CGFloat, _ zoom: CGFloat) -> CGSize {
        let size = shown(side, zoom), x = max((size.width - side) / 2, 0), y = max((size.height - side) / 2, 0)
        return CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }
}
