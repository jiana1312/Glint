import AppKit
import SwiftUI

/// Design tokens for the menu-bar panel: layered dark surfaces, a single blue
/// accent, and low-emphasis permission rows.
enum DS {
    enum Colors {
        // Backgrounds, deepest to most elevated.
        static let background = Color(hex: "#101211")
        static let surface1 = Color(hex: "#171918")
        static let surface2 = Color(hex: "#202221")
        static let surface3 = Color(hex: "#272A29")
        static let surface4 = Color(hex: "#2E3130")

        static let borderSubtle = Color(hex: "#373B39")
        static let borderStrong = Color(hex: "#444947")

        static let textPrimary = Color(hex: "#ECEEED")
        static let textSecondary = Color(hex: "#ADB5B2")
        static let textTertiary = Color(hex: "#6B736F")
        static let textOnAccent = Color.white

        static let blue400 = Color(hex: "#60A5FA")
        static let blue600 = Color(hex: "#2563EB")
        static let blue700 = Color(hex: "#1D4ED8")

        static let accent = blue600
        static let accentHover = blue700
        static let accentText = blue400

        static let success = Color(hex: "#34D399")
        static let warning = Color(hex: "#FFB224")
        static let destructive = Color(hex: "#E5484D")
        static let destructiveText = Color(hex: "#FF6369")

        static let overlayCursorBlue = Color(hex: "#3380FF")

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

/// Primary call-to-action: capsule fill, white label, gentle hover lift.
struct DSPrimaryButtonStyle: ButtonStyle {
    var isFullWidth: Bool = true
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(DS.Colors.textOnAccent)
            .frame(maxWidth: isFullWidth ? .infinity : nil)
            .padding(.vertical, 10)
            .padding(.horizontal, isFullWidth ? 0 : 16)
            .background(
                Capsule().fill(
                    configuration.isPressed
                        ? DS.Colors.accentHover
                        : isHovered ? DS.Colors.accentHover : DS.Colors.accent
                )
            )
            .shadow(
                color: DS.Colors.accent.opacity(isHovered ? 0.28 : 0),
                radius: isHovered ? 12 : 0
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: DS.Animation.fast), value: configuration.isPressed)
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
                if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
    }
}

/// Low-emphasis footer action: text only, no fill at rest.
struct DSTextButtonStyle: ButtonStyle {
    var fontSize: CGFloat = 12
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .medium))
            .foregroundColor(
                configuration.isPressed || isHovered
                    ? DS.Colors.textPrimary
                    : DS.Colors.textTertiary
            )
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
                if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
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
