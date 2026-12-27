import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Subtle, Apple HIG-compliant Force Touch trackpad haptic feedback helper.
/// Automatically a safe no-op on hardware without haptic trackpads.
@MainActor
enum Haptics {
    /// Alignment detent feedback (snapping slider to neutral, toggling profile/selection).
    static func alignment() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }

    /// Subtle level-change feedback (passing key detents, completing undo or AI adjustment).
    static func levelChange() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .default)
    }

    /// Meaningful task feedback (batch export done, import finished, reset confirmed).
    static func generic() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
    }
}

/// Persists main window frame across launches using native AppKit autosave.
struct WindowFrameAutosaver: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                window.setFrameAutosaveName(name)
                window.titleVisibility = .visible
                window.toolbarStyle = .unified
                window.backgroundColor = DesignTokens.windowBackgroundNSColor
                window.minSize = NSSize(width: 980, height: 620)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Keeps the Dock, App Switcher, and in-app icon synced with macOS 26/27
/// System Settings → Appearance → Icon & widget style:
/// Default, Dark, Clear (Light/Dark), and Tinted (Light/Dark + Icon colour).
@MainActor
final class AppearanceIconController: ObservableObject {
    static let shared = AppearanceIconController()

    @Published private(set) var renderedIcon: NSImage?
    private var appearanceObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var pollTimer: Timer?
    private var lastSignature: String = ""

    enum IconStyle {
        case lightDefault
        case darkDefault
        case clearLight
        case clearDark
        case tintedLight
        case tintedDark
    }

    func start() {
        applyCurrentAppearanceIcon(force: true)

        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in
                AppearanceIconController.shared.applyCurrentAppearanceIcon(force: false)
            }
        }

        let center = DistributedNotificationCenter.default()
        for name in [
            "AppleInterfaceThemeChangedNotification",
            "AppleColorPreferencesChangedNotification",
            "AppleAquaColorVariantChanged"
        ] {
            let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
                Task { @MainActor in
                    AppearanceIconController.shared.applyCurrentAppearanceIcon(force: false)
                }
            }
            observers.append(token)
        }

        // Lightweight check so switching Default/Dark/Clear/Tinted in System Settings updates within 1.5 s
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            Task { @MainActor in
                AppearanceIconController.shared.applyCurrentAppearanceIcon(force: false)
            }
        }
    }

    private func detectStyle() -> (style: IconStyle, tint: NSColor) {
        let defaults = UserDefaults.standard
        let globalDomain = defaults.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
        let theme = (globalDomain["AppleIconAppearanceTheme"] as? String) ?? ""
        let interfaceDark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        // Resolve live Icon colour (respects custom tint or falls back to system accent colour)
        let tintColor: NSColor
        if let tintHex = globalDomain["AppleIconAppearanceTintColor"] as? String,
           let parsed = Self.colorFromSystemString(tintHex) {
            tintColor = parsed
        } else {
            tintColor = NSColor.controlAccentColor
        }

        let lower = theme.lowercased()
        let wantsDark = lower.contains("dark") ? true : (lower.contains("light") ? false : interfaceDark)

        if lower.contains("tinted") {
            return (wantsDark ? .tintedDark : .tintedLight, tintColor)
        } else if lower.contains("clear") {
            return (wantsDark ? .clearDark : .clearLight, tintColor)
        } else {
            return (wantsDark ? .darkDefault : .lightDefault, tintColor)
        }
    }

    private static func colorFromSystemString(_ raw: String) -> NSColor? {
        // Handle macOS optional space-separated floats like "0.0 0.48 1.0 1.0"
        let nums = raw.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
        if nums.count >= 3 {
            return NSColor(
                srgbRed: nums[0],
                green: nums[1],
                blue: nums[2],
                alpha: nums.count >= 4 ? nums[3] : 1.0
            )
        }
        return nil
    }

    func currentIconImage() -> NSImage? {
        if let renderedIcon { return renderedIcon }
        let (style, tint) = detectStyle()
        return renderStyledIcon(style: style, tint: tint)
    }

    func applyCurrentAppearanceIcon(force: Bool) {
        let (style, tint) = detectStyle()
        let rgba = tint.usingColorSpace(.sRGB)
        let sig = "\(style)|\(String(format: "%.2f_%.2f_%.2f", rgba?.redComponent ?? 0, rgba?.greenComponent ?? 0, rgba?.blueComponent ?? 0))"
        guard force || sig != lastSignature else { return }
        lastSignature = sig

        if let icon = renderStyledIcon(style: style, tint: tint) {
            renderedIcon = icon
            NSApplication.shared.applicationIconImage = icon
            NSApplication.shared.dockTile.display()
        }
    }

    private func renderStyledIcon(style: IconStyle, tint: NSColor) -> NSImage? {
        switch style {
        case .lightDefault:
            if let url = Bundle.main.url(forResource: "AppIcon-Light", withExtension: "png") {
                return NSImage(contentsOf: url)
            }
        case .darkDefault:
            if let url = Bundle.main.url(forResource: "AppIcon-Dark", withExtension: "png") {
                return NSImage(contentsOf: url)
            }
        case .clearLight, .clearDark, .tintedLight, .tintedDark:
            guard let glyphURL = Bundle.main.url(forResource: "AppIcon-Glyph", withExtension: "png"),
                  let glyphNS = NSImage(contentsOf: glyphURL),
                  let glyphCG = glyphNS.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return NSImage(contentsOf: Bundle.main.url(forResource: "AppIcon-Dark", withExtension: "png") ?? URL(fileURLWithPath: ""))
            }
            return composeGlassIcon(glyph: glyphCG, style: style, tint: tint, size: 512)
        }
        return nil
    }

    private func composeGlassIcon(glyph: CGImage, style: IconStyle, tint: NSColor, size: Int) -> NSImage? {
        let s = CGFloat(size)
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let inner = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 0.085, dy: s * 0.085)
        let radius = inner.width * 0.225
        let squircle = CGPath(roundedRect: inner, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let isDark = (style == .clearDark || style == .tintedDark)
        let isTinted = (style == .tintedLight || style == .tintedDark)

        // Outer ambient shadow
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.014),
            blur: s * 0.036,
            color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, isDark ? 0.48 : 0.18])!
        )
        ctx.addPath(squircle)
        let baseFill: [CGFloat] = isDark ? [0.08, 0.09, 0.11, 0.78] : [0.96, 0.97, 0.99, 0.76]
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: baseFill)!)
        ctx.fillPath()
        ctx.restoreGState()

        // Squircle Liquid Glass body
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()

        let topColor: CGColor
        let midColor: CGColor
        let botColor: CGColor
        let srgbTint = tint.usingColorSpace(.sRGB) ?? NSColor.systemBlue
        let tr = srgbTint.redComponent
        let tg = srgbTint.greenComponent
        let tb = srgbTint.blueComponent

        if isTinted && isDark {
            topColor = CGColor(colorSpace: colorSpace, components: [0.16 + tr * 0.16, 0.17 + tg * 0.16, 0.20 + tb * 0.16, 0.88])!
            midColor = CGColor(colorSpace: colorSpace, components: [0.07 + tr * 0.08, 0.08 + tg * 0.08, 0.10 + tb * 0.08, 0.94])!
            botColor = CGColor(colorSpace: colorSpace, components: [0.03 + tr * 0.04, 0.04 + tg * 0.04, 0.06 + tb * 0.04, 0.98])!
        } else if isTinted {
            topColor = CGColor(colorSpace: colorSpace, components: [0.92 + tr * 0.08, 0.93 + tg * 0.07, 0.95 + tb * 0.05, 0.88])!
            midColor = CGColor(colorSpace: colorSpace, components: [0.82 + tr * 0.10, 0.84 + tg * 0.10, 0.87 + tb * 0.10, 0.92])!
            botColor = CGColor(colorSpace: colorSpace, components: [0.72 + tr * 0.14, 0.74 + tg * 0.14, 0.78 + tb * 0.14, 0.96])!
        } else if isDark {
            topColor = CGColor(colorSpace: colorSpace, components: [0.40, 0.42, 0.46, 0.56])!
            midColor = CGColor(colorSpace: colorSpace, components: [0.20, 0.21, 0.24, 0.62])!
            botColor = CGColor(colorSpace: colorSpace, components: [0.10, 0.10, 0.12, 0.74])!
        } else {
            topColor = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.78])!
            midColor = CGColor(colorSpace: colorSpace, components: [0.90, 0.92, 0.95, 0.62])!
            botColor = CGColor(colorSpace: colorSpace, components: [0.78, 0.80, 0.84, 0.58])!
        }

        let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [topColor, midColor, botColor] as CFArray,
            locations: [0.0, 0.48, 1.0]
        )!
        ctx.drawLinearGradient(grad, start: CGPoint(x: inner.midX, y: inner.maxY), end: CGPoint(x: inner.midX, y: inner.minY), options: [])

        // Radial Liquid Glass internal refraction sheen (top-leading glow)
        let glowColors: CFArray = isTinted
            ? [
                CGColor(colorSpace: colorSpace, components: [tr, tg, tb, isDark ? 0.34 : 0.22])!,
                CGColor(colorSpace: colorSpace, components: [tr, tg, tb, 0.0])!
            ] as CFArray
            : [
                CGColor(colorSpace: colorSpace, components: [1, 1, 1, isDark ? 0.24 : 0.50])!,
                CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.0])!
            ] as CFArray
        let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0])!
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: inner.minX + inner.width * 0.26, y: inner.maxY - inner.height * 0.14),
            startRadius: 0,
            endCenter: CGPoint(x: inner.minX + inner.width * 0.26, y: inner.maxY - inner.height * 0.14),
            endRadius: inner.width * 0.68,
            options: []
        )

        // Subtle curved top glass reflection arc
        let arcRect = CGRect(
            x: inner.minX - inner.width * 0.10,
            y: inner.midY + inner.height * 0.04,
            width: inner.width * 1.20,
            height: inner.height * 0.66
        )
        let arcPath = CGPath(ellipseIn: arcRect, transform: nil)
        ctx.saveGState()
        ctx.addPath(arcPath)
        ctx.clip()
        let sheenGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(colorSpace: colorSpace, components: [1, 1, 1, isDark ? 0.14 : 0.34])!,
                CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.0])!
            ] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(sheenGrad, start: CGPoint(x: inner.midX, y: inner.maxY), end: CGPoint(x: inner.midX, y: inner.midY), options: [])
        ctx.restoreGState()

        // Bold enlarged DJI wordmark with subtle Liquid Glass sheen & depth shadow
        let glyphScale: CGFloat = 1.04
        let gw = inner.width * glyphScale
        let gh = inner.height * glyphScale
        let glyphRect = CGRect(
            x: inner.midX - gw / 2,
            y: inner.midY - gh / 2,
            width: gw,
            height: gh
        )

        // Soft drop shadow beneath the wordmark for floating-in-glass depth
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.008),
            blur: s * 0.018,
            color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, isDark ? 0.55 : 0.22])!
        )
        ctx.clip(to: glyphRect, mask: glyph)
        if isTinted {
            let brightTint = CGGradient(
                colorsSpace: colorSpace,
                colors: [
                    CGColor(colorSpace: colorSpace, components: [min(1, tr + 0.18), min(1, tg + 0.18), min(1, tb + 0.18), 1.0])!,
                    CGColor(colorSpace: colorSpace, components: [tr, tg, tb, 1.0])!
                ] as CFArray,
                locations: [0.0, 1.0]
            )!
            ctx.drawLinearGradient(brightTint, start: CGPoint(x: inner.midX, y: inner.maxY * 0.72), end: CGPoint(x: inner.midX, y: inner.minY * 1.4), options: [])
        } else if isDark {
            let clearWhite = CGGradient(
                colorsSpace: colorSpace,
                colors: [
                    CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.96])!,
                    CGColor(colorSpace: colorSpace, components: [0.78, 0.82, 0.88, 0.82])!
                ] as CFArray,
                locations: [0.0, 1.0]
            )!
            ctx.drawLinearGradient(clearWhite, start: CGPoint(x: inner.midX, y: inner.maxY * 0.72), end: CGPoint(x: inner.midX, y: inner.minY * 1.4), options: [])
        } else {
            ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.06, 0.07, 0.09, 0.88])!)
            ctx.fill(glyphRect)
        }
        ctx.restoreGState()
        ctx.restoreGState()

        // Dual-tone Liquid Glass rim (crisp bright top edge, soft bottom edge)
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let rimTop: CGColor
        let rimBot: CGColor
        if isTinted {
            rimTop = CGColor(colorSpace: colorSpace, components: [min(1, tr + 0.30), min(1, tg + 0.30), min(1, tb + 0.30), isDark ? 0.80 : 0.75])!
            rimBot = CGColor(colorSpace: colorSpace, components: [tr, tg, tb, 0.25])!
        } else {
            rimTop = CGColor(colorSpace: colorSpace, components: [1, 1, 1, isDark ? 0.62 : 0.95])!
            rimBot = CGColor(colorSpace: colorSpace, components: [1, 1, 1, isDark ? 0.14 : 0.30])!
        }
        let rimGrad = CGGradient(colorsSpace: colorSpace, colors: [rimTop, rimBot] as CFArray, locations: [0.0, 1.0])!
        ctx.drawLinearGradient(rimGrad, start: CGPoint(x: inner.midX, y: inner.maxY), end: CGPoint(x: inner.midX, y: inner.minY), options: [])
        ctx.restoreGState()

        // Outer hairline glass bevel
        ctx.addPath(squircle)
        ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: isDark ? [1, 1, 1, 0.22] : [0, 0, 0, 0.10])!)
        ctx.setLineWidth(max(1.5, s * 0.004))
        ctx.strokePath()

        guard let outCG = ctx.makeImage() else { return nil }
        return NSImage(cgImage: outCG, size: NSSize(width: s, height: s))
    }
}

/// Updates macOS Dock tile badge and live determinate export progress bar.
@MainActor
final class DockTileController {
    static let shared = DockTileController()
    private var progressIndicator: NSProgressIndicator?
    private var overlayView: NSImageView?

    func update(pendingReviewCount: Int, isExporting: Bool, exportProgress: Double) {
        let tile = NSApplication.shared.dockTile

        if isExporting {
            tile.badgeLabel = "\(Int((exportProgress * 100).rounded()))%"
            if overlayView == nil {
                let imageView = NSImageView(frame: NSRect(x: 0, y: 0, width: tile.size.width, height: tile.size.height))
                imageView.image = AppearanceIconController.shared.currentIconImage()
                let bar = NSProgressIndicator(frame: NSRect(x: 14, y: 12, width: tile.size.width - 28, height: 14))
                bar.isIndeterminate = false
                bar.minValue = 0
                bar.maxValue = 1
                bar.style = .bar
                imageView.addSubview(bar)
                overlayView = imageView
                progressIndicator = bar
                tile.contentView = imageView
            }
            progressIndicator?.doubleValue = max(0, min(1, exportProgress))
            tile.display()
        } else {
            if overlayView != nil {
                tile.contentView = nil
                overlayView = nil
                progressIndicator = nil
            }
            tile.badgeLabel = pendingReviewCount > 0 ? "\(pendingReviewCount)" : nil
            tile.display()
        }
    }
}

/// Native Finder open/save dialogs executed on main thread.
@MainActor
enum FinderDialogs {
    static func chooseVideoFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Add Video Clips"
        panel.message = "Choose D-Log MP4 or MOV clips to inspect and convert."
        panel.prompt = "Add Clips"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func chooseFolder(title: String, prompt: String, message: String? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = prompt
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseCubeLUT(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = "Choose a 3D .cube LUT file."
        panel.prompt = "Choose LUT"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if let cubeType = UTType(filenameExtension: "cube") {
            panel.allowedContentTypes = [cubeType]
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseToolExecutable(toolName: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Locate \(toolName)"
        panel.message = "Choose the \(toolName) executable."
        panel.prompt = "Choose"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseZIPDestination(defaultName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Export ZIP Archive"
        panel.message = "Choose where to save the converted clips and logs."
        panel.prompt = "Export"
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
