import SwiftUI
import UIKit

// MARK: - Quizz Cleaner "Porcelain & Emerald Studio" Design System

enum StudioColors {
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    // Core Surfaces
    static let canvas = dynamic(
        light: UIColor(red: 0.961, green: 0.957, blue: 0.941, alpha: 1.0), // #F5F4F0 Warm Porcelain
        dark:  UIColor(red: 0.067, green: 0.075, blue: 0.086, alpha: 1.0)  // #111316 Matte Carbon
    )
    static let surface = dynamic(
        light: UIColor(red: 1.000, green: 1.000, blue: 1.000, alpha: 1.0), // #FFFFFF Crisp Ceramic
        dark:  UIColor(red: 0.106, green: 0.118, blue: 0.133, alpha: 1.0)  // #1B1E22 Elevated Slate
    )
    static let surfaceMuted = dynamic(
        light: UIColor(red: 0.929, green: 0.922, blue: 0.898, alpha: 1.0), // #EDEBE5 Soft Stone
        dark:  UIColor(red: 0.149, green: 0.165, blue: 0.188, alpha: 1.0)  // #262A30 Muted Slate
    )
    static let hairline = dynamic(
        light: UIColor(red: 0.08, green: 0.10, blue: 0.13, alpha: 0.08),
        dark:  UIColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.09)
    )
    static let cardShadow = dynamic(
        light: UIColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 0.06),
        dark:  UIColor(red: 0.00, green: 0.00, blue: 0.00, alpha: 0.30)
    )

    // Typography Inks
    static let inkPrimary = dynamic(
        light: UIColor(red: 0.082, green: 0.094, blue: 0.110, alpha: 1.0), // #15181C
        dark:  UIColor(red: 0.957, green: 0.965, blue: 0.973, alpha: 1.0)  // #F4F6F8
    )
    static let inkSecondary = dynamic(
        light: UIColor(red: 0.369, green: 0.400, blue: 0.443, alpha: 1.0), // #5E6671
        dark:  UIColor(red: 0.608, green: 0.647, blue: 0.698, alpha: 1.0)  // #9BA5B2
    )
    static let inkTertiary = dynamic(
        light: UIColor(red: 0.545, green: 0.580, blue: 0.627, alpha: 1.0),
        dark:  UIColor(red: 0.431, green: 0.471, blue: 0.522, alpha: 1.0)
    )

    // Signature Brand & Category Accents
    static let emerald = dynamic(
        light: UIColor(red: 0.047, green: 0.608, blue: 0.420, alpha: 1.0), // #0C9B6B
        dark:  UIColor(red: 0.149, green: 0.824, blue: 0.596, alpha: 1.0)  // #26D298
    )
    static let indigo = dynamic(
        light: UIColor(red: 0.341, green: 0.349, blue: 0.875, alpha: 1.0), // #5759DF
        dark:  UIColor(red: 0.494, green: 0.506, blue: 0.969, alpha: 1.0)
    )
    static let coral = dynamic(
        light: UIColor(red: 0.902, green: 0.353, blue: 0.141, alpha: 1.0), // #E65A24
        dark:  UIColor(red: 0.984, green: 0.486, blue: 0.278, alpha: 1.0)
    )
    static let sky = dynamic(
        light: UIColor(red: 0.012, green: 0.518, blue: 0.780, alpha: 1.0), // #0384C7
        dark:  UIColor(red: 0.220, green: 0.741, blue: 0.973, alpha: 1.0)
    )
    static let plum = dynamic(
        light: UIColor(red: 0.557, green: 0.220, blue: 0.890, alpha: 1.0), // #8E38E3
        dark:  UIColor(red: 0.725, green: 0.471, blue: 0.984, alpha: 1.0)
    )
    static let rose = dynamic(
        light: UIColor(red: 0.863, green: 0.149, blue: 0.294, alpha: 1.0), // #DC264B
        dark:  UIColor(red: 0.976, green: 0.365, blue: 0.486, alpha: 1.0)
    )
    static let ochre = dynamic(
        light: UIColor(red: 0.824, green: 0.486, blue: 0.039, alpha: 1.0), // #D27C0A
        dark:  UIColor(red: 0.969, green: 0.690, blue: 0.200, alpha: 1.0)
    )
    static let teal = dynamic(
        light: UIColor(red: 0.059, green: 0.478, blue: 0.451, alpha: 1.0),
        dark:  UIColor(red: 0.176, green: 0.796, blue: 0.745, alpha: 1.0)
    )
}

// MARK: - Haptics

@MainActor
enum CleanerHaptics {
    static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func rigid() { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func selection() { UISelectionFeedbackGenerator().selectionChanged() }
}

// MARK: - Formatters

enum CleanerFormat {
    static func bytes(_ value: Int64) -> String {
        guard value > 0 else { return "0 MB" }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hrs = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    static func shortDate(_ date: Date?) -> String {
        guard let date else { return "Unbekanntes Datum" }
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateStyle = .medium
        df.timeStyle = .none
        return df.string(from: date)
    }

    static func monthYear(_ date: Date?) -> String {
        guard let date else { return "Ohne Datum" }
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "LLLL yyyy"
        return df.string(from: date).capitalized
    }
}

// MARK: - Studio Card Container

struct StudioCard<Content: View>: View {
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(StudioColors.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(StudioColors.hairline, lineWidth: 1)
            )
            .shadow(color: StudioColors.cardShadow, radius: 12, x: 0, y: 4)
    }
}

// MARK: - Button Styles

struct StudioPrimaryButtonStyle: ButtonStyle {
    var tint: Color = StudioColors.emerald

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(tint)
            )
            .shadow(color: tint.opacity(configuration.isPressed ? 0.12 : 0.26), radius: 10, x: 0, y: 5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

struct StudioSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundColor(StudioColors.inkPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(StudioColors.surfaceMuted)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(StudioColors.hairline, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

// MARK: - Quizz Cleaner Origami Q Brand Emblem

struct QuizzBrandMark: View {
    var size: CGFloat = 38
    var cornerRadius: CGFloat? = nil
    var showBadgeFrame: Bool = true

    var body: some View {
        let radius = cornerRadius ?? (size * 0.25)
        Image("QuizzLogo")
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(showBadgeFrame ? 0.28 : 0.0), lineWidth: 1)
            )
            .shadow(color: StudioColors.sky.opacity(showBadgeFrame ? 0.22 : 0.0), radius: 10, x: 0, y: 4)
    }
}

// MARK: - Category Icon Pill

struct CategoryIconBadge: View {
    let systemName: String
    let tint: Color
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(tint.opacity(0.13))
            Image(systemName: systemName)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundColor(tint)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Toast Banner

struct StudioToastBanner: View {
    let icon: String
    let message: String
    var tint: Color = StudioColors.emerald

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(tint)
            Text(message)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundColor(StudioColors.inkPrimary)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            Capsule()
                .fill(StudioColors.surface)
                .shadow(color: Color.black.opacity(0.14), radius: 16, x: 0, y: 6)
        )
        .overlay(
            Capsule()
                .strokeBorder(tint.opacity(0.30), lineWidth: 1)
        )
    }
}
