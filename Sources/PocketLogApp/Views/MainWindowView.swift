import PocketLogCore
import SwiftUI

/// Primary application shell: collapsible sidebar, flat clip table with floating Liquid Glass export capsule,
/// right-hand Inspector, and native Liquid Glass toolbar.
struct MainWindowView: View {
    @Bindable var model: AppModel
    @Bindable var cameraMonitor: CameraVolumeMonitor
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model, cameraMonitor: cameraMonitor)
        } detail: {
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    if let banner = model.bannerMessage {
                        statusBanner(message: banner, isError: model.bannerIsError)
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }

                    ClipTableView(model: model)
                }

                // Floating UncensoredLabs Undo toast (sharp 0px + pill CTA)
                if let toast = model.undoToastMessage {
                    HStack(spacing: 12) {
                        Text(toast)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(DesignTokens.foreground)
                        Button("Undo") {
                            model.performUndo()
                        }
                        .buttonStyle(UncensoredPillButtonStyle(.primary, compact: true))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .floatingGlassChrome(variant: .regular, in: Rectangle())
                    .padding(.top, 12)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .navigationTitle(model.selectedFilter.displayName)
            .navigationSubtitle(subtitleText)
            .inspector(isPresented: $model.inspectorVisible) {
                PreviewInspectorView(model: model)
                    .inspectorColumnWidth(min: 270, ideal: 310, max: 380)
            }
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search clips")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    let urls = FinderDialogs.chooseVideoFiles()
                    if !urls.isEmpty { model.addURLs(urls) }
                } label: {
                    Label("Add Clips", systemImage: "plus")
                }
                .help("Add MP4 or MOV video clips (⌘O)")

                Button {
                    if let folder = FinderDialogs.chooseFolder(title: "Add Video Folder", prompt: "Add Folder") {
                        model.addURLs([folder])
                    }
                } label: {
                    Label("Add Folder", systemImage: "folder.badge.plus")
                }
                .help("Add video clips from a folder (subfolders skipped) (⇧⌘O)")

                Button {
                    model.reinspectSelected()
                } label: {
                    Label("Re-inspect", systemImage: "arrow.clockwise")
                }
                .disabled(model.clips.isEmpty || model.isInspecting)
                .help("Re-run metadata and luminance inspection (⌘R)")

                Button(role: .destructive) {
                    if model.selectedClipCount > 0 {
                        model.removeSelectedClips()
                    } else {
                        model.showResetConfirm = true
                    }
                } label: {
                    let selectedCount = model.selectedClipCount
                    Image(systemName: "trash")
                        .overlay(alignment: .topTrailing) {
                            if selectedCount > 0 {
                                Text(selectedCount > 99 ? "99+" : "\(selectedCount)")
                                    .font(.system(size: 8, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(DesignTokens.invertedInk)
                                    .padding(.horizontal, selectedCount > 9 ? 3.5 : 0)
                                    .frame(minWidth: 13, minHeight: 13)
                                    .background(Capsule().fill(DesignTokens.red))
                                    .fixedSize()
                                    .offset(x: 6, y: -5)
                            }
                        }
                        .accessibilityLabel(selectedCount > 0 ? "Remove \(selectedCount) selected clips" : "Clear all clips")
                }
                .disabled(model.clips.isEmpty || model.isExporting)
                .help(
                    model.selectedClipCount > 0
                        ? "Remove \(model.selectedClipCount) selected \(model.selectedClipCount == 1 ? "clip" : "clips") from the queue (⌘Z to undo)"
                        : "Clear all queued clips, filters, and adjustments (your loaded LUTs stay intact)"
                )

                Button {
                    withAnimation(DesignTokens.spring(reduceMotion: reduceMotion)) {
                        model.inspectorVisible.toggle()
                    }
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
                .help("Show or hide the clip inspector (⌥⌘I)")
            }
        }
        .background(DesignTokens.canvas)
        .background(WindowFrameAutosaver(name: "PocketLogMainWindow"))
        .sheet(isPresented: $model.showLargePreview) {
            LargePreviewSheetView(model: model)
        }
        .sheet(isPresented: $model.showExportSheet) {
            ExportOptionsSheet(model: model)
        }
        .sheet(isPresented: $model.showSetupSheet) {
            SetupSheetView(model: model)
        }
        .sheet(isPresented: $model.showAboutSheet) {
            AboutView()
        }
        .sheet(isPresented: $model.showCommandPalette) {
            CommandPaletteView(model: model, cameraMonitor: cameraMonitor)
        }
        .sheet(item: $cameraMonitor.pendingPromptVolume) { volume in
            CameraImportSheetView(model: model, monitor: cameraMonitor, volume: volume)
        }
        .alert("Reset All Clips and Adjustments?", isPresented: $model.showResetConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Reset All", role: .destructive) {
                model.resetAll()
            }
        } message: {
            Text("This clears all \(model.clips.count) queued clips, filters, and lighting adjustments. Your loaded LUTs and original video files aren't changed, and you can undo this with ⌘Z.")
        }
        .alert("Reset All Edits?", isPresented: $model.showResetEditsConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Reset All Edits", role: .destructive) {
                model.resetAllEdits()
            }
        } message: {
            Text("This resets exposure, lighting, and manual profile choices on all \(model.count(for: .edited)) edited clips. Your clips stay in the queue, and you can undo this with ⌘Z.")
        }
        .onAppear {
            model.undoManager = undoManager
        }
        .onChange(of: undoManager) { _, newValue in
            model.undoManager = newValue
        }
    }

    private var subtitleText: String {
        let count = model.filteredClips.count
        if count == 0 { return "No clips" }
        var parts: [String] = ["\(count) \(count == 1 ? "clip" : "clips")"]
        let reviewCount = model.count(for: .needsReview)
        if reviewCount > 0 {
            parts.append("\(reviewCount) needs review")
        }
        let selected = model.selectedClipCount
        if selected > 0 {
            parts.append("\(selected) selected · ⌘-Click to deselect")
        }
        return parts.joined(separator: " · ")
    }

    private func statusBanner(message: String, isError: Bool) -> some View {
        let tint = isError ? DesignTokens.amber : DesignTokens.teal
        return HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(DesignTokens.foreground)
                .lineLimit(2)
            Spacer()
            if let summary = model.lastExportSummary {
                Button("Reveal in Finder") {
                    FinderDialogs.revealInFinder(summary.destinationURL)
                }
                .buttonStyle(UncensoredPillButtonStyle(.secondary, compact: true))
            }
            Button {
                withAnimation(DesignTokens.spring(reduceMotion: reduceMotion)) {
                    model.bannerMessage = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(DesignTokens.muted)
            .help("Dismiss message")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(tint.opacity(0.08))
        .overlay(alignment: .bottom) {
            Rectangle().fill(tint.opacity(0.35)).frame(height: 1)
        }
    }
}
