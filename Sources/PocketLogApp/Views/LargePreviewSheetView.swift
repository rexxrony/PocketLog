import AppKit
import AVFoundation
import PocketLogCore
import SwiftUI

enum LargePreviewMode: String, CaseIterable, Identifiable {
    case finalLook = "Final"
    case lutOnly = "LUT Only"
    case original = "Original"
    case splitCompare = "Split"

    var id: String { rawValue }
}

/// Spacious resizable video preview dialog with silky GPU-accelerated lighting sliders,
/// Before/After split compare, live histogram, Auto Exposure, and Fit/100% zoom.
struct LargePreviewSheetView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var rawFrame: CGImage?
    @State private var lutOnlyFrame: CGImage?
    @State private var finalFrame: CGImage?
    @State private var draftLighting: LightingAdjustments = .neutral
    @State private var histogramBins: [Double] = []
    @State private var scrubFraction: Double = 0.25
    @State private var durationSeconds: Double = 0
    @State private var isLoadingFrame = false
    @State private var isAnalyzingAI = false
    @State private var isPlaying = false
    @State private var seekRequestFraction: Double?
    @State private var zoomActualSize = false
    @State private var viewMode: LargePreviewMode = .finalLook
    @State private var gradeTask: Task<Void, Never>?
    @State private var histogramTask: Task<Void, Never>?
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            HStack(spacing: 0) {
                previewStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)

                Divider()

                rightControlColumn
                    .frame(width: 288)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .frame(minWidth: 960, idealWidth: 1140, maxWidth: .infinity, minHeight: 620, idealHeight: 720, maxHeight: .infinity)
        .onAppear {
            syncDraftFromClip()
            installKeyboardMonitor()
        }
        .onChange(of: model.primarySelectedClip?.id) { _, _ in
            syncDraftFromClip()
        }
        .onChange(of: model.primarySelectedClip?.lightingAdjustments) { _, newValue in
            if let newValue, newValue != draftLighting {
                draftLighting = newValue
            }
        }
        .onChange(of: draftLighting) { _, newDraft in
            if let clip = model.primarySelectedClip {
                scheduleGradeRender(for: clip, adjustments: newDraft, dimension: 25)
            }
        }
        .onChange(of: viewMode) { _, _ in
            scheduleHistogramUpdate()
        }
        .onChange(of: isPlaying) { _, playing in
            if !playing {
                Task { await loadBaseFrame() }
            }
        }
        .onDisappear {
            removeKeyboardMonitor()
            stopPlayback()
            gradeTask?.cancel()
            histogramTask?.cancel()
        }
        .task(id: frameLoadKey) {
            await loadBaseFrame()
        }
        .task(id: baseLUTKey) {
            await recomputeLUTOnlyAndFinal()
        }
    }

    private var clip: VideoClip? { model.primarySelectedClip }

    private var frameLoadKey: String {
        let clipID = clip?.id.uuidString ?? "none"
        let zoom = zoomActualSize ? "100" : "fit"
        return "\(clipID)|\(zoom)|\(Int((scrubFraction * 120).rounded()))"
    }

    private var baseLUTKey: String {
        let clipID = clip?.id.uuidString ?? "none"
        let profile = clip?.effectiveProfile.rawValue ?? "none"
        let lutHash = clip.flatMap { model.lut(for: $0.effectiveProfile)?.sha256Hex } ?? "nolut"
        return "\(clipID)|\(profile)|\(lutHash)|\(rawFrame != nil)"
    }

    private func syncDraftFromClip() {
        draftLighting = clip?.lightingAdjustments ?? .neutral
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Button {
                    model.selectAdjacentClip(delta: -1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .controlSize(.small)
                .disabled(model.filteredClips.count < 2)
                .help("Previous clip")

                Button {
                    model.selectAdjacentClip(delta: 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .controlSize(.small)
                .disabled(model.filteredClips.count < 2)
                .help("Next clip")
            }

            if let clip {
                VStack(alignment: .leading, spacing: 1) {
                    Text(clip.fileName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        ProfilePill(profile: clip.effectiveProfile)
                        if let tech = clip.detection?.technical {
                            Text("\(tech.resolutionLabel) · \(tech.fpsLabel)")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Spacer()

            Picker("View mode", selection: $viewMode) {
                ForEach(LargePreviewMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 260)

            Button {
                zoomActualSize.toggle()
            } label: {
                Label(zoomActualSize ? "Fit" : "100%", systemImage: zoomActualSize ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass")
                    .font(.system(size: 11))
            }
            .controlSize(.small)
            .help(zoomActualSize ? "Fit video frame inside preview" : "Zoom to inspect sharp 1:1 pixels")

            Button("Done") {
                stopPlayback()
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Preview Stage

    private var usesLiveVideoPlayer: Bool {
        viewMode != .splitCompare && !zoomActualSize
    }

    private var previewStage: some View {
        ZStack(alignment: .bottom) {
            if let clip, usesLiveVideoPlayer {
                // Keep AVPlayerLayer mounted for instant Spacebar resume, and overlay the crisp
                // Metal-graded CGImage whenever paused so AI Auto & sliders ALWAYS update in <5 ms!
                RealTimeLUTPlayerView(
                    url: clip.sourceURL,
                    baseLUT: model.lut(for: clip.effectiveProfile),
                    adjustments: viewMode == .lutOnly ? .neutral : draftLighting,
                    bypassLUT: viewMode == .original,
                    isPlaying: isPlaying,
                    currentFraction: $scrubFraction,
                    seekRequestFraction: seekRequestFraction,
                    onSeekHandled: { seekRequestFraction = nil },
                    onDurationLoaded: { secs in durationSeconds = secs }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(isPlaying || rawFrame == nil ? 1.0 : 0.0)

                if !isPlaying, let rawFrame {
                    let displayedImage: CGImage = {
                        switch viewMode {
                        case .original: return rawFrame
                        case .lutOnly: return lutOnlyFrame ?? rawFrame
                        case .finalLook, .splitCompare: return finalFrame ?? lutOnlyFrame ?? rawFrame
                        }
                    }()
                    Image(decorative: displayedImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            } else if let rawFrame {
                let displayedImage: CGImage = {
                    switch viewMode {
                    case .original: return rawFrame
                    case .lutOnly: return lutOnlyFrame ?? rawFrame
                    case .finalLook, .splitCompare: return finalFrame ?? lutOnlyFrame ?? rawFrame
                    }
                }()

                if viewMode == .splitCompare, let after = finalFrame ?? lutOnlyFrame {
                    SplitCompareImageView(
                        beforeImage: rawFrame,
                        afterImage: after,
                        position: $model.splitComparePosition
                    )
                    .padding(16)
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        Image(decorative: displayedImage, scale: 1.0)
                            .frame(width: CGFloat(displayedImage.width), height: CGFloat(displayedImage.height))
                    }
                }
            } else if isLoadingFrame {
                ProgressView("Loading frame…")
                    .controlSize(.regular)
                    .foregroundStyle(.white)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("Frame preview unavailable")
                        .foregroundStyle(.secondary)
                }
            }

            // Top-leading live D-Log / D-Log 2 badge over stage
            if let clip {
                VStack {
                    HStack {
                        PreviewProfileOverlayBadge(
                            detectedProfile: clip.detectedProfile,
                            effectiveProfile: clip.effectiveProfile,
                            isOverridden: clip.isOverridden,
                            compact: false
                        )
                        Spacer()
                    }
                    Spacer()
                }
                .padding(16)
                .allowsHitTesting(false)
            }

            // Floating Liquid Glass `.clear` playback & scrub capsule
            if clip != nil {
                HStack(spacing: 10) {
                    Button {
                        if !usesLiveVideoPlayer {
                            zoomActualSize = false
                            if viewMode == .splitCompare { viewMode = .finalLook }
                        }
                        isPlaying.toggle()
                    } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(AppleTactileButtonStyle(cornerRadius: 12, showsBackdrop: false))
                    .foregroundStyle(.white)
                    .help(isPlaying ? "Pause preview (Space)" : "Play preview (Space)")

                    Text(CopyFormatting.formatDuration(durationSeconds * scrubFraction))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)

                    Slider(value: $scrubFraction, in: 0.0...0.995) { editing in
                        if editing && isPlaying {
                            isPlaying = false
                        }
                        seekRequestFraction = scrubFraction
                    }
                    .controlSize(.small)
                    .frame(minWidth: 260, maxWidth: 460)
                    .help("Scrub through video timeline")

                    Text(CopyFormatting.formatDuration(durationSeconds))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .leading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.black.opacity(0.35)))
                .floatingGlassChrome(variant: .clear, in: Capsule())
                .padding(.bottom, 16)
            }
        }
    }

    // MARK: - Controls Column

    private var rightControlColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let clip {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Live Histogram")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(viewMode.rawValue)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                        HStack(alignment: .bottom, spacing: 1.5) {
                            ForEach(Array(histogramBins.enumerated()), id: \.offset) { idx, bin in
                                let isHighlight = idx >= histogramBins.count - 4
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(isHighlight && bin > 0.65 ? Color.orange : Color.accentColor.opacity(0.8))
                                    .frame(height: max(2, CGFloat(bin) * 58))
                            }
                        }
                        .frame(height: 60, alignment: .bottom)
                        .frame(maxWidth: .infinity, alignment: .bottom)
                    }
                    .padding(10)
                    .background(cardBg)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Profile")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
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
                    }
                    .padding(10)
                    .background(cardBg)

                    LightingControlsView(
                        model: model,
                        clip: clip,
                        draft: $draftLighting,
                        onCommit: { adjusted, actionName in
                            model.updateLighting(adjusted, for: [clip.id], actionName: actionName)
                            scheduleGradeRender(for: clip, adjustments: adjusted, dimension: 25)
                        },
                        onAutoExpose: runAutoExposure,
                        isAnalyzingAI: isAnalyzingAI,
                        compact: false
                    )
                    .padding(10)
                    .background(cardBg)
                }
            }
            .padding(12)
        }
    }

    private var cardBg: some View {
        RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
            )
    }

    // MARK: - Smooth Async Playback, Rendering & Histogram

    private func stopPlayback() {
        isPlaying = false
    }

    private func loadBaseFrame() async {
        // Avoid decoding extra AVAssetImageGenerator frames during smooth AVPlayer playback
        if isPlaying && usesLiveVideoPlayer { return }
        guard let clip else {
            rawFrame = nil
            lutOnlyFrame = nil
            finalFrame = nil
            histogramBins = []
            return
        }

        isLoadingFrame = rawFrame == nil
        defer { isLoadingFrame = false }

        let asset = AVURLAsset(url: clip.sourceURL)
        guard let duration = try? await asset.load(.duration) else { return }
        let secs = CMTimeGetSeconds(duration)
        guard secs.isFinite, secs > 0 else { return }
        durationSeconds = secs

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = zoomActualSize ? .zero : CGSize(width: 1440, height: 810)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)

        let target = CMTime(seconds: max(0, min(secs - 0.05, secs * scrubFraction)), preferredTimescale: 600)
        guard let cg = try? await generator.image(at: target).image else { return }
        guard !Task.isCancelled else { return }
        rawFrame = cg
        await recomputeLUTOnlyAndFinal()
    }

    private func recomputeLUTOnlyAndFinal() async {
        guard let clip, let cg = rawFrame else { return }
        let baseLUT = model.lut(for: clip.effectiveProfile)
        let adj = draftLighting

        let pair = await Task.detached(priority: .userInitiated) {
            let engine = PreviewRenderEngine.shared
            let lutImg = engine.render(cgImage: cg, baseLUT: baseLUT, adjustments: .neutral, previewDimension: 25)
            let finalImg = adj.isIdentity
                ? lutImg
                : engine.render(cgImage: cg, baseLUT: baseLUT, adjustments: adj, previewDimension: 25)
            return (lutImg, finalImg)
        }.value

        guard !Task.isCancelled else { return }
        lutOnlyFrame = pair.0
        finalFrame = pair.1
        scheduleHistogramUpdate()
    }

    private func scheduleGradeRender(for clip: VideoClip, adjustments: LightingAdjustments, dimension: Int) {
        guard let cg = rawFrame else { return }
        let baseLUT = model.lut(for: clip.effectiveProfile)
        let cachedLUT = lutOnlyFrame
        gradeTask?.cancel()
        gradeTask = Task {
            let img: CGImage? = await Task.detached(priority: .userInitiated) {
                if adjustments.isIdentity { return cachedLUT ?? cg }
                return PreviewRenderEngine.shared.render(
                    cgImage: cg,
                    baseLUT: baseLUT,
                    adjustments: adjustments,
                    previewDimension: dimension
                )
            }.value
            guard !Task.isCancelled else { return }
            if let img {
                finalFrame = img
                scheduleHistogramUpdate()
            }
        }
    }

    private func scheduleHistogramUpdate() {
        let activeImage: CGImage? = {
            switch viewMode {
            case .original: return rawFrame
            case .lutOnly: return lutOnlyFrame ?? rawFrame
            case .finalLook, .splitCompare: return finalFrame ?? lutOnlyFrame ?? rawFrame
            }
        }()
        guard let image = activeImage else { return }
        histogramTask?.cancel()
        histogramTask = Task {
            // Subtle coalesce so rapid slider drags render image frames at full speed first
            try? await Task.sleep(nanoseconds: 45_000_000)
            guard !Task.isCancelled else { return }
            let bins = await Task.detached(priority: .utility) {
                AutoExposureAnalyzer.histogramBins(for: image, binCount: 48)
            }.value
            guard !Task.isCancelled else { return }
            histogramBins = bins
        }
    }

    private func runAutoExposure() {
        guard let clip, !isAnalyzingAI else { return }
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
            if viewMode == .original || viewMode == .lutOnly {
                viewMode = .finalLook
            }
            scheduleGradeRender(for: clip, adjustments: auto, dimension: 25)
        }
    }

    private func togglePlayPause() {
        if !usesLiveVideoPlayer {
            zoomActualSize = false
            if viewMode == .splitCompare { viewMode = .finalLook }
        }
        isPlaying.toggle()
    }

    private func installKeyboardMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Don't hijack Spacebar if user is typing in a text field
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
                return event
            }
            if event.keyCode == 49 && !event.modifierFlags.contains(.command) { // Spacebar
                togglePlayPause()
                return nil
            }
            if event.keyCode == 123 { // Left arrow
                if event.modifierFlags.contains(.option) {
                    model.selectAdjacentClip(delta: -1)
                } else if durationSeconds > 0 {
                    scrubFraction = max(0, scrubFraction - (2.0 / durationSeconds))
                    seekRequestFraction = scrubFraction
                }
                return nil
            }
            if event.keyCode == 124 { // Right arrow
                if event.modifierFlags.contains(.option) {
                    model.selectAdjacentClip(delta: 1)
                } else if durationSeconds > 0 {
                    scrubFraction = min(0.995, scrubFraction + (2.0 / durationSeconds))
                    seekRequestFraction = scrubFraction
                }
                return nil
            }
            return event
        }
    }

    private func removeKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
