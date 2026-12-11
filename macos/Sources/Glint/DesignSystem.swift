import AppKit
import SwiftUI

/// Design tokens for the menu-bar panel: layered dark surfaces, a single warm
/// accent, and low-emphasis permission rows.
enum DS {
    enum Colors {
        // Backgrounds, deepest to most elevated.
        static let background = Color(nsColor: .windowBackgroundColor)
        static let surface1 = Color(nsColor: .controlBackgroundColor)
        static let surface2 = Color(nsColor: .underPageBackgroundColor)
        static let surface3 = Color(nsColor: .textBackgroundColor)
        static let surface4 = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)

        static let borderSubtle = Color(nsColor: .separatorColor)
        static let borderStrong = Color(nsColor: .gridColor)

        static let textPrimary = Color(nsColor: .labelColor)
        static let textSecondary = Color(nsColor: .secondaryLabelColor)
        static let textTertiary = Color(nsColor: .tertiaryLabelColor)
        static let textOnAccent = Color.white

        static let accent = Color(hex: "#F06F3C")
        static let accentHover = Color(hex: "#D85A2C")
        static let accentText = Color(hex: "#FF9B70")

        /// The wry aside in the first-run copy: warm rather than alarming, so
        /// it reads as a joke between friends instead of a warning.
        static let mutedAside = textSecondary

        static let success = Color(hex: "#34D399")
        static let warning = Color(hex: "#FFB224")
        static let destructive = Color(hex: "#E5484D")
        static let destructiveText = Color(hex: "#FF6369")

        static let overlayAccent = Color(hex: "#F06F3C")

        /// Line art for the Glint mark. A cool periwinkle that reads as
        /// deliberate on the panel's near-black surface without competing with
        /// the blue accent reserved for actions and state.
        static let globeLine = Color(hex: "#8FA0DC")

        static var disabledBackground: Color { textPrimary.opacity(0.12) }
        static var disabledText: Color { textPrimary.opacity(0.38) }
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
    }

    enum CornerRadius {
        static let small: CGFloat = 6
        static let medium: CGFloat = 8
        static let large: CGFloat = 10
        static let extraLarge: CGFloat = 12
    }

    enum Animation {
        static let fast: Double = 0.15
        static let normal: Double = 0.25
    }
}

private final class PointerCursorNSView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct PointerCursorView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { PointerCursorNSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

extension View {
    func pointerCursor() -> some View {
        overlay(PointerCursorView())
    }
}

/// Glint's mark: a thin line-art globe, a faint graticule, and one bold solid
/// glyph in the middle. Flat and two-tone on purpose — periwinkle carries the
/// line work, ink carries the glyph — so it holds up at panel size and still
/// reads as a mark rather than a diagram.
struct GlintMark: View {
    var size: CGFloat = 56

    private var ringWidth: CGFloat { max(1, size * 0.036) }
    private var gridWidth: CGFloat { max(0.5, size * 0.011) }
    private let latitudes: [CGFloat] = [-0.28, 0, 0.28]

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(DS.Colors.globeLine, lineWidth: ringWidth)

            graticule

            MarkTriangle()
                .fill(DS.Colors.textPrimary)
                .frame(width: size * 0.48, height: size * 0.42)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// One meridian and three parallels: just enough structure to read as a
    /// globe, thin enough to stay behind the glyph.
    private var graticule: some View {
        ZStack {
            Ellipse()
                .strokeBorder(DS.Colors.globeLine, lineWidth: gridWidth)
                .frame(width: size * 0.48, height: size * 0.96)

            ForEach(latitudes, id: \.self) { latitude in
                Rectangle()
                    .fill(DS.Colors.globeLine)
                    .frame(height: gridWidth)
                    .offset(y: size * latitude)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle().inset(by: ringWidth))
        .opacity(0.45)
    }
}

/// The solid glyph inside the mark: the companion's cursor arrowhead, drawn
/// upright so the mark stays symmetrical.
private struct MarkTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height * 2 / sqrt(3))
        let height = side * sqrt(3) / 2

        return Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.midY - height / 2))
            path.addLine(to: CGPoint(x: rect.midX - side / 2, y: rect.midY + height / 2))
            path.addLine(to: CGPoint(x: rect.midX + side / 2, y: rect.midY + height / 2))
            path.closeSubpath()
        }
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        self.init(
            red: Double((value & 0xFF0000) >> 16) / 255,
            green: Double((value & 0x00FF00) >> 8) / 255,
            blue: Double(value & 0x0000FF) / 255
        )
    }
}
