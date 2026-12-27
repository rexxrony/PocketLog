import AppKit
import PocketLogCore
import SwiftUI

/// Dynamic UncensoredLabs Design System tokens supporting both Dark (#060606) and Light (#f2f1ee) modes.
/// Automatically tracks macOS System Settings → Appearance → Light / Dark.
/// Original Apple-native backup lives in scratch/backup_pre_ul_theme.
enum DesignTokens {
    // 8pt grid (4pt subdivisions)
    static let space4: CGFloat = 4
    static let space8: CGFloat = 8
    static let space12: CGFloat = 12
    static let space16: CGFloat = 16
    static let space20: CGFloat = 20
    static let space24: CGFloat = 24

    // Compact macOS pointer control heights (22–28pt)
    static let controlHeightCompact: CGFloat = 22
    static let controlHeightRegular: CGFloat = 26
    static let controlHeightProminent: CGFloat = 28

    // Signature geometry: 0px structural corners vs. 30px pill CTAs
    static let cardRadius: CGFloat = 0
    static let outerPanelRadius: CGFloat = 0
    static let pillRadius: CGFloat = 30

    private static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
        })
    }

    static var windowBackgroundNSColor: NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark
                ? NSColor(srgbRed: 0x06 / 255.0, green: 0x06 / 255.0, blue: 0x06 / 255.0, alpha: 1)
                : NSColor(srgbRed: 0xF2 / 255.0, green: 0xF1 / 255.0, blue: 0xEE / 255.0, alpha: 1)
        }
    }

    // Core Surfaces & Ink
    static let canvas = dynamic(light: 0xF2F1EE, dark: 0x060606)
    static let foreground = dynamic(light: 0x0B0B0A, dark: 0xF2F1EE)
    static let primaryHover = dynamic(light: 0x262624, dark: 0xDCDCD7)
    static let surface = dynamic(light: 0xFAF9F6, dark: 0x101010)
    static let surfaceRaised = dynamic(light: 0xE1E0DA, dark: 0x191919)
    static let surfaceInset = dynamic(light: 0xE9E8E3, dark: 0x090909)
    static let surfaceDeep = dynamic(light: 0xF7F6F2, dark: 0x0B0B0B)
    static let surfaceIcon = dynamic(light: 0xEEEDE8, dark: 0x141414)
    static let invertedInk = dynamic(light: 0xF2F1EE, dark: 0x080808)
    static let muted = dynamic(light: 0x5F5E59, dark: 0x989792)
    static let navLink = dynamic(light: 0x4A4945, dark: 0xA8A7A2)

    // Borders & Chrome
    static let border = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.11, darkAlpha: 0.106)
    static let borderSubtle = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.075, darkAlpha: 0.078)
    static let borderStrong = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.20, darkAlpha: 0.188)
    static let specularTop = dynamic(light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 0.65, darkAlpha: 0.055)
    static let hoverWash = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.06)
    static let pressWash = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.11, darkAlpha: 0.10)
    static let subtleBadgeFill = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.05, darkAlpha: 0.05)

    // Semantic / Chart Accents (deepened in Light Mode for crisp contrast)
    static let teal = dynamic(light: 0x167C63, dark: 0x79D7BD)
    static let violet = dynamic(light: 0x5B43B8, dark: 0xB19AEB)
    static let amber = dynamic(light: 0x96620A, dark: 0xE6BF76)
    static let red = dynamic(light: 0xB53232, dark: 0xF39B9B)
    static let blue = dynamic(light: 0x1F5EA8, dark: 0x7AB3EF)

    static func color(for profile: LogProfile) -> Color {
        switch profile {
        case .dLog2: return violet
        case .dLog: return teal
        case .needsReview: return amber
        }
    }

    static func color(for tier: ConfidenceTier) -> Color {
        switch tier {
        case .high: return teal
        case .medium: return amber
        case .low: return red
        }
    }

    static func color(for filter: ClipFilter) -> Color {
        switch filter {
        case .all: return foreground
        case .dLog2: return violet
        case .dLog: return teal
        case .needsReview: return amber
        case .edited: return blue
        case .completed: return teal
        case .failed: return red
        }
    }

    static func color(for status: ClipJobStatus) -> Color {
        switch status {
        case .pending, .inspecting: return muted
        case .ready: return blue
        case .converting: return foreground
        case .completed: return teal
        case .skipped: return amber
        case .failed: return red
        }
    }

    /// Theme cubic-bezier(0.16, 1, 0.3, 1), honoring Reduce Motion.
    static func spring(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.14)
            : .timingCurve(0.16, 1, 0.3, 1, duration: 0.24)
    }

    static var contentCanvas: Color { canvas }
    static var flatSurface: Color { surface }
    static var subtleSeparator: Color { border }
}

/// Fixed 26px × 26px radial dot-matrix canvas background adapting cleanly to Light and Dark Mode.
struct DotMatrixCanvas: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            DesignTokens.canvas
            Canvas { context, size in
                let step: CGFloat = 26
                let dotColor = colorScheme == .dark
                    ? Color.white.opacity(0.042)
                    : Color.black.opacity(0.055)
                var y: CGFloat = 13
                while y < size.height {
                    var x: CGFloat = 13
                    while x < size.width {
                        context.fill(
                            Path(ellipseIn: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5)),
                            with: .color(dotColor)
                        )
                        x += step
                    }
                    y += step
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Sharp 0px card with stepped fill, 1px hairline border, and faint top-edge specular inset.
struct UncensoredCardModifier: ViewModifier {
    var fill: Color = DesignTokens.surface
    var borderColor: Color = DesignTokens.border

    func body(content: Content) -> some View {
        content
            .background(fill)
            .overlay(Rectangle().strokeBorder(borderColor, lineWidth: 1))
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(DesignTokens.specularTop)
                    .frame(height: 1)
            }
    }
}

/// Theme chrome modifier: sharp 0px surface with 1px strong hairline border and specular top edge.
struct FloatingGlassChromeModifier<S: InsettableShape>: ViewModifier {
    let variant: GlassVariant
    let shape: S
    let tinted: Bool

    enum GlassVariant {
        case regular
        case clear
    }

    func body(content: Content) -> some View {
        content
            .background(
                Rectangle()
                    .fill(variant == .clear ? Color.black.opacity(0.68) : DesignTokens.surfaceDeep)
            )
            .overlay(
                Rectangle()
                    .strokeBorder(variant == .clear ? Color.white.opacity(0.22) : DesignTokens.borderStrong, lineWidth: 1)
            )
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(variant == .clear ? Color.white.opacity(0.10) : DesignTokens.specularTop)
                    .frame(height: 1)
            }
    }
}

/// Signature 30px pill CTA button adapting to Light (#0b0b0a pill) and Dark (#f2f1ee pill).
struct UncensoredPillButtonStyle: ButtonStyle {
    enum Variant { case primary, secondary }
    let variant: Variant
    let compact: Bool
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ variant: Variant = .primary, compact: Bool = true) {
        self.variant = variant
        self.compact = compact
    }

    func makeBody(configuration: Configuration) -> some View {
        let bg: Color
        let fg: Color
        let borderCol: Color
        switch variant {
        case .primary:
            bg = isEnabled
                ? (configuration.isPressed ? DesignTokens.primaryHover : (isHovered ? DesignTokens.primaryHover : DesignTokens.foreground))
                : DesignTokens.surfaceRaised
            fg = isEnabled ? DesignTokens.invertedInk : DesignTokens.muted
            borderCol = isEnabled ? Color.clear : DesignTokens.border
        case .secondary:
            bg = configuration.isPressed ? DesignTokens.surfaceRaised : (isHovered ? DesignTokens.surfaceRaised : DesignTokens.surface.opacity(0.65))
            fg = isEnabled ? DesignTokens.foreground : DesignTokens.muted
            borderCol = isHovered ? DesignTokens.borderStrong : DesignTokens.border
        }

        return configuration.label
            .font(.system(size: compact ? 11 : 12, weight: .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, compact ? 12 : 18)
            .padding(.vertical, compact ? 5 : 8)
            .background(Capsule().fill(bg))
            .overlay(Capsule().strokeBorder(borderCol, lineWidth: 1))
            .opacity(isEnabled ? 1.0 : 0.55)
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.97 : 1.0))
            .animation(DesignTokens.spring(reduceMotion: reduceMotion), value: isHovered)
            .animation(DesignTokens.spring(reduceMotion: reduceMotion), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

extension View {
    func ulCard(fill: Color = DesignTokens.surface, border: Color = DesignTokens.border) -> some View {
        modifier(UncensoredCardModifier(fill: fill, borderColor: border))
    }

    func floatingGlassChrome<S: InsettableShape>(
        variant: FloatingGlassChromeModifier<S>.GlassVariant = .regular,
        in shape: S,
        tinted: Bool = false
    ) -> some View {
        modifier(FloatingGlassChromeModifier(variant: variant, shape: shape, tinted: tinted))
    }
}

/// Sharp 0px monospaced status/confidence badge matching uncensoredlabs-theme.md §6.
struct ConfidenceBadge: View {
    let tier: ConfidenceTier
    let percentText: String
    let isOverridden: Bool

    var body: some View {
        let tint: Color = isOverridden ? DesignTokens.blue : DesignTokens.color(for: tier)
        HStack(spacing: 4) {
            Image(systemName: isOverridden ? "hand.tap.fill" : tier.symbolName)
                .imageScale(.small)
            Text(isOverridden ? "MANUAL" : "\(tier.displayName.uppercased()) \(percentText)")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.09))
        .overlay(Rectangle().strokeBorder(tint.opacity(0.32), lineWidth: 1))
        .accessibilityLabel(isOverridden ? "Manually overridden profile" : "\(tier.displayName) confidence, \(percentText)")
    }
}

/// Crisp hairline hover lift honoring cubic-bezier(0.16, 1, 0.3, 1) and Reduce Motion.
struct AppleHoverModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let hoverScale: CGFloat
    let cornerRadius: CGFloat
    let showsHighlight: Bool
    let highlightColor: Color

    func body(content: Content) -> some View {
        content
            .background {
                if showsHighlight {
                    Rectangle()
                        .fill(highlightColor.opacity(isHovered ? 0.10 : 0.0))
                }
            }
            .scaleEffect(reduceMotion ? 1.0 : (isHovered ? hoverScale : 1.0))
            .animation(DesignTokens.spring(reduceMotion: reduceMotion), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// Flat sharp-cornered tactile button response adapting to Light and Dark Mode.
struct AppleTactileButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let cornerRadius: CGFloat
    let showsBackdrop: Bool

    init(cornerRadius: CGFloat = 0, showsBackdrop: Bool = true) {
        self.cornerRadius = 0
        self.showsBackdrop = showsBackdrop
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, showsBackdrop ? 6 : 0)
            .padding(.vertical, showsBackdrop ? 4 : 0)
            .background {
                if showsBackdrop {
                    Rectangle()
                        .fill(configuration.isPressed ? DesignTokens.pressWash : (isHovered ? DesignTokens.hoverWash : Color.clear))
                }
            }
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(DesignTokens.spring(reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(DesignTokens.spring(reduceMotion: reduceMotion), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

extension View {
    func appleHover(
        scale: CGFloat = 1.015,
        cornerRadius: CGFloat = 0,
        highlight: Bool = false,
        color: Color = DesignTokens.foreground
    ) -> some View {
        modifier(AppleHoverModifier(
            hoverScale: scale,
            cornerRadius: 0,
            showsHighlight: highlight,
            highlightColor: color
        ))
    }
}

/// Sharp square brand mark adapting between Dark and Light icon assets.
struct AdaptiveAppIconView: View {
    @Environment(\.colorScheme) private var colorScheme
    let size: CGFloat

    var body: some View {
        let resourceName = colorScheme == .dark ? "AppIcon-Dark" : "AppIcon-Light"
        Group {
            if let url = Bundle.main.url(forResource: resourceName, withExtension: "png"),
               let nsImage = NSImage(contentsOf: url) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "camera.filters")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(DesignTokens.invertedInk)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Sharp 0px monospaced profile badge matching uncensoredlabs-theme.md §6.
struct ProfilePill: View {
    let profile: LogProfile

    var body: some View {
        let tint = DesignTokens.color(for: profile)
        HStack(spacing: 4) {
            Image(systemName: profile.symbolName)
                .imageScale(.small)
            Text(profile.displayName.uppercased())
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.09))
        .overlay(Rectangle().strokeBorder(tint.opacity(0.32), lineWidth: 1))
        .accessibilityLabel("Profile: \(profile.displayName)")
    }
}
