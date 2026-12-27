import PocketLogCore
import SwiftUI
import UniformTypeIdentifiers

/// Flat semantic clip table & drag-drop target (Content Layer — NO Liquid Glass).
struct ClipTableView: View {
    @Bindable var model: AppModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            // Contextual bar shown inside the Edited tab for one-click reset of all edits
            if model.selectedFilter == .edited && model.count(for: .edited) > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.accentColor)
                    Text("\(model.count(for: .edited)) edited \(model.count(for: .edited) == 1 ? "clip" : "clips")")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Button(role: .destructive) {
                        model.showResetEditsConfirm = true
                    } label: {
                        Label("Reset All Edits", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .controlSize(.small)
                    .appleHover(scale: 1.025, cornerRadius: 6, highlight: false)
                    .help("Remove all lighting adjustments and manual overrides (⌘Z to undo)")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
            }

            ZStack {
                Group {
                    if model.clips.isEmpty {
                        emptyQueueView
                    } else if model.filteredClips.isEmpty {
                        emptyFilterView
                    } else {
                        tableContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DotMatrixCanvas())

                if isDropTargeted {
                    Rectangle()
                        .strokeBorder(DesignTokens.foreground, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .background(Rectangle().fill(DesignTokens.foreground.opacity(0.05)))
                        .padding(14)
                        .allowsHitTesting(false)
                        .overlay {
                            VStack(spacing: 8) {
                                Image(systemName: "arrow.down.doc.fill")
                                    .font(.system(size: 28, weight: .semibold))
                                    .foregroundStyle(DesignTokens.foreground)
                                Text("Drop Clips, Folders, or .cube LUTs")
                                    .font(.system(size: 16, weight: .medium))
                                    .tracking(-0.3)
                                    .foregroundStyle(DesignTokens.foreground)
                                Text("PocketLog adds clips from the selected folder and never alters originals.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(DesignTokens.muted)
                            }
                        }
                }
            }

            Rectangle()
                .fill(DesignTokens.border)
                .frame(height: 1)

            // Sharp 0px export bar dock seated cleanly below the table & scrollbar
            HStack {
                ExportSettingsBar(model: model)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(DesignTokens.canvas)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private var tableContent: some View {
        Table(model.filteredClips, selection: $model.selection) {
            TableColumn("Clip") { clip in
                HStack(spacing: 8) {
                    Image(systemName: "film")
                        .foregroundStyle(DesignTokens.color(for: clip.effectiveProfile))
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(clip.fileName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(clip.isAlreadyExported ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let gradedBadge = clip.alreadyExportedBadgeText,
                               let gradedProfile = clip.alreadyExportedProfile {
                                let badgeColor = DesignTokens.color(for: gradedProfile)
                                Label(gradedBadge.uppercased(), systemImage: "checkmark.seal.fill")
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundStyle(badgeColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(badgeColor.opacity(0.08))
                                    .overlay(Rectangle().strokeBorder(badgeColor.opacity(0.32), lineWidth: 1))
                                    .fixedSize()
                                    .help("Already graded and exported in \(gradedProfile.displayName)")
                            }
                            if clip.hasLightingEdits {
                                Image(systemName: clip.lightingAdjustments.isAutoApplied ? "sparkles" : "slider.horizontal.3")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(clip.lightingAdjustments.isAutoApplied ? Color.accentColor : Color.indigo)
                                    .help(clip.lightingAdjustments.summaryText)
                                    .accessibilityLabel(clip.lightingAdjustments.isAutoApplied ? "AI Auto lighting applied" : "Manual lighting adjustments applied")
                            }
                            if clip.isOverridden {
                                Image(systemName: "hand.tap.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .help("Profile manually overridden to \(clip.effectiveProfile.displayName)")
                                    .accessibilityLabel("Profile manually overridden")
                            }
                        }
                        Text(secondaryLine(for: clip))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 2)
            }
            .width(min: 170, ideal: 215)

            TableColumn("Profile") { clip in
                Menu {
                    Button {
                        model.setManualOverride(.dLog2, for: targetIDs(including: clip.id))
                    } label: {
                        Label("D-Log 2", systemImage: LogProfile.dLog2.symbolName)
                    }
                    Button {
                        model.setManualOverride(.dLog, for: targetIDs(including: clip.id))
                    } label: {
                        Label("D-Log", systemImage: LogProfile.dLog.symbolName)
                    }
                    Button {
                        model.setManualOverride(.needsReview, for: targetIDs(including: clip.id))
                    } label: {
                        Label("Needs Review", systemImage: LogProfile.needsReview.symbolName)
                    }
                    Divider()
                    Button("Use Auto-Detect") {
                        model.setManualOverride(nil, for: targetIDs(including: clip.id))
                    }
                    .disabled(!clip.isOverridden)
                } label: {
                    HStack(spacing: 4) {
                        ProfilePill(profile: clip.effectiveProfile)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Choose a manual profile override for this clip")
            }
            .width(min: 94, ideal: 108)

            TableColumn("LUT") { clip in
                let activeLUT = model.lut(for: clip.effectiveProfile)
                if let activeLUT {
                    Label(shortLUTLabel(for: clip.effectiveProfile), systemImage: "cube.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(DesignTokens.color(for: clip.effectiveProfile))
                        .lineLimit(1)
                        .help(activeLUT.url.lastPathComponent)
                } else {
                    Label(clip.effectiveProfile == .needsReview ? "Not set" : "Missing", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }
            .width(min: 92, ideal: 116)

            TableColumn("Output name") { clip in
                Text(model.sampleRenderedFilename(for: clip))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.sampleRenderedFilename(for: clip))
            }
            .width(min: 130, ideal: 170)

            TableColumn("Status") { clip in
                statusCell(for: clip)
            }
            .width(min: 108, ideal: 122)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: VideoClip.ID.self) { ids in
            if !ids.isEmpty {
                Button(ids.count == 1 ? "Export Selected Clip…" : "Export \(ids.count) Selected Clips…") {
                    model.startExport(clipIDs: ids)
                }
                .disabled(model.isExporting)
                Divider()
                Button("Set to D-Log 2") {
                    model.setManualOverride(.dLog2, for: ids)
                }
                Button("Set to D-Log") {
                    model.setManualOverride(.dLog, for: ids)
                }
                Button("Mark Needs Review") {
                    model.setManualOverride(.needsReview, for: ids)
                }
                Button("Use Auto-Detect") {
                    model.setManualOverride(nil, for: ids)
                }
                Divider()
                Button("Re-inspect Selected") {
                    Task { await model.inspectClips(ids: ids) }
                }
                if ids.count == 1, let first = ids.first, let clip = model.clips.first(where: { $0.id == first }) {
                    Button("Reveal Source in Finder") {
                        FinderDialogs.revealInFinder(clip.sourceURL)
                    }
                    if case .completed(let outURL, _, _) = clip.status {
                        Button("Reveal Export in Finder") {
                            FinderDialogs.revealInFinder(outURL)
                        }
                    }
                }
                Divider()
                Button("Remove from Queue", role: .destructive) {
                    model.removeClips(withIDs: ids)
                }
            } else {
                Button("Export All Clips…") {
                    model.startExport(forceAll: true)
                }
                .disabled(model.clips.isEmpty || model.isExporting)
            }
        }
    }

    @ViewBuilder
    private func statusCell(for clip: VideoClip) -> some View {
        switch clip.status {
        case .pending:
            Text("Queued")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .inspecting:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.small)
                Text("Inspecting…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        case .ready:
            if clip.isAlreadyExported {
                Label("Already Exported", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.green)
                    .help(clip.alreadyExportedBadgeText ?? "Already graded and exported")
            } else {
                Label("Ready", systemImage: "checkmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        case .converting(let progress, let speed, _):
            VStack(alignment: .leading, spacing: 2) {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                Text("\(Int((progress * 100).rounded()))%\(speed.map { " · \($0)" } ?? "")")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.blue)
            }
        case .completed(_, _, let bytes):
            VStack(alignment: .leading, spacing: 1) {
                Label("Exported", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.green)
                Text(CopyFormatting.formatBytes(bytes))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        case .skipped(let reason):
            Label("Skipped", systemImage: "arrow.uturn.right.circle")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .help(reason)
        case .failed(let message):
            Label("Failed", systemImage: "xmark.circle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.red)
                .help(message)
        }
    }

    private var emptyQueueView: some View {
        VStack(spacing: 18) {
            AdaptiveAppIconView(size: 72)

            VStack(spacing: 6) {
                Text("DROP D-LOG CLIPS")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(1.6)
                    .foregroundStyle(DesignTokens.muted)
                Text("Convert Full-Quality Log Footage")
                    .font(.system(size: 24, weight: .regular))
                    .tracking(-0.8)
                    .foregroundStyle(DesignTokens.foreground)
                Text("Drag MP4 or MOV files, folders, or .cube LUTs to begin. Original files are never modified.")
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }

            HStack(spacing: 10) {
                Button {
                    let urls = FinderDialogs.chooseVideoFiles()
                    if !urls.isEmpty { model.addURLs(urls) }
                } label: {
                    Label("Add Clips…", systemImage: "plus")
                }
                .buttonStyle(UncensoredPillButtonStyle(.primary, compact: false))

                Button {
                    if let folder = FinderDialogs.chooseFolder(title: "Add Video Folder", prompt: "Add Folder", message: "Adds MP4 and MOV clips directly inside the chosen folder.") {
                        model.addURLs([folder])
                    }
                } label: {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(UncensoredPillButtonStyle(.secondary, compact: false))
            }

            if !model.toolStatus.canConvert {
                Button {
                    model.showSetupSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("ffmpeg isn't installed yet — click to view setup options.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(Color.orange.opacity(0.10))
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 24)
    }

    private var emptyFilterView: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            Text("No clips match this filter")
                .font(.system(size: 15, weight: .semibold))
            Button("Show All Clips") {
                model.selectedFilter = .all
                model.searchText = ""
            }
            .controlSize(.small)
        }
    }

    private func targetIDs(including clickedID: VideoClip.ID) -> Set<VideoClip.ID> {
        model.selection.contains(clickedID) ? model.selection : [clickedID]
    }

    private func shortLUTLabel(for profile: LogProfile) -> String {
        switch profile {
        case .dLog2: return "D-Log 2"
        case .dLog: return "D-Log"
        case .needsReview: return "Not set"
        }
    }

    private func secondaryLine(for clip: VideoClip) -> String {
        guard let tech = clip.detection?.technical else {
            return CopyFormatting.formatBytes(clip.fileSizeBytes)
        }
        var parts: [String] = []
        if tech.width != nil && tech.height != nil { parts.append(tech.resolutionLabel) }
        if tech.frameRate != nil { parts.append(tech.fpsLabel) }
        if let dur = tech.durationSeconds { parts.append(CopyFormatting.formatDuration(dur)) }
        parts.append(CopyFormatting.formatBytes(clip.fileSizeBytes))
        return parts.joined(separator: " · ")
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        final class URLCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [URL] = []
            func append(_ url: URL) {
                lock.lock()
                items.append(url)
                lock.unlock()
            }
            func snapshot() -> [URL] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }
        let collector = URLCollector()

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    var found: URL?
                    if let data = item as? Data {
                        found = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        found = url
                    } else if let str = item as? String {
                        found = URL(string: str)
                    }
                    if let found {
                        collector.append(found)
                    }
                }
            }
        }

        group.notify(queue: .main) {
            let urls = collector.snapshot()
            if !urls.isEmpty {
                model.addURLs(urls)
            }
        }
        return true
    }
}
