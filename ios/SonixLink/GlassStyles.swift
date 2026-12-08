import SwiftUI

/// Uses native Liquid Glass on iOS 26+, while keeping a material surface on older iOS versions.
struct AdaptiveGlassSurface<SurfaceShape: Shape>: ViewModifier {
    let shape: SurfaceShape
    var fallback: Material = .regular

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(fallback, in: shape)
        }
    }
}

extension View {
    func adaptiveGlass<SurfaceShape: Shape>(
        in shape: SurfaceShape,
        fallback: Material = .regular
    ) -> some View {
        modifier(AdaptiveGlassSurface(shape: shape, fallback: fallback))
    }
}
