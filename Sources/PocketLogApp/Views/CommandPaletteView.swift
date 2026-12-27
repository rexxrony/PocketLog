import PocketLogCore
import SwiftUI

/// Lightweight `⌘K` universal command palette (DESIGN.md §12).
/// Lets you jump straight to actions or queued clips from the keyboard.
struct CommandPaletteView: View {
    @Bindable var model: AppModel
    @Bindable var cameraMonitor: CameraVolumeMonitor
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""
    @FocusState private var searchFocused: Bool

    private struct QuickAction: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let shortcut: String?
        let isEnabled: Bool
        let run: () -> Void
    }

    private var actions: [QuickAction] {
        var list: [QuickAction] = [
            QuickAction(
                id: "add-clips", title: "Add Clips…", subtitle: "Choose videos from Finder",
                symbol: "plus", shortcut: "⌘O", isEnabled: true
            ) {
                let urls = FinderDialogs.chooseVideoFiles()
                if !urls.isEmpty { model.addURLs(urls) }
            },
            QuickAction(
                id: "add-folder", title: "Add Folder…", subtitle: "Scan a folder of videos",
                symbol: "folder.badge.plus", shortcut: "⇧⌘O", isEnabled: true
            ) {
                if let folder = FinderDialogs.chooseFolder(title: "Add Video Folder", prompt: "Add Folder") {
                    model.addURLs([folder])
                }
            },
            QuickAction(
                id: "import-camera", title: "Import from Camera…",
                subtitle: cameraMonitor.connectedVolumes.first.map { "\($0.displayName) connected" } ?? "Scan for plugged-in camera or SD card",
                symbol: "externaldrive.connected.to.line.below", shortcut: nil, isEnabled: true
            ) {
                if let vol = cameraMonitor.connectedVolumes.first {
                    cameraMonitor.pendingPromptVolume = vol
                } else {
                    cameraMonitor.scanMountedVolumes(promptNew: true)
                    model.showInfo("Checking for connected cameras and SD cards…")
                }
            },
            QuickAction(
                id: "preview", title: "Open Large Preview", subtitle: "View and adjust the selected clip",
                symbol: "arrow.up.left.and.arrow.down.right", shortcut: "⌘P", isEnabled: model.primarySelectedClip != nil
            ) {
                model.showLargePreview = true
            },
            QuickAction(
                id: "ai-auto-all", title: "Auto-Light All Clips", subtitle: "Balance lighting on every clip separately",
                symbol: "sparkles", shortcut: nil, isEnabled: !model.clips.isEmpty && !model.isRunningAIAll
            ) {
                model.runAIAutoOnAllClips { raw, lut in
                    PreviewRenderEngine.shared.render(cgImage: raw, baseLUT: lut, adjustments: .neutral, previewDimension: 21)
                }
            },
            QuickAction(
                id: "export",
                title: model.exportButtonTitle,
                subtitle: model.selectedClipCount > 0
                    ? "Convert and save the selected \(model.selectedClipCount == 1 ? "clip" : "clips")"
                    : "Convert and save all queued clips",
                symbol: "square.and.arrow.up", shortcut: "⌘E", isEnabled: !model.clips.isEmpty && !model.isExporting
            ) {
                model.startExport()
            },
            QuickAction(
                id: "export-options", title: "Export Options…", subtitle: "Quality, file naming, and destination",
                symbol: "slider.horizontal.3", shortcut: "⇧⌘E", isEnabled: true
            ) {
                model.showExportSheet = true
            },
            QuickAction(
                id: "eject-camera", title: "Eject Camera",
                subtitle: cameraMonitor.connectedVolumes.first?.displayName ?? "No camera connected",
                symbol: "eject.fill", shortcut: nil, isEnabled: !cameraMonitor.connectedVolumes.isEmpty
            ) {
                if let vol = cameraMonitor.connectedVolumes.first {
                    cameraMonitor.ejectVolume(vol) { result in
                        switch result {
                        case .success(let name): model.showInfo("Ejected \(name) safely.")
                        case .failure(let error): model.showError("Couldn't eject \(vol.displayName): \(error.localizedDescription)")
                        }
                    }
                }
            },
            QuickAction(
                id: "reset-edits", title: "Reset All Edits", subtitle: "Clear lighting and profile overrides",
                symbol: "arrow.counterclockwise", shortcut: nil, isEnabled: model.count(for: .edited) > 0
            ) {
                model.resetAllEdits()
            }
        ]
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            let q = query.lowercased()
            list = list.filter { $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) }
        }
        return list
    }

    private var matchingClips: [VideoClip] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return Array(model.clips.filter { $0.fileName.lowercased().contains(q) }.prefix(8))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search commands or clips…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($searchFocused)
                Button("Esc") { dismiss() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.14)))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(actions) { action in
                        Button {
                            dismiss()
                            action.run()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: action.symbol)
                                    .frame(width: 18)
                                    .foregroundStyle(action.isEnabled ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(action.title)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(action.isEnabled ? .primary : .tertiary)
                                    Text(action.subtitle)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let shortcut = action.shortcut {
                                    Text(shortcut)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!action.isEnabled)
                    }

                    if !matchingClips.isEmpty {
                        Divider().padding(.vertical, 6)
                        Text("Clips")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                        ForEach(matchingClips) { clip in
                            Button {
                                model.selection = [clip.id]
                                model.selectedFilter = .all
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: clip.effectiveProfile.symbolName)
                                        .frame(width: 18)
                                        .foregroundStyle(DesignTokens.color(for: clip.effectiveProfile))
                                    Text(clip.fileName)
                                        .font(.system(size: 12))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(clip.effectiveProfile.displayName)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .frame(width: 480, height: 380)
        .onAppear { searchFocused = true }
    }
}
