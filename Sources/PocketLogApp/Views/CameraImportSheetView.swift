import AppKit
import AVFoundation
import PocketLogCore
import SwiftUI

/// Represents a mounted camera or SD card containing DJI / MP4 / MOV clips.
struct ConnectedCameraVolume: Identifiable, Sendable, Equatable {
    let id: String
    let volumeURL: URL
    let displayName: String
    let videoURLs: [URL]
    let totalBytes: Int64

    var clipCount: Int { videoURLs.count }

    var isLikelyDJI: Bool {
        let lowerName = displayName.lowercased()
        if lowerName.contains("dji") || lowerName.contains("osmo") || lowerName.contains("pocket") {
            return true
        }
        return videoURLs.contains { $0.lastPathComponent.uppercased().hasPrefix("DJI_") }
    }
}

/// Watches macOS mounted volumes for directly plugged-in cameras and SD cards.
@MainActor
@Observable
final class CameraVolumeMonitor {
    var connectedVolumes: [ConnectedCameraVolume] = []
    var pendingPromptVolume: ConnectedCameraVolume?
    var autoPromptOnConnect: Bool = true {
        didSet { UserDefaults.standard.set(autoPromptOnConnect, forKey: autoPromptKey) }
    }

    @ObservationIgnored private var mountObserver: NSObjectProtocol?
    @ObservationIgnored private var unmountObserver: NSObjectProtocol?
    @ObservationIgnored private var dismissedVolumeIDs = Set<String>()
    private let autoPromptKey = "PocketLog.AutoPromptCamera.v1"

    init() {
        if UserDefaults.standard.object(forKey: autoPromptKey) != nil {
            autoPromptOnConnect = UserDefaults.standard.bool(forKey: autoPromptKey)
        }
    }

    func start() {
        scanMountedVolumes(promptNew: false)

        let wsCenter = NSWorkspace.shared.notificationCenter
        mountObserver = wsCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            Task { @MainActor in
                guard let self else { return }
                try? await Task.sleep(nanoseconds: 700_000_000)
                if let url {
                    await self.inspectVolume(at: url, promptIfFound: self.autoPromptOnConnect)
                } else {
                    self.scanMountedVolumes(promptNew: self.autoPromptOnConnect)
                }
            }
        }

        unmountObserver = wsCenter.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            Task { @MainActor in
                guard let self else { return }
                if let url {
                    let path = url.standardizedFileURL.path
                    self.connectedVolumes.removeAll { $0.id == path }
                    self.dismissedVolumeIDs.remove(path)
                    if self.pendingPromptVolume?.id == path {
                        self.pendingPromptVolume = nil
                    }
                } else {
                    self.scanMountedVolumes(promptNew: false)
                }
            }
        }
    }

    func scanMountedVolumes(promptNew: Bool) {
        let keys: [URLResourceKey] = [.volumeIsRemovableKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeNameKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []

        let removable = urls.filter { url in
            guard let vals = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            if vals.volumeIsLocal != true { return false }
            if vals.volumeIsInternal == true { return false }
            let path = url.path
            if path == "/" || path.hasPrefix("/System") { return false }
            return vals.volumeIsRemovable == true || path.hasPrefix("/Volumes/")
        }

        Task {
            var activeIDs = Set<String>()
            for url in removable {
                activeIDs.insert(url.standardizedFileURL.path)
                await inspectVolume(at: url, promptIfFound: promptNew)
            }
            connectedVolumes.removeAll { !activeIDs.contains($0.id) }
        }
    }

    private func inspectVolume(at volumeURL: URL, promptIfFound: Bool) async {
        let id = volumeURL.standardizedFileURL.path
        let name = (try? volumeURL.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? volumeURL.lastPathComponent

        let scanned: ConnectedCameraVolume? = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let dcimURL = volumeURL.appendingPathComponent("DCIM")
            let lowerName = name.lowercased()
            let looksLikeCamera = fm.fileExists(atPath: dcimURL.path)
                || lowerName.contains("dji")
                || lowerName.contains("osmo")
                || lowerName.contains("pocket")
                || lowerName.contains("sdcard")
                || lowerName.contains("sd_")

            guard looksLikeCamera else { return nil }
            let scanRoot = fm.fileExists(atPath: dcimURL.path) ? dcimURL : volumeURL
            let discovered = ClipDiscovery.collectVideoFiles(from: [scanRoot], recursive: true)
            guard !discovered.isEmpty else { return nil }

            let totalBytes = discovered.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
            return ConnectedCameraVolume(
                id: id,
                volumeURL: volumeURL,
                displayName: name,
                videoURLs: discovered.map(\.url),
                totalBytes: totalBytes
            )
        }.value

        guard let volume = scanned else { return }

        if let existingIdx = connectedVolumes.firstIndex(where: { $0.id == id }) {
            connectedVolumes[existingIdx] = volume
        } else {
            connectedVolumes.append(volume)
        }

        if promptIfFound && !dismissedVolumeIDs.contains(id) {
            pendingPromptVolume = volume
        }
    }

    func dismissPrompt(for volume: ConnectedCameraVolume) {
        dismissedVolumeIDs.insert(volume.id)
        if pendingPromptVolume?.id == volume.id {
            pendingPromptVolume = nil
        }
    }

    /// Safely unmounts and ejects a connected camera or SD card volume.
    func ejectVolume(_ volume: ConnectedCameraVolume, completion: @escaping @MainActor (Result<String, Error>) -> Void) {
        let url = volume.volumeURL
        let name = volume.displayName
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                }.value
                self.connectedVolumes.removeAll { $0.id == volume.id }
                self.dismissedVolumeIDs.remove(volume.id)
                if self.pendingPromptVolume?.id == volume.id {
                    self.pendingPromptVolume = nil
                }
                Haptics.generic()
                completion(.success(name))
            } catch {
                completion(.failure(error))
            }
        }
    }
}

/// Camera / SD card import dialog with instant video thumbnails and live video preview.
struct CameraImportSheetView: View {
    @Bindable var model: AppModel
    @Bindable var monitor: CameraVolumeMonitor
    let volume: ConnectedCameraVolume
    @Environment(\.dismiss) private var dismiss

    @State private var selectedURLs: Set<URL> = []
    @State private var activePreviewURL: URL?
    @State private var isPlayingPreview = false
    @State private var previewFraction: Double = 0.0
    @State private var seekFraction: Double?
    @State private var previewDuration: Double = 0
    @State private var stillPreviewImage: CGImage?
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                AdaptiveAppIconView(size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(volume.isLikelyDJI ? "Camera Connected" : "Media Card Connected")
                        .font(.system(size: 17, weight: .semibold))
                    Text("\(volume.displayName) · \(volume.clipCount) \(volume.clipCount == 1 ? "video" : "videos") · \(CopyFormatting.formatBytes(volume.totalBytes))")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Button {
                    selectedURLs = selectedURLs.count == volume.videoURLs.count ? [] : Set(volume.videoURLs)
                } label: {
                    Text(selectedURLs.count == volume.videoURLs.count ? "Deselect All" : "Select All")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
                .appleHover(scale: 1.025, cornerRadius: 6, highlight: false)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // Split layout: Thumbnail clip list (left) + Live Video Preview (right)
            HStack(spacing: 0) {
                // Clip list with fast embedded/keyframe thumbnails + ⌘-click import toggle
                List(volume.videoURLs, id: \.self, selection: $activePreviewURL) { url in
                    CameraClipRow(
                        url: url,
                        isSelectedForImport: selectedURLs.contains(url),
                        onToggleImport: {
                            Haptics.alignment()
                            if selectedURLs.contains(url) {
                                selectedURLs.remove(url)
                            } else {
                                selectedURLs.insert(url)
                            }
                        }
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        activePreviewURL = url
                        // ⌘+Click toggles that video's import selection immediately
                        if NSEvent.modifierFlags.contains(.command) {
                            Haptics.alignment()
                            if selectedURLs.contains(url) {
                                selectedURLs.remove(url)
                            } else {
                                selectedURLs.insert(url)
                            }
                        }
                    }
                    .tag(url)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .frame(minWidth: 300, idealWidth: 330, maxWidth: 370)

                Divider()

                // Live Preview pane — matches exact video aspect ratio (zero crop, zero black bars!)
                previewPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .controlBackgroundColor))
            }

            Divider()

            // Footer
            HStack {
                Toggle("Show automatically when a camera connects", isOn: $monitor.autoPromptOnConnect)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    isPlayingPreview = false
                    monitor.ejectVolume(volume) { result in
                        switch result {
                        case .success(let name):
                            model.showInfo("Ejected \(name) safely.")
                            dismiss()
                        case .failure(let error):
                            model.showError("Couldn't eject \(volume.displayName): \(error.localizedDescription)")
                        }
                    }
                } label: {
                    Label("Eject", systemImage: "eject.fill")
                }
                .controlSize(.regular)
                .appleHover(scale: 1.025, cornerRadius: 7, highlight: false)
                .help("Safely eject \(volume.displayName)")

                Button("Not Now", role: .cancel) {
                    isPlayingPreview = false
                    monitor.dismissPrompt(for: volume)
                    dismiss()
                }
                .controlSize(.regular)
                .appleHover(scale: 1.025, cornerRadius: 7, highlight: false)

                Button {
                    isPlayingPreview = false
                    let chosen = volume.videoURLs.filter { selectedURLs.contains($0) }
                    if !chosen.isEmpty {
                        Haptics.generic()
                        model.addURLs(chosen)
                    }
                    monitor.dismissPrompt(for: volume)
                    dismiss()
                } label: {
                    Text(selectedURLs.isEmpty ? "Import" : "Import \(selectedURLs.count) \(selectedURLs.count == 1 ? "Clip" : "Clips")")
                        .monospacedDigit()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .appleHover(scale: 1.03, cornerRadius: 7, highlight: false)
                .disabled(selectedURLs.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 820, height: 500)
        .onAppear {
            selectedURLs = Set(volume.videoURLs)
            activePreviewURL = volume.videoURLs.first
            installSpaceMonitor()
        }
        .onDisappear {
            isPlayingPreview = false
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
        }
        .onChange(of: activePreviewURL) { _, _ in
            isPlayingPreview = false
            previewFraction = 0
            previewDuration = 0
        }
        .task(id: activePreviewURL) {
            if let url = activePreviewURL {
                loadStill(for: url)
            } else {
                stillPreviewImage = nil
            }
        }
    }

    private var previewAspectRatio: CGFloat {
        if let cg = stillPreviewImage, cg.width > 0, cg.height > 0 {
            return CGFloat(cg.width) / CGFloat(cg.height)
        }
        return 16.0 / 9.0
    }

    private var previewPane: some View {
        ZStack(alignment: .bottom) {
            if let url = activePreviewURL {
                ZStack {
                    RealTimeLUTPlayerView(
                        url: url,
                        baseLUT: nil,
                        adjustments: .neutral,
                        bypassLUT: true,
                        isPlaying: isPlayingPreview,
                        fillFrame: false,
                        currentFraction: $previewFraction,
                        seekRequestFraction: seekFraction,
                        onSeekHandled: { seekFraction = nil },
                        onDurationLoaded: { secs in previewDuration = secs }
                    )
                    .opacity(isPlayingPreview || stillPreviewImage == nil ? 1.0 : 0.0)

                    if !isPlayingPreview, let cg = stillPreviewImage {
                        Image(decorative: cg, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .allowsHitTesting(false)
                    }
                }
                .aspectRatio(previewAspectRatio, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Top-leading filename pill
                VStack {
                    HStack {
                        Text(url.lastPathComponent)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.45)))
                            .floatingGlassChrome(variant: .clear, in: Capsule())
                        Spacer()
                    }
                    Spacer()
                }
                .padding(12)
                .allowsHitTesting(false)

                // Floating Liquid Glass `.clear` play/pause + scrub bar
                HStack(spacing: 8) {
                    Button {
                        isPlayingPreview.toggle()
                    } label: {
                        Image(systemName: isPlayingPreview ? "pause.fill" : "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(AppleTactileButtonStyle(cornerRadius: 10, showsBackdrop: false))
                    .foregroundStyle(.white)
                    .help(isPlayingPreview ? "Pause (Space)" : "Play (Space)")

                    Text(CopyFormatting.formatDuration(previewDuration * previewFraction))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))
                        .monospacedDigit()
                        .frame(width: 36, alignment: .trailing)

                    Slider(value: $previewFraction, in: 0...0.995) { editing in
                        if editing && isPlayingPreview { isPlayingPreview = false }
                        seekFraction = previewFraction
                    }
                    .controlSize(.mini)
                    .frame(maxWidth: .infinity)

                    Text(CopyFormatting.formatDuration(previewDuration))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                        .monospacedDigit()
                        .frame(width: 36, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.40)))
                .floatingGlassChrome(variant: .clear, in: Capsule())
                .padding(12)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "film")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("Select a video to preview")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func loadStill(for url: URL) {
        let key = "\(url.path)|import_preview"
        if let cached = PreviewFrameCache.shared.get(key: key) {
            stillPreviewImage = cached.image
            return
        }
        Task {
            let loaded: CGImage? = await Task.detached(priority: .userInitiated) {
                if let cover = AtomInspector.extractEmbeddedCoverImage(url: url) {
                    return cover
                }
                let asset = AVURLAsset(url: url)
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 960, height: 540)
                gen.requestedTimeToleranceBefore = .positiveInfinity
                gen.requestedTimeToleranceAfter = .positiveInfinity
                return try? await gen.image(at: .zero).image
            }.value
            if let loaded {
                PreviewFrameCache.shared.set(key: key, image: loaded, duration: 0)
                if activePreviewURL == url {
                    stillPreviewImage = loaded
                }
            }
        }
    }

    private func installSpaceMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 49 && !event.modifierFlags.contains(.command) {
                if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
                    return event
                }
                isPlayingPreview.toggle()
                return nil
            }
            return event
        }
    }
}

/// Compact camera clip row with an instant async thumbnail and import checkbox.
private struct CameraClipRow: View {
    let url: URL
    let isSelectedForImport: Bool
    let onToggleImport: () -> Void
    @State private var thumbnail: CGImage?
    @State private var durationText: String = ""

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { isSelectedForImport },
                set: { _ in onToggleImport() }
            )) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()

            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.secondary.opacity(0.14))
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 64, height: 38)
            .clipped()
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 5) {
                    if !durationText.isEmpty {
                        Text(durationText)
                            .monospacedDigit()
                        Text("·")
                    }
                    if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                        Text(CopyFormatting.formatBytes(Int64(size)))
                            .monospacedDigit()
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .task(id: url) {
            await loadThumbnail()
        }
    }

    private func loadThumbnail() async {
        let key = "\(url.path)|thumb"
        if let cached = PreviewFrameCache.shared.get(key: key) {
            thumbnail = cached.image
            if cached.duration > 0 {
                durationText = CopyFormatting.formatDuration(cached.duration)
            }
            return
        }

        // Stage 1 (<2 ms instant): read embedded cover JPEG directly before touching AVFoundation!
        let fastCover: CGImage? = await Task.detached(priority: .userInitiated) {
            AtomInspector.extractEmbeddedCoverImage(url: url)
        }.value

        if let fastCover {
            PreviewFrameCache.shared.set(key: key, image: fastCover, duration: 0)
            thumbnail = fastCover
            return
        }

        // Stage 2: fallback only when no embedded cover exists
        let fallback: (CGImage?, Double) = await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            var dur: Double = 0
            if let d = try? await asset.load(.duration) {
                let s = CMTimeGetSeconds(d)
                if s.isFinite && s > 0 { dur = s }
            }
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 160, height: 96)
            gen.requestedTimeToleranceBefore = .positiveInfinity
            gen.requestedTimeToleranceAfter = .positiveInfinity
            let img = try? await gen.image(at: .zero).image
            return (img, dur)
        }.value

        if let img = fallback.0 {
            PreviewFrameCache.shared.set(key: key, image: img, duration: fallback.1)
            thumbnail = img
        }
        if fallback.1 > 0 {
            durationText = CopyFormatting.formatDuration(fallback.1)
        }
    }
}
