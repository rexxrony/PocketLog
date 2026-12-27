import AVFoundation
import PocketLogCore
import SwiftUI

/// Right-hand Inspector pane (Content Layer — flat semantic, zero Liquid Glass on metadata or preview).
/// Only floating overlay badges/controls over video frames use Liquid Glass `.clear`.
struct PreviewInspectorView: View {
    @Bindable var model: AppModel
    @State private var rawFrame: CGImage?
    @State private var lutOnlyFrame: CGImage?
    @State private var gradedFrame: CGImage?
    @State private var draftLighting: LightingAdjustments = .neutral
    @State private var scrubFraction: Double = 0.25
    @State private var isLoadingFrame = false
    @State private var isAnalyzingAI = false
    @State private var renderTask: Task<Void, Never>?
    @State private var frameLoadTask: Task<Void, Never>?
    @State private var activeClipID: VideoClip.ID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let clip = model.primarySelectedClip {
                    previewSection(for: clip)
                    if let badge = clip.alreadyExportedBadgeText,
                       let gradedProfile = clip.alreadyExportedProfile {
                        let tint = DesignTokens.color(for: gradedProfile)
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(tint)
                            Text("ALREADY EXPORTED · \(badge.uppercased())")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(tint)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(tint.opacity(0.08))
                        .overlay(Rectangle().strokeBorder(tint.opacity(0.32), lineWidth: 1))
                    }
                    overrideSection(for: clip)
                    LightingControlsView(
                        model: model,
                        clip: clip,
                        draft: $draftLighting,
                        onCommit: { adjusted, actionName in
                            model.updateLighting(adjusted, for: [clip.id], actionName: actionName)
                            scheduleGradeRender(for: clip, adjustments: adjusted, dimension: 33)
                        },
                        onAutoExpose: runAutoExposure,
                        isAnalyzingAI: isAnalyzingAI,
                        compact: true
                    )
                    .padding(10)
                    .background(cardBackground)
                    technicalSection(for: clip)
                    outputPreviewSection(for: clip)
                    technicalDisclosure(for: clip)
                } else {
                    noSelectionView
                }
            }
            .padding(16)
        }
        .background(DesignTokens.surfaceInset)
        .onAppear {
            syncDraftFromSelectedClip()
            triggerFrameLoad(immediate: true)
        }
        .onChange(of: model.primarySelectedClip?.id) { _, _ in
            syncDraftFromSelectedClip()
            triggerFrameLoad(immediate: false)
        }
        .onChange(of: scrubFraction) { _, _ in
            triggerFrameLoad(immediate: false)
        }
        .onChange(of: model.primarySelectedClip?.lightingAdjustments) { _, newValue in
            if let newValue, newValue != draftLighting {
                draftLighting = newValue
            }
        }
        .onChange(of: draftLighting) { _, newDraft in
            if let clip = model.primarySelectedClip {
                // Ultra-fast 21³ GPU preview while dragging — settles cleanly to 33³ on release
                scheduleGradeRender(for: clip, adjustments: newDraft, dimension: 21)
            }
        }
        .task(id: baseLUTKey) {
            await recomputeLUTOnlyAndGraded()
        }
        .onDisappear {
            renderTask?.cancel()
            frameLoadTask?.cancel()
        }
    }

    private var baseLUTKey: String {
        let clipID = model.primarySelectedClip?.id.uuidString ?? "none"
        let profile = model.primarySelectedClip?.effectiveProfile.rawValue ?? "none"
        let lutHash = model.primarySelectedClip.flatMap { model.lut(for: $0.effectiveProfile)?.sha256Hex } ?? "nolut"
        return "\(clipID)|\(profile)|\(lutHash)|\(rawFrame != nil)"
    }

    private func syncDraftFromSelectedClip() {
        draftLighting = model.primarySelectedClip?.lightingAdjustments ?? .neutral
    }

    private var noSelectionView: some View {
        HStack(spacing: 8) {
            Image(systemName: "sidebar.right")
                .foregroundStyle(.secondary)
            Text("Select a clip to inspect metadata, preview the LUT, and adjust overrides.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
    }

    // MARK: - Live GPU LUT Preview

    @ViewBuilder
    private func previewSection(for clip: VideoClip) -> some View {
        let activeLUT = model.lut(for: clip.effectiveProfile)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PREVIEW")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(DesignTokens.muted)
                Spacer()
                if activeLUT != nil || !draftLighting.isIdentity {
                    Text((model.applyLUTInPreview ? (model.splitCompareEnabled ? "Split Compare" : "LUT On") : "Original Log").uppercased())
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(DesignTokens.muted)
                }
                Button {
                    model.showLargePreview = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(AppleTactileButtonStyle(cornerRadius: 6))
                .foregroundStyle(.secondary)
                .help("Open large preview (⌘P)")
                .disabled(rawFrame == nil)
            }

            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(DesignTokens.canvas)
                    .frame(height: 186)

                if let rawFrame {
                    if model.splitCompareEnabled, let gradedFrame, model.applyLUTInPreview {
                        SplitCompareImageView(
                            beforeImage: rawFrame,
                            afterImage: gradedFrame,
                            position: $model.splitComparePosition
                        )
                        .frame(height: 186)
                        .clipped()
                    } else {
                        let shown = (model.applyLUTInPreview ? gradedFrame : rawFrame) ?? rawFrame
                        Image(decorative: shown, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 186)
                            .clipped()
                            .onTapGesture(count: 2) {
                                model.showLargePreview = true
                            }
                            .help("Double-click to open large preview")
                    }
                } else if isLoadingFrame {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "video.slash")
                            .foregroundStyle(.tertiary)
                        Text("Frame preview unavailable")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                // Top-leading live D-Log / D-Log 2 badge over preview frame
                if rawFrame != nil {
                    VStack {
                        HStack {
                            PreviewProfileOverlayBadge(
                                detectedProfile: clip.detectedProfile,
                                effectiveProfile: clip.effectiveProfile,
                                isOverridden: clip.isOverridden,
                                compact: true
                            )
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(8)
                    .allowsHitTesting(false)
                }

                // Floating Liquid Glass `.clear` overlay control bar (with 35% dim backing)
                if rawFrame != nil {
                    HStack(spacing: 6) {
                        Button {
                            model.applyLUTInPreview.toggle()
                        } label: {
                            Image(systemName: model.applyLUTInPreview ? "wand.and.stars" : "camera.filters")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(AppleTactileButtonStyle(cornerRadius: 10, showsBackdrop: false))
                        .foregroundStyle(.white)
                        .help(model.applyLUTInPreview ? "Turn off LUT preview" : "Turn on LUT preview")
                        .disabled(activeLUT == nil && draftLighting.isIdentity)

                        Button {
                            model.splitCompareEnabled.toggle()
                            if model.splitCompareEnabled { model.applyLUTInPreview = true }
                        } label: {
                            Image(systemName: "rectangle.split.2x1")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(AppleTactileButtonStyle(cornerRadius: 10, showsBackdrop: false))
                        .foregroundStyle(model.splitCompareEnabled ? Color.blue : .white)
                        .help("Turn split compare on or off")
                        .disabled(activeLUT == nil && draftLighting.isIdentity)

                        Slider(value: $scrubFraction, in: 0.02...0.98)
                            .controlSize(.mini)
                            .frame(maxWidth: .infinity)
                            .help("Scrub preview frame")

                        Button {
                            model.showLargePreview = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(AppleTactileButtonStyle(cornerRadius: 10, showsBackdrop: false))
                        .foregroundStyle(.white)
                        .help("Open large preview (⌘P)")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.35)))
                    .floatingGlassChrome(variant: .clear, in: Capsule())
                    .padding(8)
                }
            }
            .overlay(
                Rectangle()
                    .strokeBorder(DesignTokens.borderStrong, lineWidth: 1)
            )
        }
    }

    // MARK: - Manual Override Control

    private func overrideSection(for clip: VideoClip) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PROFILE ASSIGNMENT")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(DesignTokens.muted)
                Spacer()
                if clip.isOverridden {
                    Button("Auto-Detect") {
                        model.setManualOverride(nil, for: [clip.id])
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }

            Picker("Profile", selection: Binding(
                get: { clip.effectiveProfile },
                set: { model.setManualOverride($0, for: [clip.id]) }
            )) {
                Text("D-Log 2").tag(LogProfile.dLog2)
                Text("D-Log").tag(LogProfile.dLog)
                Text("Review").tag(LogProfile.needsReview)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Override the detected color profile before exporting")
        }
        .padding(10)
        .background(cardBackground)
    }

    // MARK: - Collapsible Technical Details (hidden by default for calm UI)

    private func technicalDisclosure(for clip: VideoClip) -> some View {
        DisclosureGroup("More details") {
            VStack(alignment: .leading, spacing: 6) {
                specRow("Detected by", friendlyMethodName(clip.effectiveMethod))
                if let tech = clip.detection?.technical {
                    if let codec = tech.videoCodec {
                        specRow("Format", [codec.uppercased(), tech.bitDepth.map { "\($0)-bit" }].compactMap { $0 }.joined(separator: " · "))
                    }
                    specRow("Color tags", tech.colorTagsSummary)
                    if let sr = tech.audioSampleRate {
                        specRow("Audio rate", String(format: "%.1f\u{00A0}kHz", Double(sr) / 1000.0))
                    }
                }
            }
            .padding(.top, 6)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(10)
        .background(cardBackground)
    }

    private func friendlyMethodName(_ method: DetectionMethod) -> String {
        switch method {
        case .exiftoolAndFFprobe, .exiftool, .ffprobe, .nativeAtoms:
            return "Camera metadata"
        case .luminanceFallback:
            return "Image estimate"
        case .manualOverride:
            return "Manual choice"
        }
    }

    // MARK: - Simple Clip Details

    private func technicalSection(for clip: VideoClip) -> some View {
        let tech = clip.detection?.technical
        return VStack(alignment: .leading, spacing: 6) {
            Text("CLIP INFO")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .tracking(1.1)
                .foregroundStyle(DesignTokens.muted)

            specRow("Resolution", tech?.resolutionLabel ?? "—")
            specRow("Frame rate", tech?.fpsLabel ?? "—")
            specRow("Duration", CopyFormatting.formatDuration(tech?.durationSeconds))
            specRow("Audio", tech?.audioCodec != nil ? "Original audio kept" : "No audio")
            specRow("File size", CopyFormatting.formatBytes(clip.fileSizeBytes))
        }
        .padding(10)
        .background(cardBackground)
    }

    private func outputPreviewSection(for clip: VideoClip) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("EXPORT")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .tracking(1.1)
                .foregroundStyle(DesignTokens.muted)

            Text(model.sampleRenderedFilename(for: clip))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)

            specRow("Format", model.exportSettings.codec.shortName)
            if model.exportSettings.codec.isCompressedDeliveryOptIn {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("Smaller compressed file. Choose ProRes 422 HQ for the best editing quality.")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    private func specRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(2)
        }
    }

    private func audioSummary(_ tech: VideoTechnicalInfo?) -> String {
        guard let codec = tech?.audioCodec else { return "None" }
        var parts = [codec.uppercased()]
        if let ch = tech?.audioChannels { parts.append("\(ch)\u{00A0}ch") }
        if let sr = tech?.audioSampleRate {
            parts.append(String(format: "%.1f\u{00A0}kHz", Double(sr) / 1000.0))
        }
        return parts.joined(separator: " · ") + " (copy)"
    }

    private var cardBackground: some View {
        Rectangle()
            .fill(DesignTokens.surface)
            .overlay(
                Rectangle()
                    .strokeBorder(DesignTokens.border, lineWidth: 1)
            )
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(DesignTokens.specularTop)
                    .frame(height: 1)
            }
    }

    // MARK: - Async Non-Blocking Frame & Grade Rendering

    private func triggerFrameLoad(immediate: Bool) {
        frameLoadTask?.cancel()
        guard let clip = model.primarySelectedClip else {
            activeClipID = nil
            rawFrame = nil
            lutOnlyFrame = nil
            gradedFrame = nil
            return
        }

        let bucket = Int((scrubFraction * 30).rounded())
        let cacheKey = "\(clip.sourceURL.path)|\(bucket)"
        let coverKey = "\(clip.sourceURL.path)|covr"
        let targetID = clip.id
        let clipURL = clip.sourceURL
        let fraction = scrubFraction
        let baseLUT = model.lut(for: clip.effectiveProfile)
        let adj = clip.lightingAdjustments

        // 0 ms instant hit when revisiting a clip or scrubbing a cached frame
        if let cached = PreviewFrameCache.shared.get(key: cacheKey) {
            activeClipID = targetID
            rawFrame = cached.image
            isLoadingFrame = false
            scheduleGradePair(cg: cached.image, clipID: targetID, baseLUT: baseLUT, adjustments: adj)
            return
        }

        activeClipID = targetID

        // Stage 1 (<2 ms instant): show embedded DJI `covr` JPEG immediately so holding Down Arrow
        // updates EVERY SINGLE clip instantaneously without waiting on 4K HEVC decoding!
        if let cachedCover = PreviewFrameCache.shared.get(key: coverKey) {
            rawFrame = cachedCover.image
            gradedFrame = cachedCover.image
            isLoadingFrame = false
        }

        frameLoadTask = Task {
            if PreviewFrameCache.shared.get(key: coverKey) == nil {
                let fastCover: CGImage? = await Task.detached(priority: .userInitiated) {
                    AtomInspector.extractEmbeddedCoverImage(url: clipURL)
                }.value

                if let fastCover {
                    PreviewFrameCache.shared.set(key: coverKey, image: fastCover, duration: 0)
                    if activeClipID == targetID {
                        rawFrame = fastCover
                        gradedFrame = fastCover
                        isLoadingFrame = false
                    }
                } else if activeClipID == targetID && rawFrame == nil {
                    isLoadingFrame = true
                }
            }

            // Stage 2: Upgrade to graded exact-time video frame once you pause moving (90 ms)
            if !immediate {
                try? await Task.sleep(nanoseconds: 90_000_000)
                if Task.isCancelled || activeClipID != targetID { return }
            }

            let loaded: (CGImage, Double)? = await Task.detached(priority: .userInitiated) {
                let asset = AVURLAsset(url: clipURL)
                guard let duration = try? await asset.load(.duration) else { return nil }
                let secs = CMTimeGetSeconds(duration)
                guard secs.isFinite, secs > 0 else { return nil }

                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 720, height: 405)
                generator.requestedTimeToleranceBefore = .positiveInfinity
                generator.requestedTimeToleranceAfter = .positiveInfinity

                let targetTime = CMTime(seconds: max(0, min(secs - 0.05, secs * fraction)), preferredTimescale: 600)
                guard let cg = try? await generator.image(at: targetTime).image else {
                    return nil
                }
                return (cg, secs)
            }.value

            guard !Task.isCancelled else { return }
            isLoadingFrame = false
            guard let (cg, secs) = loaded else {
                // Keep embedded cover image if video frame couldn't decode; only clear if nothing loaded
                return
            }

            PreviewFrameCache.shared.set(key: cacheKey, image: cg, duration: secs)
            guard activeClipID == targetID else { return }
            rawFrame = cg
            scheduleGradePair(cg: cg, clipID: targetID, baseLUT: baseLUT, adjustments: adj)
        }
    }

    private func scheduleGradePair(cg: CGImage, clipID: VideoClip.ID, baseLUT: CubeLUT?, adjustments: LightingAdjustments) {
        renderTask?.cancel()
        renderTask = Task {
            let results = await Task.detached(priority: .userInitiated) {
                let engine = PreviewRenderEngine.shared
                let lutImg = engine.render(cgImage: cg, baseLUT: baseLUT, adjustments: .neutral, previewDimension: 25)
                let finalImg = adjustments.isIdentity
                    ? lutImg
                    : engine.render(cgImage: cg, baseLUT: baseLUT, adjustments: adjustments, previewDimension: 25)
                return (lutImg, finalImg)
            }.value
            guard !Task.isCancelled, activeClipID == clipID else { return }
            lutOnlyFrame = results.0
            gradedFrame = results.1
        }
    }

    private func recomputeLUTOnlyAndGraded() async {
        guard let clip = model.primarySelectedClip, let cg = rawFrame else {
            lutOnlyFrame = nil
            gradedFrame = nil
            return
        }
        let baseLUT = model.lut(for: clip.effectiveProfile)
        let adj = draftLighting

        let results = await Task.detached(priority: .userInitiated) {
            let engine = PreviewRenderEngine.shared
            let lutImg = engine.render(cgImage: cg, baseLUT: baseLUT, adjustments: .neutral, previewDimension: 33)
            let finalImg = adj.isIdentity
                ? lutImg
                : engine.render(cgImage: cg, baseLUT: baseLUT, adjustments: adj, previewDimension: 33)
            return (lutImg, finalImg)
        }.value

        guard !Task.isCancelled else { return }
        lutOnlyFrame = results.0
        gradedFrame = results.1
    }

    private func scheduleGradeRender(for clip: VideoClip, adjustments: LightingAdjustments, dimension: Int) {
        guard let cg = rawFrame else { return }
        let baseLUT = model.lut(for: clip.effectiveProfile)
        let cachedLUTOnly = lutOnlyFrame
        renderTask?.cancel()
        renderTask = Task {
            let rendered: CGImage? = await Task.detached(priority: .userInitiated) {
                if adjustments.isIdentity { return cachedLUTOnly ?? cg }
                return PreviewRenderEngine.shared.render(
                    cgImage: cg,
                    baseLUT: baseLUT,
                    adjustments: adjustments,
                    previewDimension: dimension
                )
            }.value
            guard !Task.isCancelled else { return }
            if let rendered {
                gradedFrame = rendered
            }
        }
    }

    private func runAutoExposure() {
        guard let clip = model.primarySelectedClip, !isAnalyzingAI else { return }
        let baseLUT = model.lut(for: clip.effectiveProfile)
        isAnalyzingAI = true
        Task {
            let auto = await AutoExposureAnalyzer.analyzeVideo(
                url: clip.sourceURL,
                baseLUT: baseLUT
            ) { raw, lut in
                PreviewRenderEngine.shared.render(cgImage: raw, baseLUT: lut, adjustments: .neutral, previewDimension: 21)
            }
            isAnalyzingAI = false
            draftLighting = auto
            model.updateLighting(auto, for: [clip.id], actionName: "AI Auto Exposure")
            model.applyLUTInPreview = true
            scheduleGradeRender(for: clip, adjustments: auto, dimension: 33)
        }
    }
}
