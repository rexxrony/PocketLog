import AppKit
import PocketLogCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    weak var cameraMonitor: CameraVolumeMonitor?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppearanceIconController.shared.start()
        cameraMonitor?.start()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu(title: "PocketLog")
        let addItem = NSMenuItem(title: "Add Clips…", action: #selector(dockAddClips), keyEquivalent: "")
        addItem.target = self
        menu.addItem(addItem)

        let exportItem = NSMenuItem(title: model?.exportButtonTitle ?? "Export All", action: #selector(dockExportBatch), keyEquivalent: "")
        exportItem.target = self
        exportItem.isEnabled = model?.canStartExport ?? false
        menu.addItem(exportItem)

        if model?.lastExportSummary != nil {
            let revealItem = NSMenuItem(title: "Reveal Last Export", action: #selector(dockRevealLastExport), keyEquivalent: "")
            revealItem.target = self
            menu.addItem(revealItem)
        }
        return menu
    }

    @objc private func dockAddClips() {
        let urls = FinderDialogs.chooseVideoFiles()
        if !urls.isEmpty { model?.addURLs(urls) }
    }

    @objc private func dockExportBatch() {
        model?.startExport()
    }

    @objc private func dockRevealLastExport() {
        if let url = model?.lastExportSummary?.destinationURL {
            FinderDialogs.revealInFinder(url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct PocketLogApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @State private var cameraMonitor = CameraVolumeMonitor()

    var body: some Scene {
        WindowGroup("PocketLog") {
            MainWindowView(model: model, cameraMonitor: cameraMonitor)
                .onAppear {
                    appDelegate.model = model
                    appDelegate.cameraMonitor = cameraMonitor
                }
        }
        .defaultSize(width: 1240, height: 740)
        .commands {
            CommandGroup(replacing: .appInfo) {}

            CommandGroup(replacing: .help) {
                Button("About PocketLog") {
                    model.showAboutSheet = true
                }
            }

            CommandGroup(after: .newItem) {
                Button("Add Clips…") {
                    let urls = FinderDialogs.chooseVideoFiles()
                    if !urls.isEmpty { model.addURLs(urls) }
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Add Folder…") {
                    if let folder = FinderDialogs.chooseFolder(title: "Add Video Folder", prompt: "Add Folder") {
                        model.addURLs([folder])
                    }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("Import from Camera…") {
                    if let vol = cameraMonitor.connectedVolumes.first {
                        cameraMonitor.pendingPromptVolume = vol
                    } else {
                        cameraMonitor.scanMountedVolumes(promptNew: true)
                        model.showInfo("Checking for connected cameras and SD cards…")
                    }
                }

                Divider()

                Button("Quick Commands…") {
                    model.showCommandPalette = true
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("Choose D-Log 2 LUT…") {
                    if let url = FinderDialogs.chooseCubeLUT(title: "Choose D-Log 2 LUT") {
                        model.loadLUT(from: url, for: .dLog2)
                    }
                }

                Button("Choose D-Log LUT…") {
                    if let url = FinderDialogs.chooseCubeLUT(title: "Choose D-Log LUT") {
                        model.loadLUT(from: url, for: .dLog)
                    }
                }

                Divider()

                Button("\(model.exportButtonTitle)…") {
                    model.startExport()
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(model.clips.isEmpty || model.isExporting)

                Button("Export Options…") {
                    model.showExportSheet = true
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }

            CommandMenu("Clips") {
                Button("Set Profile to D-Log 2") {
                    model.setManualOverride(.dLog2, for: model.selection)
                }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(model.selection.isEmpty)

                Button("Set Profile to D-Log") {
                    model.setManualOverride(.dLog, for: model.selection)
                }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(model.selection.isEmpty)

                Button("Mark Needs Review") {
                    model.setManualOverride(.needsReview, for: model.selection)
                }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(model.selection.isEmpty)

                Button("Use Auto-Detect") {
                    model.setManualOverride(nil, for: model.selection)
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(model.selection.isEmpty)

                Divider()

                Button("Open Large Preview…") {
                    model.showLargePreview = true
                }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(model.primarySelectedClip == nil)

                Button("Reset Lighting Adjustments") {
                    model.resetLighting(for: model.selection)
                }
                .disabled(model.selection.isEmpty)

                Button("Reset Lighting on All Clips") {
                    model.resetAllLighting()
                }
                .disabled(model.clips.isEmpty)

                Divider()

                Button("Re-inspect Selected") {
                    model.reinspectSelected()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.clips.isEmpty || model.isInspecting)

                Button("Deselect All") {
                    model.selection.removeAll()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(model.selection.isEmpty)

                Divider()

                Button("Remove Selected") {
                    model.removeSelectedClips()
                }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(model.selection.isEmpty)

                Button("Reset All…") {
                    model.showResetConfirm = true
                }
                .disabled(model.clips.isEmpty || model.isExporting)
            }

            CommandGroup(after: .toolbar) {
                Button(model.inspectorVisible ? "Hide Inspector" : "Show Inspector") {
                    model.inspectorVisible.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Button("Command-Line Tools…") {
                    model.showSetupSheet = true
                }
            }
        }

        Settings {
            SettingsView(model: model, cameraMonitor: cameraMonitor)
        }
    }
}
