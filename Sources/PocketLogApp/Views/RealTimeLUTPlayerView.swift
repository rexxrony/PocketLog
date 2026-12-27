import AppKit
import AVFoundation
import CoreImage
import PocketLogCore
import SwiftUI

/// Thread-safe holder for the active CoreImage 3D LUT cube parameters read on CoreMedia's GPU render thread.
final class LiveLUTFilterState: @unchecked Sendable {
    private let lock = NSLock()
    private var dimension: Int = 0
    private var cubeData: Data?
    private var bypass: Bool = false

    func update(dimension: Int, cubeData: Data?, bypass: Bool) {
        lock.lock()
        self.dimension = dimension
        self.cubeData = cubeData
        self.bypass = bypass
        lock.unlock()
    }

    func snapshot() -> (dimension: Int, cubeData: Data?, bypass: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (dimension, cubeData, bypass)
    }
}

/// Hardware-accelerated `AVPlayerLayer` host view rendering real 60/120 fps video
/// with zero-copy CoreImage `CIColorCubeWithColorSpace` LUT grading on Apple Silicon's GPU.
struct RealTimeLUTPlayerView: NSViewRepresentable {
    let url: URL
    let baseLUT: CubeLUT?
    let adjustments: LightingAdjustments
    let bypassLUT: Bool
    let isPlaying: Bool
    var fillFrame: Bool = false
    @Binding var currentFraction: Double
    let seekRequestFraction: Double?
    let onSeekHandled: () -> Void
    let onDurationLoaded: (Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        context.coordinator.attach(to: view)
        context.coordinator.loadAsset(url: url, baseLUT: baseLUT, adjustments: adjustments, bypass: bypassLUT)
        return view
    }

    func updateNSView(_ nsView: PlayerContainerView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        nsView.playerLayer.videoGravity = fillFrame ? .resizeAspectFill : .resizeAspect

        if coord.loadedURL != url {
            coord.loadAsset(url: url, baseLUT: baseLUT, adjustments: adjustments, bypass: bypassLUT)
        } else {
            coord.updateFilter(baseLUT: baseLUT, adjustments: adjustments, bypass: bypassLUT)
        }

        if let seekFrac = seekRequestFraction {
            coord.seek(to: seekFrac)
            DispatchQueue.main.async {
                onSeekHandled()
            }
        }

        if isPlaying {
            if coord.player.rate == 0 {
                coord.player.play()
            }
        } else {
            if coord.player.rate != 0 {
                coord.player.pause()
            }
        }
    }

    static func dismantleNSView(_ nsView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    final class PlayerContainerView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = CALayer()
            layer?.backgroundColor = NSColor.black.cgColor
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }

    @MainActor
    final class Coordinator {
        var parent: RealTimeLUTPlayerView
        let player = AVPlayer()
        let filterState = LiveLUTFilterState()
        var loadedURL: URL?
        private var timeObserver: Any?
        private var endObserver: NSObjectProtocol?
        private var durationSeconds: Double = 0
        private var lastFilterKey: String = ""
        private var buildTask: Task<Void, Never>?
        private var activeComposition: AVVideoComposition?

        init(parent: RealTimeLUTPlayerView) {
            self.parent = parent
            player.actionAtItemEnd = .none
        }

        func attach(to view: PlayerContainerView) {
            view.playerLayer.player = player
        }

        func loadAsset(url: URL, baseLUT: CubeLUT?, adjustments: LightingAdjustments, bypass: Bool) {
            teardownObservers()
            loadedURL = url
            durationSeconds = 0
            lastFilterKey = ""
            updateFilter(baseLUT: baseLUT, adjustments: adjustments, bypass: bypass)

            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 1.5
            let stateBox = filterState
            let sharedEngine = PreviewRenderEngine.shared
            let colorSpace = sharedEngine.workingSpace
            let sharedCIContext = sharedEngine.context

            // Build async GPU video composition so frames decode on Apple Media Engine and grade on Metal GPU
            buildTask?.cancel()
            buildTask = Task {
                guard let dur = try? await asset.load(.duration) else { return }
                let secs = CMTimeGetSeconds(dur)
                if secs.isFinite && secs > 0 {
                    durationSeconds = secs
                    parent.onDurationLoaded(secs)
                }

                let composition = try? await AVVideoComposition.videoComposition(with: asset) { request in
                    let snap = stateBox.snapshot()
                    let src = request.sourceImage.clampedToExtent()

                    if !snap.bypass, let data = snap.cubeData, snap.dimension >= 2,
                       let filter = CIFilter(name: "CIColorCubeWithColorSpace") {
                        filter.setValue(src, forKey: kCIInputImageKey)
                        filter.setValue(snap.dimension, forKey: "inputCubeDimension")
                        filter.setValue(data, forKey: "inputCubeData")
                        filter.setValue(colorSpace, forKey: "inputColorSpace")
                        if let output = filter.outputImage?.cropped(to: request.sourceImage.extent) {
                            request.finish(with: output, context: sharedCIContext)
                            return
                        }
                    }

                    request.finish(with: request.sourceImage, context: sharedCIContext)
                }

                guard !Task.isCancelled else { return }
                if let composition {
                    activeComposition = composition
                    item.videoComposition = composition
                }
                player.replaceCurrentItem(with: item)

                // Loop smoothly when reaching end of clip
                endObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { [weak coordinator = self] _ in
                    Task { @MainActor in
                        coordinator?.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                        if coordinator?.parent.isPlaying == true {
                            coordinator?.player.play()
                        }
                    }
                }

                // 20 Hz UI timeline updates (ultra low overhead)
                let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
                timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak coordinator = self] time in
                    Task { @MainActor in
                        guard let coordinator, coordinator.durationSeconds > 0 else { return }
                        let current = CMTimeGetSeconds(time)
                        if current.isFinite && current >= 0 {
                            let frac = max(0.0, min(1.0, current / coordinator.durationSeconds))
                            if coordinator.parent.isPlaying {
                                coordinator.parent.currentFraction = frac
                            }
                        }
                    }
                }

                if parent.currentFraction > 0.01 && secs > 0 {
                    seek(to: parent.currentFraction)
                }
                if parent.isPlaying {
                    player.play()
                }
            }
        }

        func updateFilter(baseLUT: CubeLUT?, adjustments: LightingAdjustments, bypass: Bool) {
            let key = "\(baseLUT?.sha256Hex ?? "none")|\(adjustments.summaryText)|\(bypass)"
            guard key != lastFilterKey else { return }
            lastFilterKey = key

            if bypass {
                filterState.update(dimension: 0, cubeData: nil, bypass: true)
                refreshCurrentFrameIfPaused()
                return
            }

            // Compute fast 21³ float table off the main thread for instant live slider grading during playback
            Task.detached(priority: .userInitiated) { [filterState = self.filterState, weak coordinator = self] in
                if let baseLUT {
                    let base = PreviewRenderEngine.shared.cachedTableForPlayback(lut: baseLUT, dimension: 25)
                    if adjustments.isIdentity {
                        filterState.update(dimension: base.dimension, cubeData: base.data, bypass: false)
                    } else {
                        let count = base.dimension * base.dimension * base.dimension
                        var out = [Float](repeating: 1.0, count: count * 4)
                        base.data.withUnsafeBytes { raw in
                            let src = raw.bindMemory(to: Float.self)
                            for i in 0..<count {
                                let b = i * 4
                                let (r, g, bVal) = adjustments.apply(r: src[b], g: src[b + 1], b: src[b + 2])
                                out[b] = r
                                out[b + 1] = g
                                out[b + 2] = bVal
                                out[b + 3] = 1.0
                            }
                        }
                        filterState.update(
                            dimension: base.dimension,
                            cubeData: out.withUnsafeBufferPointer { Data(buffer: $0) },
                            bypass: false
                        )
                    }
                } else if !adjustments.isIdentity {
                    let id = PreviewRenderEngine.shared.cachedIdentityForPlayback(dimension: 17)
                    let count = id.dimension * id.dimension * id.dimension
                    var out = [Float](repeating: 1.0, count: count * 4)
                    id.data.withUnsafeBytes { raw in
                        let src = raw.bindMemory(to: Float.self)
                        for i in 0..<count {
                            let b = i * 4
                            let (r, g, bVal) = adjustments.apply(r: src[b], g: src[b + 1], b: src[b + 2])
                            out[b] = r
                            out[b + 1] = g
                            out[b + 2] = bVal
                            out[b + 3] = 1.0
                        }
                    }
                    filterState.update(
                        dimension: id.dimension,
                        cubeData: out.withUnsafeBufferPointer { Data(buffer: $0) },
                        bypass: false
                    )
                } else {
                    filterState.update(dimension: 0, cubeData: nil, bypass: true)
                }

                // Force AVPlayerLayer to immediately re-render the current frame when paused
                await MainActor.run {
                    coordinator?.refreshCurrentFrameIfPaused()
                }
            }
        }

        /// Invalidates CoreMedia's paused frame cache by assigning a copied `AVVideoComposition`,
        /// forcing `AVPlayerLayer` to re-run the GPU LUT filter immediately on the exact paused frame.
        private func refreshCurrentFrameIfPaused() {
            guard player.rate == 0, let item = player.currentItem, let comp = activeComposition else { return }
            if let copy = comp.mutableCopy() as? AVVideoComposition {
                activeComposition = copy
                item.videoComposition = copy
            }
        }

        func seek(to fraction: Double) {
            guard durationSeconds > 0 else { return }
            let target = CMTime(seconds: max(0, min(durationSeconds - 0.02, durationSeconds * fraction)), preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: CMTime(seconds: 0.05, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.05, preferredTimescale: 600))
        }

        private func teardownObservers() {
            buildTask?.cancel()
            buildTask = nil
            if let timeObserver {
                player.removeTimeObserver(timeObserver)
                self.timeObserver = nil
            }
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
        }

        func teardown() {
            player.pause()
            teardownObservers()
            player.replaceCurrentItem(with: nil)
        }
    }
}
