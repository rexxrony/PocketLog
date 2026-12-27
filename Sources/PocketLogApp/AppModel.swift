import AppKit
import CoreGraphics
import Foundation
import Observation
import PocketLogCore
import SwiftUI

/// Single source of truth for PocketLog state, Undo/Redo, detection, and batch conversion.
@MainActor
@Observable
final class AppModel {
    // MARK: - Queue & Selection
    var clips: [VideoClip] = []
    var selection: Set<VideoClip.ID> = []
    var selectedFilter: ClipFilter = .all
    var searchText: String = ""

    // MARK: - Layout & Modals
    var inspectorVisible: Bool = true
    var showLargePreview: Bool = false
    var showExportSheet: Bool = false
    var showSetupSheet: Bool = false
    var showResetConfirm: Bool = false
    var showResetEditsConfirm: Bool = false
    var showAboutSheet: Bool = false
    var showCommandPalette: Bool = false
    var undoToastMessage: String?
    var bannerMessage: String?
    var bannerIsError: Bool = false
    var lastExportSummary: BatchExportSummary?

    // MARK: - LUT Slots
    var dLog2LUT: CubeLUT?
    var dLogLUT: CubeLUT?
    var dLog2LUTError: String?
    var dLogLUTError: String?

    // MARK: - Persistent Settings & Tooling
    var exportSettings: ExportSettings = ExportSettings() {
        didSet { persistSettings() }
    }
    var toolOverrides: ToolPathOverrides = ToolPathOverrides() {
        didSet {
            persistToolOverrides()
            refreshTools()
        }
    }
    var outputFolderURL: URL? {
        didSet { persistOutputFolder() }
    }
    var toolStatus: ToolEnvironmentStatus = ToolLocator.inspectEnvironment()

    // MARK: - Export Runtime State
    var isExporting: Bool = false
    var isInspecting: Bool = false
    var isRunningAIAll: Bool = false
    var aiBatchProgress: Double = 0
    var aiBatchStatusText: String = ""
    var overallExportProgress: Double = 0
    var activeExportClipName: String = ""
    var activeExportSpeed: String?
    var activeExportETA: Double?

    // MARK: - Preview State
    var applyLUTInPreview: Bool = true
    var splitCompareEnabled: Bool = false
    var splitComparePosition: Double = 0.5

    // MARK: - Internal Handles
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var aiBatchTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    private let settingsKey = "PocketLog.ExportSettings.v1"
    private let toolsKey = "PocketLog.ToolOverrides.v1"
    private let outputFolderKey = "PocketLog.OutputFolder.v1"
    private let dLog2PathKey = "PocketLog.DLog2LUTPath.v1"
    private let dLogPathKey = "PocketLog.DLogLUTPath.v1"

    init() {
        restorePreferences()
        refreshTools()
        updateDockBadge()
    }

    // MARK: - Computed Properties

    var filteredClips: [VideoClip] {
        let matched = clips.filter { clip in
            let matchesFilter: Bool
            switch selectedFilter {
            case .all: matchesFilter = true
            case .dLog2: matchesFilter = clip.effectiveProfile == .dLog2
            case .dLog: matchesFilter = clip.effectiveProfile == .dLog
            case .needsReview: matchesFilter = clip.effectiveProfile == .needsReview
            case .edited: matchesFilter = clip.isEdited
            case .completed: matchesFilter = clip.isExportedOrCompleted
            case .failed:
                if case .failed = clip.status { matchesFilter = true } else { matchesFilter = false }
            }

            guard matchesFilter else { return false }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !query.isEmpty else { return true }
            return clip.fileName.lowercased().contains(query)
                || clip.effectiveProfile.displayName.lowercased().contains(query)
                || clip.effectiveMethod.displayName.lowercased().contains(query)
                || (clip.alreadyExportedBadgeText?.lowercased().contains(query) ?? false)
                || (clip.detection?.technical.resolutionLabel.lowercased().contains(query) ?? false)
        }
        // Always place already-exported clips at the bottom while preserving relative order
        let unexported = matched.filter { !$0.isAlreadyExported }
        let alreadyExported = matched.filter { $0.isAlreadyExported }
        return unexported + alreadyExported
    }

    var primarySelectedClip: VideoClip? {
        if let firstID = selection.first, let clip = clips.first(where: { $0.id == firstID }) {
            return clip
        }
        return filteredClips.first
    }

    func count(for filter: ClipFilter) -> Int {
        switch filter {
        case .all: return clips.count
        case .dLog2: return clips.filter { $0.effectiveProfile == .dLog2 }.count
        case .dLog: return clips.filter { $0.effectiveProfile == .dLog }.count
        case .needsReview: return clips.filter { $0.effectiveProfile == .needsReview }.count
        case .edited: return clips.filter { $0.isEdited }.count
        case .completed:
            return clips.filter { $0.isExportedOrCompleted }.count
        case .failed:
            return clips.filter {
                if case .failed = $0.status { return true }
                return false
            }.count
        }
    }

    var missingLUTsForQueue: [LogProfile] {
        var missing: [LogProfile] = []
        if clips.contains(where: { $0.effectiveProfile == .dLog2 }) && dLog2LUT == nil {
            missing.append(.dLog2)
        }
        if clips.contains(where: { $0.effectiveProfile == .dLog }) && dLogLUT == nil {
            missing.append(.dLog)
        }
        return missing
    }

    var canStartExport: Bool {
        guard !isExporting, !clips.isEmpty, toolStatus.canConvert else { return false }
        if exportSettings.exportMode == .folder && outputFolderURL == nil { return false }
        if FilenameTemplate.validate(template: exportSettings.filenameTemplate) != nil { return false }
        return true
    }

    func lut(for profile: LogProfile) -> CubeLUT? {
        switch profile {
        case .dLog2: return dLog2LUT
        case .dLog: return dLogLUT
        case .needsReview:
            if let fallback = exportSettings.fallbackLUTForReview {
                return lut(for: fallback)
            }
            return nil
        }
    }

    func sampleRenderedFilename(for clip: VideoClip, sequence: Int = 1) -> String {
        let profile = clip.effectiveProfile
        let lutName = lut(for: profile)?.baseName ?? profile.expectedLUTFileName.replacingOccurrences(of: ".cube", with: "")
        let ctx = FilenameTemplate.RenderContext(
            originalBaseName: clip.baseName,
            profile: profile,
            lutBaseName: lutName,
            codec: exportSettings.codec,
            recordingDate: clip.recordingDate,
            sequenceNumber: sequence,
            resolutionToken: clip.detection?.technical.resolutionToken ?? "3840x2160",
            fpsToken: clip.detection?.technical.fpsToken ?? "59.94fps"
        )
        return FilenameTemplate.render(template: exportSettings.filenameTemplate, context: ctx)
    }

    // MARK: - Tool Discovery

    func refreshTools() {
        toolStatus = ToolLocator.inspectEnvironment(overrides: toolOverrides)
    }

    // MARK: - LUT Management (with Undo/Redo)

    func loadLUT(from url: URL, for profile: LogProfile, registerUndo: Bool = true) {
        let previousURL = profile == .dLog2 ? dLog2LUT?.url : dLogLUT?.url
        do {
            let parsed = try CubeLUT.load(from: url)
            if profile == .dLog2 {
                dLog2LUT = parsed
                dLog2LUTError = nil
                UserDefaults.standard.set(url.path, forKey: dLog2PathKey)
            } else if profile == .dLog {
                dLogLUT = parsed
                dLogLUTError = nil
                UserDefaults.standard.set(url.path, forKey: dLogPathKey)
            }
            showInfo("Loaded \(parsed.baseName).cube (\(parsed.size)×\(parsed.size)×\(parsed.size) 3D LUT).")

            if registerUndo, let undoManager {
                undoManager.registerUndo(withTarget: self) { target in
                    if let previousURL {
                        target.loadLUT(from: previousURL, for: profile, registerUndo: true)
                    } else {
                        target.clearLUT(for: profile, registerUndo: true)
                    }
                }
                undoManager.setActionName("Change \(profile.displayName) LUT")
            }
        } catch {
            let msg = error.localizedDescription
            if profile == .dLog2 { dLog2LUTError = msg }
            else if profile == .dLog { dLogLUTError = msg }
            showError(msg)
        }
    }

    func clearLUT(for profile: LogProfile, registerUndo: Bool = true) {
        let previousURL = profile == .dLog2 ? dLog2LUT?.url : dLogLUT?.url
        if profile == .dLog2 {
            dLog2LUT = nil
            dLog2LUTError = nil
            UserDefaults.standard.removeObject(forKey: dLog2PathKey)
        } else if profile == .dLog {
            dLogLUT = nil
            dLogLUTError = nil
            UserDefaults.standard.removeObject(forKey: dLogPathKey)
        }
        if registerUndo, let undoManager, let previousURL {
            undoManager.registerUndo(withTarget: self) { target in
                target.loadLUT(from: previousURL, for: profile, registerUndo: true)
            }
            undoManager.setActionName("Remove \(profile.displayName) LUT")
        }
    }

    // MARK: - Queue Operations (with Undo/Redo)

    func addURLs(_ urls: [URL]) {
        // Also support dropping .cube LUT files right onto the window!
        let cubeURLs = urls.filter { $0.pathExtension.lowercased() == "cube" }
        for cubeURL in cubeURLs {
            let lower = cubeURL.lastPathComponent.lowercased()
            if lower.contains("dlog2") || lower.contains("d-log2") || lower.contains("dlog_2") {
                loadLUT(from: cubeURL, for: .dLog2)
            } else if lower.contains("dlog") || lower.contains("d-log") {
                loadLUT(from: cubeURL, for: .dLog)
            } else if dLog2LUT == nil {
                loadLUT(from: cubeURL, for: .dLog2)
            } else {
                loadLUT(from: cubeURL, for: .dLog)
            }
        }

        let discovered = ClipDiscovery.collectVideoFiles(from: urls)
        guard !discovered.isEmpty else { return }

        let existingPaths = Set(clips.map { $0.sourceURL.resolvingSymlinksInPath().standardizedFileURL.path })
        var addedClips: [VideoClip] = []

        for file in discovered {
            let canonical = file.url.resolvingSymlinksInPath().standardizedFileURL.path
            guard !existingPaths.contains(canonical) else { continue }
            addedClips.append(VideoClip(
                sourceURL: file.url,
                fileSizeBytes: file.fileSizeBytes,
                fileModifiedDate: file.modifiedDate,
                status: .inspecting,
                relativeSubpath: file.relativeSubpath
            ))
        }

        guard !addedClips.isEmpty else {
            showInfo("Those clips are already in the queue.")
            return
        }

        clips.append(contentsOf: addedClips)
        let addedIDs = Set(addedClips.map(\.id))

        if let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                target.removeClips(withIDs: addedIDs, registerUndo: false)
                target.undoManager?.registerUndo(withTarget: target) { restoreTarget in
                    restoreTarget.clips.append(contentsOf: addedClips)
                    restoreTarget.updateDockBadge()
                }
            }
            undoManager.setActionName(addedClips.count == 1 ? "Add Clip" : "Add \(addedClips.count) Clips")
        }

        Task {
            await inspectClips(ids: addedIDs)
        }
    }

    func removeSelectedClips() {
        removeClips(withIDs: selection)
    }

    func removeClips(withIDs ids: Set<VideoClip.ID>, registerUndo: Bool = true) {
        let removedEntries = clips.enumerated().filter { ids.contains($0.element.id) }
        guard !removedEntries.isEmpty else { return }

        clips.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        updateDockBadge()

        if registerUndo, let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                for (idx, clip) in removedEntries.sorted(by: { $0.offset < $1.offset }) {
                    let insertIndex = min(idx, target.clips.count)
                    target.clips.insert(clip, at: insertIndex)
                }
                target.selection = ids
                target.updateDockBadge()
            }
            undoManager.setActionName(removedEntries.count == 1 ? "Remove Clip" : "Remove \(removedEntries.count) Clips")
        }
    }

    func clearQueue() {
        let snapshot = clips
        guard !snapshot.isEmpty else { return }
        clips.removeAll()
        selection.removeAll()
        updateDockBadge()
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                target.clips = snapshot
                target.updateDockBadge()
            }
            undoManager.setActionName("Clear Queue")
        }
    }

    /// Resets the queue, filters, search, overrides, lighting adjustments, and session status
    /// while keeping your loaded .cube LUTs and bundled tools ready. Fully Undo-able (⌘Z).
    func resetAll() {
        let previousClips = clips
        let previousSelection = selection
        let previousFilter = selectedFilter
        let previousSearch = searchText
        let previousOutputFolder = outputFolderURL

        clips.removeAll()
        selection.removeAll()
        selectedFilter = .all
        searchText = ""
        bannerMessage = nil
        lastExportSummary = nil
        overallExportProgress = 0
        updateDockBadge()

        if let undoManager, !previousClips.isEmpty {
            undoManager.registerUndo(withTarget: self) { target in
                target.clips = previousClips
                target.selection = previousSelection
                target.selectedFilter = previousFilter
                target.searchText = previousSearch
                target.outputFolderURL = previousOutputFolder
                target.updateDockBadge()
            }
            undoManager.setActionName("Reset All")
            showUndoToast("Queue cleared")
        }
    }

    func resetAllLighting() {
        let allIDs = Set(clips.map(\.id))
        guard !allIDs.isEmpty else { return }
        updateLighting(.neutral, for: allIDs, actionName: "Reset Lighting on All Clips")
        showInfo("Reset exposure and lighting adjustments on all \(allIDs.count) clips.")
    }

    /// Resets both lighting adjustments and manual profile overrides on every edited clip.
    /// Keeps all clips in the queue and supports Undo (⌘Z).
    func resetAllEdits() {
        let editedIndices = clips.indices.filter { clips[$0].isEdited }
        guard !editedIndices.isEmpty else { return }

        let previousLighting = Dictionary(uniqueKeysWithValues: editedIndices.map { (clips[$0].id, clips[$0].lightingAdjustments) })
        let previousOverrides = Dictionary(uniqueKeysWithValues: editedIndices.map { (clips[$0].id, clips[$0].manualOverride) })

        for idx in editedIndices {
            clips[idx].lightingAdjustments = .neutral
            clips[idx].manualOverride = nil
        }
        updateDockBadge()

        if let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                for (id, oldLight) in previousLighting {
                    if let idx = target.clips.firstIndex(where: { $0.id == id }) {
                        target.clips[idx].lightingAdjustments = oldLight
                    }
                }
                for (id, oldOverride) in previousOverrides {
                    if let idx = target.clips.firstIndex(where: { $0.id == id }) {
                        target.clips[idx].manualOverride = oldOverride
                    }
                }
                target.updateDockBadge()
            }
            undoManager.setActionName("Reset All Edits")
        }

        showInfo("Reset edits on \(editedIndices.count) clip\(editedIndices.count == 1 ? "" : "s").")
        Haptics.generic()
        showUndoToast("Reset edits on \(editedIndices.count) \(editedIndices.count == 1 ? "clip" : "clips")")
    }

    func showUndoToast(_ message: String) {
        toastTask?.cancel()
        undoToastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.undoToastMessage = nil
        }
    }

    func performUndo() {
        Haptics.levelChange()
        undoManager?.undo()
        undoToastMessage = nil
        toastTask?.cancel()
    }

    // MARK: - Profile Override (with Undo/Redo)

    func setManualOverride(_ profile: LogProfile?, for ids: Set<VideoClip.ID>, registerUndo: Bool = true) {
        var previous: [VideoClip.ID: LogProfile?] = [:]
        var changed = false

        for idx in clips.indices where ids.contains(clips[idx].id) {
            previous[clips[idx].id] = clips[idx].manualOverride
            if clips[idx].manualOverride != profile {
                clips[idx].manualOverride = profile
                changed = true
            }
        }

        guard changed else { return }
        Haptics.alignment()
        updateDockBadge()

        if registerUndo, let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                for (id, oldValue) in previous {
                    target.setManualOverride(oldValue, for: [id], registerUndo: true)
                }
            }
            if let profile {
                undoManager.setActionName("Set Profile to \(profile.displayName)")
            } else {
                undoManager.setActionName("Reset Profile to Auto-Detect")
            }
        }
    }

    func updateCodec(_ codec: OutputCodec, registerUndo: Bool = true) {
        let oldCodec = exportSettings.codec
        guard oldCodec != codec else { return }
        exportSettings.codec = codec
        if registerUndo, let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                target.updateCodec(oldCodec, registerUndo: true)
            }
            undoManager.setActionName("Change Output Codec")
        }
    }

    func updateFilenameTemplate(_ template: String, registerUndo: Bool = true) {
        let old = exportSettings.filenameTemplate
        guard old != template else { return }
        exportSettings.filenameTemplate = template
        if registerUndo, let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                target.updateFilenameTemplate(old, registerUndo: true)
            }
            undoManager.setActionName("Change Filename Template")
        }
    }

    // MARK: - Lighting & Auto Exposure (with Undo/Redo)

    func updateLighting(_ adjustments: LightingAdjustments, for ids: Set<VideoClip.ID>, actionName: String = "Adjust Lighting", registerUndo: Bool = true) {
        var previous: [VideoClip.ID: LightingAdjustments] = [:]
        var changed = false

        for idx in clips.indices where ids.contains(clips[idx].id) {
            previous[clips[idx].id] = clips[idx].lightingAdjustments
            if clips[idx].lightingAdjustments != adjustments {
                clips[idx].lightingAdjustments = adjustments
                changed = true
            }
        }

        guard changed else { return }

        if registerUndo, let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                for (id, oldValue) in previous {
                    target.updateLighting(oldValue, for: [id], actionName: actionName, registerUndo: true)
                }
            }
            undoManager.setActionName(actionName)
        }
    }

    func applyLightingToAll(from clip: VideoClip) {
        let allIDs = Set(clips.map(\.id))
        updateLighting(clip.lightingAdjustments, for: allIDs, actionName: "Copy Lighting to All Clips")
        showInfo("Copied exact lighting settings to all \(clips.count) clips.")
    }

    /// Runs on-device Apple Vision AI Auto Exposure SEPARATELY on every single clip in the queue.
    /// Each clip gets its own face/subject/scene-aware grade with one combined Undo step.
    func runAIAutoOnAllClips(renderBaseFrame: @escaping @Sendable (CGImage, CubeLUT?) -> CGImage?) {
        guard !isRunningAIAll, !clips.isEmpty else { return }
        isRunningAIAll = true
        aiBatchProgress = 0
        let total = clips.count
        aiBatchStatusText = "AI lighting 0 of \(total)…"

        let previousMap = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0.lightingAdjustments) })
        let workItems: [(VideoClip.ID, URL, CubeLUT?)] = clips.map { clip in
            (clip.id, clip.sourceURL, lut(for: clip.effectiveProfile))
        }

        aiBatchTask = Task { [weak self] in
            guard let self else { return }
            let maxWorkers = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
            var completedCount = 0
            var results: [(VideoClip.ID, LightingAdjustments)] = []
            results.reserveCapacity(total)

            await withTaskGroup(of: (VideoClip.ID, LightingAdjustments).self) { group in
                var nextIdx = 0
                for _ in 0..<min(maxWorkers, workItems.count) {
                    let (id, url, baseLUT) = workItems[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        let auto = await AutoExposureAnalyzer.analyzeVideo(
                            url: url,
                            baseLUT: baseLUT,
                            gradeFrame: renderBaseFrame
                        )
                        return (id, auto)
                    }
                }

                while let finished = await group.next() {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    results.append(finished)
                    completedCount += 1

                    if nextIdx < workItems.count && !Task.isCancelled {
                        let (id, url, baseLUT) = workItems[nextIdx]
                        nextIdx += 1
                        group.addTask {
                            let auto = await AutoExposureAnalyzer.analyzeVideo(
                                url: url,
                                baseLUT: baseLUT,
                                gradeFrame: renderBaseFrame
                            )
                            return (id, auto)
                        }
                    }

                    // Stream live updates to UI in small batches
                    if completedCount % 3 == 0 || completedCount == total {
                        for (id, auto) in results {
                            if let idx = self.clips.firstIndex(where: { $0.id == id }) {
                                self.clips[idx].lightingAdjustments = auto
                            }
                        }
                        results.removeAll(keepingCapacity: true)
                        self.aiBatchProgress = Double(completedCount) / Double(max(1, total))
                        self.aiBatchStatusText = "AI lighting \(completedCount) of \(total)…"
                    }
                }
            }

            // Flush any remaining results
            if !results.isEmpty {
                for (id, auto) in results {
                    if let idx = self.clips.firstIndex(where: { $0.id == id }) {
                        self.clips[idx].lightingAdjustments = auto
                    }
                }
            }

            let wasCancelled = Task.isCancelled
            self.isRunningAIAll = false
            self.aiBatchStatusText = ""
            self.aiBatchTask = nil

            if !wasCancelled {
                self.aiBatchProgress = 1.0
                if let undoManager = self.undoManager {
                    undoManager.registerUndo(withTarget: self) { target in
                        for (id, old) in previousMap {
                            target.updateLighting(old, for: [id], actionName: "AI Auto All Clips", registerUndo: true)
                        }
                    }
                    undoManager.setActionName("AI Auto All Clips")
                }
                self.showInfo("Applied individual AI Auto lighting to \(completedCount) clip\(completedCount == 1 ? "" : "s").")
                Haptics.levelChange()
            } else {
                self.showInfo("AI lighting stopped after \(completedCount) clip\(completedCount == 1 ? "" : "s").")
            }
        }
    }

    func cancelAIBatch() {
        aiBatchTask?.cancel()
        aiBatchTask = nil
    }

    func resetLighting(for ids: Set<VideoClip.ID>) {
        updateLighting(.neutral, for: ids, actionName: "Reset Lighting")
    }

    func selectAdjacentClip(delta: Int) {
        let list = filteredClips
        guard !list.isEmpty else { return }
        guard let current = primarySelectedClip,
              let idx = list.firstIndex(where: { $0.id == current.id }) else {
            selection = [list[0].id]
            return
        }
        let next = (idx + delta + list.count) % list.count
        selection = [list[next].id]
    }

    // MARK: - Inspection

    func reinspectSelected() {
        let ids = selection.isEmpty ? Set(clips.map(\.id)) : selection
        guard !ids.isEmpty else { return }
        Task {
            await inspectClips(ids: ids)
        }
    }

    func inspectClips(ids: Set<VideoClip.ID>) async {
        isInspecting = true
        let tools = toolStatus
        let targets = clips.filter { ids.contains($0.id) }.map { ($0.id, $0.sourceURL) }
        guard !targets.isEmpty else {
            isInspecting = false
            return
        }

        // Index lookup once for O(1) updates
        var indexByID: [VideoClip.ID: Int] = [:]
        for (idx, clip) in clips.enumerated() where ids.contains(clip.id) {
            indexByID[clip.id] = idx
            clips[idx].status = .inspecting
        }

        // Inspect across all CPU cores (8–12 workers on Apple Silicon) with batched UI flushes
        // so 170+ DJI Osmo Pocket 4P clips load D-Log / D-Log 2 in ~1 second!
        let maxConcurrency = min(max(6, ProcessInfo.processInfo.activeProcessorCount), targets.count)
        var pendingBatch: [(VideoClip.ID, DetectionResult)] = []

        await withTaskGroup(of: (VideoClip.ID, DetectionResult).self) { group in
            var nextIndex = 0
            for _ in 0..<maxConcurrency {
                let (id, url) = targets[nextIndex]
                nextIndex += 1
                group.addTask {
                    let result = await ProfileDetector.inspect(url: url, tools: tools)
                    return (id, result)
                }
            }

            while let completed = await group.next() {
                pendingBatch.append(completed)

                if nextIndex < targets.count {
                    let (id, url) = targets[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let result = await ProfileDetector.inspect(url: url, tools: tools)
                        return (id, result)
                    }
                }

                // Flush in batches so SwiftUI updates smoothly without re-diffing on every single clip
                if pendingBatch.count >= 8 || nextIndex == targets.count {
                    for (id, result) in pendingBatch {
                        if let idx = indexByID[id], idx < clips.count, clips[idx].id == id {
                            clips[idx].detection = result
                            if case .inspecting = clips[idx].status {
                                clips[idx].status = .ready
                            }
                        } else if let idx = clips.firstIndex(where: { $0.id == id }) {
                            clips[idx].detection = result
                            if case .inspecting = clips[idx].status {
                                clips[idx].status = .ready
                            }
                        }
                    }
                    pendingBatch.removeAll(keepingCapacity: true)
                }
            }
        }

        if !pendingBatch.isEmpty {
            for (id, result) in pendingBatch {
                if let idx = clips.firstIndex(where: { $0.id == id }) {
                    clips[idx].detection = result
                    if case .inspecting = clips[idx].status {
                        clips[idx].status = .ready
                    }
                }
            }
        }

        isInspecting = false
        updateDockBadge()
    }

    // MARK: - Batch Export Pipeline

    /// Number of currently selected clips that still exist in the queue.
    var selectedClipCount: Int {
        clips.reduce(0) { $0 + (selection.contains($1.id) ? 1 : 0) }
    }

    /// Dynamic Export button label reflecting selection count.
    var exportButtonTitle: String {
        let count = selectedClipCount
        if count > 0 {
            return "Export \(count) Selected"
        }
        return "Export All"
    }

    func startExport(clipIDs: Set<VideoClip.ID>? = nil, forceAll: Bool = false) {
        guard !isExporting else { return }
        let isExplicitSelection = (clipIDs != nil && !(clipIDs?.isEmpty ?? true)) || (!forceAll && selectedClipCount > 0)
        let clipsSnapshot: [VideoClip]
        if let clipIDs, !clipIDs.isEmpty {
            clipsSnapshot = clips.filter { clipIDs.contains($0.id) }
        } else if !forceAll && selectedClipCount > 0 {
            clipsSnapshot = clips.filter { selection.contains($0.id) }
        } else {
            clipsSnapshot = clips
        }
        guard !clipsSnapshot.isEmpty else { return }

        refreshTools()

        guard toolStatus.canConvert, let ffmpegPath = toolStatus.ffmpeg.path else {
            showSetupSheet = true
            showError("Install ffmpeg or choose its path before exporting.")
            return
        }

        if let templateError = FilenameTemplate.validate(template: exportSettings.filenameTemplate) {
            showError(templateError)
            return
        }

        let destinationURL: URL
        if exportSettings.exportMode == .zipArchive {
            let defaultZipName = "PocketLog_Export_\(CopyFormatting.iso8601DateTimeFileToken(Date())).zip"
            guard let zipURL = FinderDialogs.chooseZIPDestination(defaultName: defaultZipName) else { return }
            destinationURL = zipURL
        } else {
            if let existing = outputFolderURL {
                destinationURL = existing
            } else if let chosen = FinderDialogs.chooseFolder(title: "Choose Export Folder", prompt: "Choose Folder") {
                outputFolderURL = chosen
                destinationURL = chosen
            } else {
                return
            }
        }

        showExportSheet = false
        isExporting = true
        overallExportProgress = 0
        bannerMessage = nil
        lastExportSummary = nil

        let settingsSnapshot = exportSettings
        let dLog2Snap = dLog2LUT
        let dLogSnap = dLogLUT

        exportTask = Task { [weak self] in
            guard let self else { return }
            await self.runBatchExport(
                clipsSnapshot: clipsSnapshot,
                destinationURL: destinationURL,
                settings: settingsSnapshot,
                ffmpegPath: ffmpegPath,
                dLog2LUT: dLog2Snap,
                dLogLUT: dLogSnap,
                skipAlreadyExported: !isExplicitSelection
            )
        }
    }

    func cancelExport() {
        exportTask?.cancel()
        exportTask = nil
    }

    private func runBatchExport(
        clipsSnapshot: [VideoClip],
        destinationURL: URL,
        settings: ExportSettings,
        ffmpegPath: String,
        dLog2LUT: CubeLUT?,
        dLogLUT: CubeLUT?,
        skipAlreadyExported: Bool = true
    ) async {
        let fm = FileManager.default
        let batchStart = Date()
        var stagingRoot: URL?
        let workDir: URL

        do {
            if settings.exportMode == .zipArchive {
                let temp = fm.temporaryDirectory.appendingPathComponent("PocketLog-Stage-\(UUID().uuidString)")
                try fm.createDirectory(at: temp, withIntermediateDirectories: true)
                stagingRoot = temp
                workDir = temp
            } else {
                try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)
                workDir = destinationURL
            }
        } catch {
            isExporting = false
            showError("Couldn't prepare destination folder: \(error.localizedDescription)")
            return
        }

        defer {
            if let stagingRoot {
                try? fm.removeItem(at: stagingRoot)
            }
        }

        var reservedPaths = Set<String>()
        var logRecords: [ExportLogRecord] = []
        var exportedCount = 0
        var skippedCount = 0
        var failedCount = 0
        let totalCount = max(1, clipsSnapshot.count)

        for (index, clip) in clipsSnapshot.enumerated() {
            if Task.isCancelled { break }

            let profile = clip.effectiveProfile

            if skipAlreadyExported && clip.isAlreadyExported {
                let gradedLabel = clip.alreadyExportedProfile?.displayName ?? profile.displayName
                let reason = "Already exported (Graded in \(gradedLabel))."
                skippedCount += 1
                setClipStatus(id: clip.id, status: .skipped(reason: reason))
                overallExportProgress = Double(index + 1) / Double(totalCount)
                updateDockBadge()
                continue
            }

            let selectedLUT: CubeLUT?
            switch profile {
            case .dLog2: selectedLUT = dLog2LUT
            case .dLog: selectedLUT = dLogLUT
            case .needsReview:
                if let fallback = settings.fallbackLUTForReview {
                    selectedLUT = fallback == .dLog2 ? dLog2LUT : dLogLUT
                } else {
                    selectedLUT = nil
                }
            }

            let baseReason = clip.detection?.reasons ?? []
            let sourceTags = clip.detection?.technical.colorTagsSummary ?? "Unspecified"
            let outTags = settings.colorTagPolicy == .rec709 ? "bt709 / bt709 / bt709" : sourceTags

            guard let lut = selectedLUT else {
                let reason = profile == .needsReview
                    ? "Clip needs review. Override its profile or choose a fallback LUT in Settings."
                    : "No .cube LUT loaded for \(profile.displayName)."
                skippedCount += 1
                setClipStatus(id: clip.id, status: .skipped(reason: reason))
                logRecords.append(ExportLogRecord(
                    timestampISO8601: CopyFormatting.iso8601Timestamp(),
                    sourcePath: clip.sourceURL.path,
                    outputPath: nil,
                    status: "skipped",
                    detectedProfile: clip.detectedProfile.rawValue,
                    finalProfile: profile.rawValue,
                    manuallyOverridden: clip.isOverridden,
                    confidence: clip.confidenceScore,
                    detectionMethod: clip.effectiveMethod.rawValue,
                    detectionReasons: baseReason,
                    lutPath: nil,
                    lutSHA256: nil,
                    codec: settings.codec.rawValue,
                    audioPolicy: "copy",
                    resolution: clip.detection?.technical.resolutionToken ?? "unknown",
                    frameRate: clip.detection?.technical.frameRate,
                    durationSeconds: clip.detection?.technical.durationSeconds,
                    sourceColorTags: sourceTags,
                    outputColorTags: outTags,
                    sourceSizeBytes: clip.fileSizeBytes,
                    outputSizeBytes: nil,
                    elapsedSeconds: nil,
                    ffmpegCommand: nil,
                    notes: reason
                ))
                overallExportProgress = Double(index + 1) / Double(totalCount)
                updateDockBadge()
                continue
            }

            // Determine target folder (optionally preserving subfolders with strict containment check)
            let targetDir: URL
            if settings.preserveSubfolders, let rel = clip.relativeSubpath, !rel.isEmpty {
                let canonicalWork = workDir.resolvingSymlinksInPath().standardizedFileURL.path
                let candidate = workDir.appendingPathComponent(rel)
                let canonicalCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL.path
                if canonicalCandidate.hasPrefix(canonicalWork + "/") {
                    targetDir = candidate
                    try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                } else {
                    targetDir = workDir
                }
            } else {
                targetDir = workDir
            }

            // Render final post-export filename from template
            let renderCtx = FilenameTemplate.RenderContext(
                originalBaseName: clip.baseName,
                profile: profile,
                lutBaseName: lut.baseName,
                codec: settings.codec,
                recordingDate: clip.recordingDate,
                sequenceNumber: index + 1,
                resolutionToken: clip.detection?.technical.resolutionToken ?? "unknown",
                fpsToken: clip.detection?.technical.fpsToken ?? "0fps"
            )
            let renderedName = FilenameTemplate.render(template: settings.filenameTemplate, context: renderCtx)

            let resolution = FilenameTemplate.resolveDestination(
                directory: targetDir,
                fileName: renderedName,
                sourceURL: clip.sourceURL,
                policy: settings.collisionPolicy,
                reservedPaths: reservedPaths
            )

            let finalOutputURL: URL
            switch resolution {
            case .writeTo(let url):
                finalOutputURL = url
                reservedPaths.insert(url.resolvingSymlinksInPath().standardizedFileURL.path)
            case .skip(let reason):
                skippedCount += 1
                setClipStatus(id: clip.id, status: .skipped(reason: reason))
                logRecords.append(ExportLogRecord(
                    timestampISO8601: CopyFormatting.iso8601Timestamp(),
                    sourcePath: clip.sourceURL.path,
                    outputPath: nil,
                    status: "skipped",
                    detectedProfile: clip.detectedProfile.rawValue,
                    finalProfile: profile.rawValue,
                    manuallyOverridden: clip.isOverridden,
                    confidence: clip.confidenceScore,
                    detectionMethod: clip.effectiveMethod.rawValue,
                    detectionReasons: baseReason,
                    lutPath: lut.url.path,
                    lutSHA256: lut.sha256Hex,
                    lightingSummary: clip.lightingAdjustments.summaryText,
                    codec: settings.codec.rawValue,
                    audioPolicy: "copy",
                    resolution: clip.detection?.technical.resolutionToken ?? "unknown",
                    frameRate: clip.detection?.technical.frameRate,
                    durationSeconds: clip.detection?.technical.durationSeconds,
                    sourceColorTags: sourceTags,
                    outputColorTags: outTags,
                    sourceSizeBytes: clip.fileSizeBytes,
                    outputSizeBytes: nil,
                    elapsedSeconds: nil,
                    ffmpegCommand: nil,
                    notes: reason
                ))
                overallExportProgress = Double(index + 1) / Double(totalCount)
                updateDockBadge()
                continue
            }

            // Bake exposure/lighting adjustments at 32-bit float precision ONLY when non-neutral.
            // On the GPU Metal path, the baked table stays in RAM — zero temp `.cube` file written to disk.
            let adjustments = clip.lightingAdjustments
            let effectiveLUT: CubeLUT = adjustments.isIdentity ? lut : lut.applying(adjustments)
            let effectiveLUTSHA = effectiveLUT.sha256Hex

            // Two-phase atomic rename: convert to temp file first, then rename to final template name after export
            let tempOutputURL = targetDir.appendingPathComponent(".pocketlog_tmp_\(UUID().uuidString).\(settings.codec.fileExtension)")
            var printableCommand = MetalVideoExporter.auditDescription(lutSize: effectiveLUT.size, codec: settings.codec)

            activeExportClipName = clip.fileName
            activeExportSpeed = nil
            activeExportETA = nil
            setClipStatus(id: clip.id, status: .converting(progress: 0, speed: nil, etaSeconds: nil))

            let clipStart = Date()
            do {
                let progressHandler: @Sendable (FFmpegProgressSnapshot) -> Void = { [weak self] snapshot in
                    Task { @MainActor in
                        guard let self else { return }
                        self.activeExportSpeed = snapshot.speed
                        self.activeExportETA = snapshot.etaSeconds
                        self.setClipStatus(
                            id: clip.id,
                            status: .converting(
                                progress: snapshot.progress,
                                speed: snapshot.speed,
                                etaSeconds: snapshot.etaSeconds
                            )
                        )
                        self.overallExportProgress = (Double(index) + snapshot.progress) / Double(totalCount)
                        self.updateDockBadge()
                    }
                }

                var usedMetal = false
                if MetalVideoExporter.shared.isAvailable && clip.sourceURL.pathExtension.lowercased() != "mxf" {
                    do {
                        try await MetalVideoExporter.shared.export(
                            sourceURL: clip.sourceURL,
                            outputURL: tempOutputURL,
                            lut: effectiveLUT,
                            settings: settings,
                            technical: clip.detection?.technical,
                            durationSeconds: clip.detection?.technical.durationSeconds,
                            gradedProfile: profile,
                            onProgress: progressHandler
                        )
                        usedMetal = true
                    } catch MetalExporterError.unsupportedFormat, MetalExporterError.unavailable {
                        usedMetal = false
                    }
                }

                if !usedMetal {
                    try? fm.removeItem(at: tempOutputURL)
                    var tempBakedLUTURL: URL?
                    var lutURLForFFmpeg = lut.url
                    if !adjustments.isIdentity || lut.url.pathExtension.lowercased() == "plut" {
                        let bakedURL = fm.temporaryDirectory.appendingPathComponent("pocketlog_baked_\(UUID().uuidString).cube")
                        try effectiveLUT.writeCube(to: bakedURL)
                        tempBakedLUTURL = bakedURL
                        lutURLForFFmpeg = bakedURL
                    }
                    defer {
                        if let tempBakedLUTURL {
                            try? fm.removeItem(at: tempBakedLUTURL)
                        }
                    }

                    let args = FFmpegRunner.buildArguments(
                        sourceURL: clip.sourceURL,
                        lutURL: lutURLForFFmpeg,
                        outputURL: tempOutputURL,
                        settings: settings,
                        technical: clip.detection?.technical,
                        gradedProfile: profile
                    )
                    printableCommand = FFmpegRunner.formatCommandForLog(executable: ffmpegPath, arguments: args)

                    try await FFmpegRunner.run(
                        executable: ffmpegPath,
                        arguments: args,
                        durationSeconds: clip.detection?.technical.durationSeconds,
                        sourceURL: clip.sourceURL,
                        outputURL: tempOutputURL,
                        onProgress: progressHandler
                    )
                }

                // Atomic post-export rename to templated filename
                if fm.fileExists(atPath: finalOutputURL.path) {
                    try fm.removeItem(at: finalOutputURL)
                }
                try fm.moveItem(at: tempOutputURL, to: finalOutputURL)

                let elapsed = Date().timeIntervalSince(clipStart)
                let sizeBytes = (try? fm.attributesOfItem(atPath: finalOutputURL.path)[.size] as? Int64) ?? 0
                exportedCount += 1
                setClipStatus(id: clip.id, status: .completed(outputURL: finalOutputURL, elapsedSeconds: elapsed, outputBytes: sizeBytes))

                logRecords.append(ExportLogRecord(
                    timestampISO8601: CopyFormatting.iso8601Timestamp(),
                    sourcePath: clip.sourceURL.path,
                    outputPath: settings.exportMode == .zipArchive
                        ? "\(destinationURL.lastPathComponent)::\(finalOutputURL.lastPathComponent)"
                        : finalOutputURL.path,
                    status: "exported",
                    detectedProfile: clip.detectedProfile.rawValue,
                    finalProfile: profile.rawValue,
                    manuallyOverridden: clip.isOverridden,
                    confidence: clip.confidenceScore,
                    detectionMethod: clip.effectiveMethod.rawValue,
                    detectionReasons: baseReason,
                    lutPath: lut.url.path,
                    lutSHA256: effectiveLUTSHA,
                    lightingSummary: adjustments.summaryText,
                    codec: settings.codec.rawValue,
                    audioPolicy: "copy",
                    resolution: clip.detection?.technical.resolutionToken ?? "unknown",
                    frameRate: clip.detection?.technical.frameRate,
                    durationSeconds: clip.detection?.technical.durationSeconds,
                    sourceColorTags: sourceTags,
                    outputColorTags: outTags,
                    sourceSizeBytes: clip.fileSizeBytes,
                    outputSizeBytes: sizeBytes,
                    elapsedSeconds: elapsed,
                    ffmpegCommand: printableCommand,
                    notes: nil
                ))
            } catch {
                try? fm.removeItem(at: tempOutputURL)
                let message = error.localizedDescription
                failedCount += 1
                setClipStatus(id: clip.id, status: .failed(message: message))
                logRecords.append(ExportLogRecord(
                    timestampISO8601: CopyFormatting.iso8601Timestamp(),
                    sourcePath: clip.sourceURL.path,
                    outputPath: nil,
                    status: Task.isCancelled ? "cancelled" : "failed",
                    detectedProfile: clip.detectedProfile.rawValue,
                    finalProfile: profile.rawValue,
                    manuallyOverridden: clip.isOverridden,
                    confidence: clip.confidenceScore,
                    detectionMethod: clip.effectiveMethod.rawValue,
                    detectionReasons: baseReason,
                    lutPath: lut.url.path,
                    lutSHA256: effectiveLUTSHA,
                    lightingSummary: adjustments.summaryText,
                    codec: settings.codec.rawValue,
                    audioPolicy: "copy",
                    resolution: clip.detection?.technical.resolutionToken ?? "unknown",
                    frameRate: clip.detection?.technical.frameRate,
                    durationSeconds: clip.detection?.technical.durationSeconds,
                    sourceColorTags: sourceTags,
                    outputColorTags: outTags,
                    sourceSizeBytes: clip.fileSizeBytes,
                    outputSizeBytes: nil,
                    elapsedSeconds: Date().timeIntervalSince(clipStart),
                    ffmpegCommand: printableCommand,
                    notes: message
                ))
            }

            overallExportProgress = Double(index + 1) / Double(totalCount)
            updateDockBadge()
        }

        // Write CSV / JSON audit logs
        let envelope = BatchExportLog(
            appName: "PocketLog",
            appVersion: "1.0.0",
            generatedAtISO8601: CopyFormatting.iso8601Timestamp(),
            exportMode: settings.exportMode.rawValue,
            destination: destinationURL.path,
            codec: settings.codec.rawValue,
            interpolation: "tetrahedral",
            template: settings.filenameTemplate,
            collisionPolicy: settings.collisionPolicy.rawValue,
            totalClips: clipsSnapshot.count,
            exportedCount: exportedCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            records: logRecords
        )

        var csvURL: URL?
        var jsonURL: URL?
        if settings.writeCSVLog || settings.writeJSONLog {
            do {
                let written = try ExportLogWriter.writeLogs(
                    to: workDir,
                    envelope: envelope,
                    writeCSV: settings.writeCSVLog,
                    writeJSON: settings.writeJSONLog
                )
                csvURL = written.csvURL
                jsonURL = written.jsonURL
            } catch {
                showError("Exports finished, but logs couldn't be written: \(error.localizedDescription)")
            }
        }

        // Package into ZIP archive when in ZIP mode
        if settings.exportMode == .zipArchive && !Task.isCancelled && exportedCount > 0 {
            do {
                activeExportClipName = "Packaging ZIP archive…"
                try ExportLogWriter.createZIPArchive(
                    from: workDir,
                    outputZIPURL: destinationURL,
                    storeUncompressed: settings.zipStoreUncompressed
                )
            } catch {
                isExporting = false
                updateDockBadge()
                showError(error.localizedDescription)
                return
            }
        }

        let elapsed = Date().timeIntervalSince(batchStart)
        isExporting = false
        activeExportClipName = ""
        activeExportSpeed = nil
        activeExportETA = nil
        exportTask = nil
        updateDockBadge()

        let summary = BatchExportSummary(
            destinationURL: destinationURL,
            exportedCount: exportedCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            csvLogURL: csvURL,
            jsonLogURL: jsonURL,
            elapsedSeconds: elapsed
        )
        lastExportSummary = summary

        if Task.isCancelled {
            showInfo("Export cancelled. Exported \(exportedCount) clip\(exportedCount == 1 ? "" : "s") before stopping.")
        } else if failedCount > 0 {
            showError("Finished with \(exportedCount) exported, \(skippedCount) skipped, and \(failedCount) failed.")
        } else {
            showInfo("Exported \(exportedCount) clip\(exportedCount == 1 ? "" : "s") to \(destinationURL.lastPathComponent).")
            Haptics.generic()
        }
    }

    private func setClipStatus(id: VideoClip.ID, status: ClipJobStatus) {
        if let idx = clips.firstIndex(where: { $0.id == id }) {
            clips[idx].status = status
        }
    }

    func updateDockBadge() {
        let needsReview = clips.filter { $0.effectiveProfile == .needsReview }.count
        DockTileController.shared.update(
            pendingReviewCount: needsReview,
            isExporting: isExporting,
            exportProgress: overallExportProgress
        )
    }

    func showInfo(_ message: String) {
        bannerMessage = message
        bannerIsError = false
    }

    func showError(_ message: String) {
        bannerMessage = message
        bannerIsError = true
    }

    // MARK: - Persistence

    private func persistSettings() {
        if let data = try? JSONEncoder().encode(exportSettings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    private func persistToolOverrides() {
        if let data = try? JSONEncoder().encode(toolOverrides) {
            UserDefaults.standard.set(data, forKey: toolsKey)
        }
    }

    private func persistOutputFolder() {
        if let url = outputFolderURL {
            UserDefaults.standard.set(url.path, forKey: outputFolderKey)
        } else {
            UserDefaults.standard.removeObject(forKey: outputFolderKey)
        }
    }

    private func restorePreferences() {
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           var decoded = try? JSONDecoder().decode(ExportSettings.self, from: data) {
            if decoded.filenameTemplate == "{orig}_{profile}_{lut}_conv.{ext}" {
                decoded.filenameTemplate = FilenameTemplate.defaultTemplate
            }
            exportSettings = decoded
        }
        if let data = UserDefaults.standard.data(forKey: toolsKey),
           let decoded = try? JSONDecoder().decode(ToolPathOverrides.self, from: data) {
            toolOverrides = decoded
        }
        if let path = UserDefaults.standard.string(forKey: outputFolderKey) {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) {
                outputFolderURL = url
            }
        }
        if let p2 = UserDefaults.standard.string(forKey: dLog2PathKey) {
            let url = URL(fileURLWithPath: p2)
            if FileManager.default.fileExists(atPath: url.path) {
                dLog2LUT = try? CubeLUT.load(from: url)
            }
        }
        if let p1 = UserDefaults.standard.string(forKey: dLogPathKey) {
            let url = URL(fileURLWithPath: p1)
            if FileManager.default.fileExists(atPath: url.path) {
                dLogLUT = try? CubeLUT.load(from: url)
            }
        }

        // Auto-load bundled official DJI Osmo Pocket 4P LUTs when no custom path is saved
        loadBundledLUTsIfNeeded()
    }

    private func loadBundledLUTsIfNeeded() {
        guard let resourceURL = Bundle.main.resourceURL else { return }
        let lutsDir = resourceURL.appendingPathComponent("LUTs")
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: lutsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        let lutFiles = entries
            .filter {
                let ext = $0.pathExtension.lowercased()
                return ext == "plut" || ext == "cube"
            }
            .sorted { a, b in
                // Prefer encrypted `.plut` packs over plain `.cube` files
                let aPlut = a.pathExtension.lowercased() == "plut"
                let bPlut = b.pathExtension.lowercased() == "plut"
                if aPlut != bPlut { return aPlut }
                return a.lastPathComponent < b.lastPathComponent
            }
        if dLog2LUT == nil,
           let match = lutFiles.first(where: {
               let lower = $0.lastPathComponent.lowercased()
               return lower.contains("d-log2") || lower.contains("dlog2") || lower.contains("d-log 2")
           }) {
            dLog2LUT = try? CubeLUT.load(from: match)
        }
        if dLogLUT == nil,
           let match = lutFiles.first(where: {
               let lower = $0.lastPathComponent.lowercased()
               let isDLog2 = lower.contains("d-log2") || lower.contains("dlog2") || lower.contains("d-log 2")
               return !isDLog2 && (lower.contains("d-log") || lower.contains("dlog"))
           }) {
            dLogLUT = try? CubeLUT.load(from: match)
        }
    }
}
