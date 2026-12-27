import CoreImage
import PocketLogCore
import SwiftUI

/// Reusable exposure & lighting adjustment sliders (Content Layer — flat semantic).
/// Uses a local `draft` binding while dragging so SwiftUI never re-diffs 170+ table rows
/// or spams `UndoManager`; commits once when you release a slider.
struct LightingControlsView: View {
    @Bindable var model: AppModel
    let clip: VideoClip
    @Binding var draft: LightingAdjustments
    let onCommit: (LightingAdjustments, String) -> Void
    let onAutoExpose: () -> Void
    let isAnalyzingAI: Bool
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack(spacing: 6) {
                Text("EXPOSURE & LIGHTING")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(DesignTokens.muted)
                if draft.isAutoApplied && !draft.isIdentity {
                    Text(draft.autoSceneLabel.map { "AI · \($0.uppercased())" } ?? "AI AUTO")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(DesignTokens.teal)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(DesignTokens.teal.opacity(0.08))
                        .overlay(Rectangle().strokeBorder(DesignTokens.teal.opacity(0.32), lineWidth: 1))
                }
                Spacer()
                if !draft.isIdentity {
                    Button("Reset") {
                        Haptics.alignment()
                        draft = .neutral
                        onCommit(.neutral, "Reset Lighting")
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                    .foregroundStyle(DesignTokens.foreground)
                    .help("Reset all exposure and lighting sliders to neutral")
                }
            }

            HStack(spacing: 6) {
                Button(action: onAutoExpose) {
                    if isAnalyzingAI {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Analyzing…")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Label("AI Auto", systemImage: "sparkles")
                            .font(.system(size: 11, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(UncensoredPillButtonStyle(.primary, compact: true))
                .disabled(isAnalyzingAI)
                .help("Automatically balances exposure, highlights, shadows, and color for this clip")

                Menu {
                    Button {
                        model.runAIAutoOnAllClips { raw, lut in
                            PreviewRenderEngine.shared.render(cgImage: raw, baseLUT: lut, adjustments: .neutral, previewDimension: 21)
                        }
                    } label: {
                        Label("AI Auto Each Clip Separately", systemImage: "sparkles")
                    }
                    Divider()
                    Button {
                        var snapshot = clip
                        snapshot.lightingAdjustments = draft
                        onCommit(draft, "Adjust Lighting")
                        model.applyLightingToAll(from: snapshot)
                    } label: {
                        Label("Copy Exact Sliders to All", systemImage: "square.on.square")
                    }
                    .disabled(draft.isIdentity)
                } label: {
                    HStack(spacing: 4) {
                        if model.isRunningAIAll {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Running…")
                        } else {
                            Image(systemName: "sparkles.rectangle.stack")
                            Text("Apply to All")
                        }
                    }
                    .font(.system(size: 11))
                } primaryAction: {
                    model.runAIAutoOnAllClips { raw, lut in
                        PreviewRenderEngine.shared.render(cgImage: raw, baseLUT: lut, adjustments: .neutral, previewDimension: 21)
                    }
                }
                .menuStyle(.button)
                .controlSize(.small)
                .appleHover(scale: 1.025, cornerRadius: 6, highlight: false)
                .disabled(model.clips.count < 2 || model.isRunningAIAll || model.isExporting)
                .help("Automatically adjusts lighting for each clip separately. Click the arrow to copy these exact sliders instead.")
            }

            VStack(spacing: compact ? 6 : 8) {
                sliderRow(
                    title: "Exposure",
                    value: sliderBinding(\.exposureEV),
                    range: -2.0...2.0,
                    defaultValue: 0.0,
                    format: { String(format: "%+.2f\u{00A0}EV", $0) }
                )
                sliderRow(
                    title: "Highlights",
                    value: sliderBinding(\.highlights),
                    range: -1.0...1.0,
                    defaultValue: 0.0,
                    format: { String(format: "%+.2f", $0) }
                )
                sliderRow(
                    title: "Shadows",
                    value: sliderBinding(\.shadows),
                    range: -1.0...1.0,
                    defaultValue: 0.0,
                    format: { String(format: "%+.2f", $0) }
                )
                sliderRow(
                    title: "Contrast",
                    value: sliderBinding(\.contrast),
                    range: -1.0...1.0,
                    defaultValue: 0.0,
                    format: { String(format: "%+.2f", $0) }
                )
                sliderRow(
                    title: "Brightness",
                    value: sliderBinding(\.brightness),
                    range: -0.5...0.5,
                    defaultValue: 0.0,
                    format: { String(format: "%+.2f", $0) }
                )
                sliderRow(
                    title: "Saturation",
                    value: sliderBinding(\.saturation),
                    range: 0.0...2.0,
                    defaultValue: 1.0,
                    format: { String(format: "%.2f×", $0) }
                )
                sliderRow(
                    title: "Warmth",
                    value: sliderBinding(\.warmth),
                    range: -1.0...1.0,
                    defaultValue: 0.0,
                    format: { String(format: "%+.2f", $0) }
                )
            }

            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                Text("Full video quality and size are preserved.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
        }
    }

    private func sliderBinding(_ keyPath: WritableKeyPath<LightingAdjustments, Double>) -> Binding<Double> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { newValue in
                var updated = draft
                updated[keyPath: keyPath] = newValue
                updated.isAutoApplied = false
                draft = updated
            }
        )
    }

    private func sliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        defaultValue: Double,
        format: @escaping (Double) -> String
    ) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(.primary)
                    .onTapGesture(count: 2) {
                        Haptics.alignment()
                        value.wrappedValue = defaultValue
                        onCommit(draft, "Reset \(title)")
                    }
                Spacer()
                Text(format(value.wrappedValue))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(abs(value.wrappedValue - defaultValue) > 0.005 ? Color.accentColor : .secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range) { editing in
                if !editing {
                    if abs(value.wrappedValue - defaultValue) < 0.03 {
                        Haptics.alignment()
                    }
                    onCommit(draft, "Adjust Lighting")
                }
            }
            .controlSize(.mini)
            .help("Double-click label to reset \(title)")
        }
    }
}

/// Lightweight LRU cache of decoded preview frames so pressing Arrow keys rapidly
/// displays clips instantaneously with zero stale-cancel stalls.
final class PreviewFrameCache: @unchecked Sendable {
    static let shared = PreviewFrameCache()
    private let lock = NSLock()
    private var frames: [String: (image: CGImage, duration: Double)] = [:]
    private var order: [String] = []
    private let maxEntries = 80

    func get(key: String) -> (image: CGImage, duration: Double)? {
        lock.lock()
        defer { lock.unlock() }
        return frames[key]
    }

    func set(key: String, image: CGImage, duration: Double) {
        lock.lock()
        defer { lock.unlock() }
        if frames[key] == nil {
            order.append(key)
        }
        frames[key] = (image, duration)
        while order.count > maxEntries {
            let oldest = order.removeFirst()
            frames.removeValue(forKey: oldest)
        }
    }
}

/// Thread-safe cache of resampled preview LUT tables and shared Metal `CIContext`.
/// Ensures a 65×65×65 LUT is resampled ONCE per file rather than on every slider frame.
final class PreviewRenderEngine: @unchecked Sendable {
    static let shared = PreviewRenderEngine()

    let workingSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    lazy var context = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false,
        .workingColorSpace: workingSpace
    ])
    private let cacheLock = NSLock()
    private var tableCache: [String: (dimension: Int, data: Data)] = [:]
    private var identityCache: [Int: (dimension: Int, data: Data)] = [:]

    /// Fast, thread-safe off-main renderer for both interactive scrubbing (`dimension: 21`)
    /// and crisp settled preview (`dimension: 33`).
    func render(
        cgImage: CGImage,
        baseLUT: CubeLUT?,
        adjustments: LightingAdjustments,
        previewDimension: Int = 33
    ) -> CGImage? {
        let baseTable: (dimension: Int, data: Data)
        if let baseLUT {
            baseTable = cachedPreviewTable(for: baseLUT, maxDimension: previewDimension)
        } else if adjustments.isIdentity {
            return cgImage
        } else {
            baseTable = cachedIdentityTable(dimension: min(21, previewDimension))
        }

        let cubeData: Data
        if adjustments.isIdentity {
            cubeData = baseTable.data
        } else {
            let count = baseTable.dimension * baseTable.dimension * baseTable.dimension
            var out = [Float](repeating: 1.0, count: count * 4)
            baseTable.data.withUnsafeBytes { raw in
                let src = raw.bindMemory(to: Float.self)
                for i in 0..<count {
                    let b = i * 4
                    let (nr, ng, nb) = adjustments.apply(r: src[b], g: src[b + 1], b: src[b + 2])
                    out[b] = nr
                    out[b + 1] = ng
                    out[b + 2] = nb
                    out[b + 3] = 1.0
                }
            }
            cubeData = out.withUnsafeBufferPointer { Data(buffer: $0) }
        }

        guard let filter = CIFilter(name: "CIColorCubeWithColorSpace") else { return nil }
        let input = CIImage(cgImage: cgImage)
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(baseTable.dimension, forKey: "inputCubeDimension")
        filter.setValue(cubeData, forKey: "inputCubeData")
        filter.setValue(workingSpace, forKey: "inputColorSpace")
        guard let output = filter.outputImage else { return nil }
        return context.createCGImage(output, from: input.extent)
    }

    func cachedTableForPlayback(lut: CubeLUT, dimension: Int) -> (dimension: Int, data: Data) {
        cachedPreviewTable(for: lut, maxDimension: dimension)
    }

    func cachedIdentityForPlayback(dimension: Int) -> (dimension: Int, data: Data) {
        cachedIdentityTable(dimension: dimension)
    }

    private func cachedPreviewTable(for lut: CubeLUT, maxDimension: Int) -> (dimension: Int, data: Data) {
        let target = min(lut.size, max(2, min(64, maxDimension)))
        let key = "\(lut.sha256Hex)_\(target)"

        cacheLock.lock()
        if let hit = tableCache[key] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        let computed = lut.previewCubeData(maxDimension: target)

        cacheLock.lock()
        if tableCache.count > 12 {
            tableCache.removeAll(keepingCapacity: true)
        }
        tableCache[key] = computed
        cacheLock.unlock()
        return computed
    }

    private func cachedIdentityTable(dimension: Int) -> (dimension: Int, data: Data) {
        cacheLock.lock()
        if let hit = identityCache[dimension] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        let entry: (Int, Data)
        if let idLUT = try? CubeLUT.parse(
            content: CubeLUT.identityCubeText(size: dimension, title: "Identity"),
            url: URL(fileURLWithPath: "/identity.cube")
        ) {
            entry = (idLUT.size, idLUT.rgbaCubeData)
        } else {
            let fallback = [Float](repeating: 1.0, count: 8 * 4)
            entry = (2, fallback.withUnsafeBufferPointer { Data(buffer: $0) })
        }

        cacheLock.lock()
        identityCache[dimension] = entry
        cacheLock.unlock()
        return entry
    }
}

/// Compact floating Liquid Glass `.clear` badge placed directly over video previews
/// showing the clip's actual detected profile (D-Log vs. D-Log 2) and whether it was overridden.
struct PreviewProfileOverlayBadge: View {
    let detectedProfile: LogProfile
    let effectiveProfile: LogProfile
    let isOverridden: Bool
    let compact: Bool

    var body: some View {
        let dotColor = DesignTokens.color(for: effectiveProfile)
        HStack(spacing: compact ? 4 : 6) {
            Circle()
                .fill(dotColor)
                .frame(width: compact ? 6 : 7, height: compact ? 6 : 7)

            Text(effectiveProfile.displayName)
                .font(.system(size: compact ? 10 : 12, weight: .semibold))
                .foregroundStyle(.white)

            if isOverridden && detectedProfile != effectiveProfile {
                Text("Detected: \(detectedProfile.displayName)")
                    .font(.system(size: compact ? 9 : 11))
                    .foregroundStyle(.white.opacity(0.75))
            } else if isOverridden {
                Text("Manual")
                    .font(.system(size: compact ? 9 : 11))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, compact ? 7 : 10)
        .padding(.vertical, compact ? 3 : 5)
        .background(Capsule().fill(Color.black.opacity(0.35)))
        .floatingGlassChrome(variant: .clear, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        if isOverridden && detectedProfile != effectiveProfile {
            return "Using \(effectiveProfile.displayName), detected as \(detectedProfile.displayName)"
        }
        return "Profile \(effectiveProfile.displayName)"
    }
}

/// Interactive split-screen Before/After compare view shared between Inspector and Large Preview.
struct SplitCompareImageView: View {
    let beforeImage: CGImage
    let afterImage: CGImage
    @Binding var position: Double

    var body: some View {
        GeometryReader { geo in
            let splitX = max(12, min(geo.size.width - 12, geo.size.width * position))
            ZStack {
                Image(decorative: afterImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: geo.size.width, height: geo.size.height)

                Image(decorative: beforeImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: splitX, height: geo.size.height)
                    }

                Rectangle()
                    .fill(Color.white.opacity(0.92))
                    .frame(width: 1.5, height: geo.size.height)
                    .position(x: splitX, y: geo.size.height / 2)

                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .overlay(
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.black)
                    )
                    .position(x: splitX, y: geo.size.height / 2)
                    .shadow(radius: 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let next = max(0.04, min(0.96, value.location.x / max(1, geo.size.width)))
                        // Subtle alignment haptic when crossing the exact center split
                        if (position < 0.5 && next >= 0.5) || (position > 0.5 && next <= 0.5) {
                            Haptics.alignment()
                        }
                        position = next
                    }
            )
        }
    }
}
