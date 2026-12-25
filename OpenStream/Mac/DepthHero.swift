import OpenStreamCore
import SwiftUI

/// The picture across the top of a page. The title stands behind the people in it, as the clock
/// does on a Lock Screen, and the scene shifts a little with the pointer. Until the picture has
/// been taken apart, or when it can't be, the title simply stands in front.
struct DepthHero<Info: View>: View {
    let title: TitleSummary
    let details: TitleDetails?
    let path: String?
    let size: CGSize
    /// The title's size when it isn't stepping behind anyone.
    var logoSize = CGSize(width: 420, height: 130)
    var bottomPadding: CGFloat = 40
    @ViewBuilder var info: Info

    @State private var scene: DepthScene?
    @State private var infoHeight: CGFloat = 170
    @State private var pointer = CGPoint.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(AppModel.self) private var app

    private static var spacing: CGFloat { 14 }

    var body: some View {
        // The layers have fixed sizes, worked out from the page's width. They're laid over a view
        // that takes any width, or they would hold the page to the width it was measured at.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: size.height)
            .overlay(alignment: .topLeading) { layers }
            .clipped()
    }

    private var layers: some View {
        let placed = placement
        return ZStack(alignment: .topLeading) {
            Group {
                if let scene {
                    layer(scene.plate).overlay { Scrim() }.offset(shift(-5))
                } else {
                    Artwork(path: path, kind: .backdrop, width: size.width).overlay { Scrim() }
                }
            }
            .frame(width: size.width, height: size.height)

            TitleLogo(title: title, details: details, maxWidth: placed.logo.width, maxHeight: placed.logo.height)
                .frame(width: placed.logo.width, height: placed.logo.height, alignment: .bottomLeading)
                .offset(x: placed.logo.minX, y: placed.logo.minY)
                .offset(shift(3))
                .zIndex(placed.isBehind ? 1 : 3)

            if let scene {
                // The same shade as the picture gets, on the people only, so words over them read.
                ZStack {
                    layer(scene.subject)
                    Scrim().blendMode(.sourceAtop)
                }
                .compositingGroup()
                .frame(width: size.width, height: size.height)
                .offset(shift(11))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .zIndex(2)
                .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: Self.spacing) { info }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { infoHeight = $0 }
                .padding(.horizontal, Layout.gutter)
                .padding(.bottom, bottomPadding)
        }
        .clipped()
        .contentShape(.rect)
        .onContinuousHover { phase in
            guard !reduceMotion, scene != nil else { return }
            switch phase {
            case .active(let at):
                withAnimation(.interactiveSpring(response: 0.5, dampingFraction: 0.85)) {
                    pointer = CGPoint(x: at.x / size.width * 2 - 1, y: at.y / size.height * 2 - 1)
                }
            case .ended:
                withAnimation(.spring(response: 0.8, dampingFraction: 0.9)) { pointer = .zero }
            }
        }
        .task(id: "\(path ?? "")\(app.settings.showsDepth)") {
            guard let path, app.settings.showsDepth, !reduceTransparency else { scene = nil; return }
            let found = await DepthStudio.shared.scene(path)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .spring(response: 0.9, dampingFraction: 0.86)) { scene = found }
        }
    }

    private func layer(_ image: CGImage) -> some View {
        Color.clear
            .overlay {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
            }
            .clipped()
            // Slightly larger than its frame, so shifting never shows an edge.
            .scaleEffect(1.03)
    }

    private func shift(_ distance: CGFloat) -> CGSize {
        CGSize(width: -pointer.x * distance, height: -pointer.y * distance * 0.4)
    }

    /// The title grows from its usual size until someone in the picture hides a little of it,
    /// never so much that it can't be read.
    private var placement: (logo: CGRect, isBehind: Bool) {
        let ratio = details?.logoPath == nil ? logoSize.width / logoSize.height : details?.logoAspectRatio ?? 3
        let bottom = size.height - bottomPadding - infoHeight - Self.spacing
        func rect(_ width: CGFloat) -> CGRect {
            CGRect(x: Layout.gutter, y: bottom - width / ratio, width: width, height: width / ratio)
        }
        let base = rect(min(logoSize.width, logoSize.height * ratio))
        guard let scene, details?.logoPath != nil else { return (base, false) }
        var best: CGRect?
        var width = base.width
        while width <= size.width * 0.62, width / ratio <= bottom - 64 {
            let hidden = scene.coverage.share(of: inPicture(rect(width)))
            if hidden > 0.2 { break }
            if hidden > 0.03 { best = rect(width) }
            width += 24
        }
        if let best { return (best, true) }
        return (base, scene.coverage.share(of: inPicture(base)) <= 0.2)
    }

    /// A rectangle of this view, in the unit coordinates of the picture that fills it.
    private func inPicture(_ rect: CGRect) -> CGRect {
        let scale = max(size.width / 16, size.height / 9) * 1.03
        let picture = CGSize(width: 16 * scale, height: 9 * scale)
        return CGRect(x: (rect.minX + (picture.width - size.width) / 2) / picture.width,
                      y: (rect.minY + (picture.height - size.height) / 2) / picture.height,
                      width: rect.width / picture.width, height: rect.height / picture.height)
    }
}

/// Darker towards the words, so they read over any picture.
private struct Scrim: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.8), .black.opacity(0.3), .clear], startPoint: .bottomLeading, endPoint: .center)
            LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .bottom, endPoint: .center)
        }
    }
}

/// A page lit by its film: the picture's own colours, brightest under the hero and gone further down.
struct FilmLit: ViewModifier {
    let path: String?
    @State private var light: PictureLight?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .background {
                if let light, app.settings.showsFilmLight {
                    LightField(light: light)
                        .opacity(colorScheme == .dark ? 0.5 : 0.28)
                        .mask(LinearGradient(colors: [.black, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom))
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
            }
            .task(id: path) {
                guard let url = TMDBImage.url(path, kind: .backdrop, pixels: 300),
                      let image = await ImagePipeline.shared.image(url, pixels: 300), !Task.isCancelled else { return }
                let found = PictureLight(image)
                withAnimation(.easeInOut(duration: 1.2)) { light = found }
            }
    }
}

extension View {
    func filmLit(_ path: String?) -> some View { modifier(FilmLit(path: path)) }
}
