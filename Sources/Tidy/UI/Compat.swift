import SwiftUI
import AppKit

/// Tidy runs on macOS 14 Sonoma and later. On macOS 26 and later everything looks and works exactly as
/// designed (Liquid Glass, the on-device language model). Earlier versions get the closest standard
/// equivalent: bordered buttons, a material background, and names read from the text on screen.
enum Compat {
    /// macOS 26's Liquid Glass. Development builds can force the older look with --legacy-look, to check
    /// it on a new Mac.
    static let glass: Bool = {
        if Dev.args.contains("--legacy-look") { return false }
        if #available(macOS 26.0, *) { return true }
        return false
    }()

    /// Tidy's arrow, for macOS 14 where SwiftUI has no pointer style.
    static let cursor = NSCursor(image: Brand.cursorImage, hotSpot: NSPoint(x: 6, y: 4))
}

extension View {
    /// `.buttonStyle(.glass)` on macOS 26, bordered before it.
    @ViewBuilder func glassButton() -> some View {
        if #available(macOS 26.0, *), Compat.glass { buttonStyle(.glass) } else { buttonStyle(.bordered) }
    }

    /// `.buttonStyle(.glassProminent)` on macOS 26, bordered prominent before it.
    @ViewBuilder func glassProminentButton() -> some View {
        if #available(macOS 26.0, *), Compat.glass { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }

    /// `.glassEffect(.regular, in:)` on macOS 26, a regular material in the same shape before it.
    @ViewBuilder func glassBackground<S: Shape>(in shape: S) -> some View {
        if #available(macOS 26.0, *), Compat.glass { glassEffect(.regular, in: shape) } else { background(.regularMaterial, in: shape) }
    }

    /// Tidy's own arrow over its windows.
    @ViewBuilder func tidyPointer() -> some View {
        if #available(macOS 15.0, *) {
            pointerStyle(Brand.pointer)
        } else {
            onContinuousHover { phase in
                switch phase {
                case .active: Compat.cursor.set()
                case .ended: NSCursor.arrow.set()
                }
            }
        }
    }
}

extension Color {
    /// `mix(with:by:)` on macOS 15 and later; a plain blend before it.
    func blend(with other: Color, by fraction: Double) -> Color {
        if #available(macOS 15.0, *) { return mix(with: other, by: fraction) }
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return Color(nsColor: a.blended(withFraction: CGFloat(fraction), of: NSColor(other)) ?? a)
    }
}
