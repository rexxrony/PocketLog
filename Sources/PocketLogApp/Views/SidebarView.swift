import PocketLogCore
import SwiftUI

/// Collapsible macOS sidebar (Content Layer — flat semantic, zero Liquid Glass).
struct SidebarView: View {
    @Bindable var model: AppModel
    @Bindable var cameraMonitor: CameraVolumeMonitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List(selection: Binding(
            get: { model.selectedFilter },
            set: { newValue in
                if let newValue {
                    withAnimation(DesignTokens.spring(reduceMotion: reduceMotion)) {
                        model.selectedFilter = newValue
                    }
                }
            }
        )) {
            Section {
                HStack(spacing: 10) {
                    AdaptiveAppIconView(size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("PocketLog")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("D-Log Converter")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 2)
                .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                .listRowBackground(Color.clear)
            }

            if !cameraMonitor.connectedVolumes.isEmpty {
                Section("Connected") {
                    ForEach(cameraMonitor.connectedVolumes) { volume in
                        HStack(spacing: 6) {
                            Button {
                                cameraMonitor.pendingPromptVolume = volume
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: volume.isLikelyDJI ? "camera.fill" : "sdcard.fill")
                                        .foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(volume.displayName)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(volume.clipCount) \(volume.clipCount == 1 ? "video" : "videos") ready")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 2)
                            }
                            .buttonStyle(AppleTactileButtonStyle(cornerRadius: 8))
                            .help("Import videos from \(volume.displayName)")

                            Button {
                                cameraMonitor.ejectVolume(volume) { result in
                                    switch result {
                                    case .success(let name):
                                        model.showInfo("Ejected \(name) safely.")
                                    case .failure(let error):
                                        model.showError("Couldn't eject \(volume.displayName): \(error.localizedDescription)")
                                    }
                                }
                            } label: {
                                Image(systemName: "eject.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(AppleTactileButtonStyle(cornerRadius: 6))
                            .help("Safely eject \(volume.displayName)")
                            .accessibilityLabel("Eject \(volume.displayName)")
                        }
                    }
                }
            }

            Section("Library") {
                ForEach([ClipFilter.all, .dLog2, .dLog, .needsReview]) { filter in
                    sidebarRow(for: filter)
                        .tag(filter)
                }
            }

            Section("Status") {
                ForEach([ClipFilter.edited, .completed, .failed]) { filter in
                    sidebarRow(for: filter)
                        .tag(filter)
                }
            }

            if !model.clips.isEmpty {
                Section("Profile Mix") {
                    ProfileMixMiniChart(model: model)
                        .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
                }
            }

            Section("Conversion LUTs") {
                LUTSlotCard(
                    title: "D-Log 2 LUT",
                    expectedName: "dlog2_to_rec709.cube",
                    accentColor: DesignTokens.color(for: LogProfile.dLog2),
                    lut: model.dLog2LUT,
                    errorMessage: model.dLog2LUTError,
                    onChoose: {
                        if let url = FinderDialogs.chooseCubeLUT(title: "Choose D-Log 2 LUT") {
                            model.loadLUT(from: url, for: .dLog2)
                        }
                    },
                    onClear: { model.clearLUT(for: .dLog2) }
                )
                .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))

                LUTSlotCard(
                    title: "D-Log LUT",
                    expectedName: "dlog_to_rec709.cube",
                    accentColor: DesignTokens.color(for: LogProfile.dLog),
                    lut: model.dLogLUT,
                    errorMessage: model.dLogLUTError,
                    onChoose: {
                        if let url = FinderDialogs.chooseCubeLUT(title: "Choose D-Log LUT") {
                            model.loadLUT(from: url, for: .dLog)
                        }
                    },
                    onClear: { model.clearLUT(for: .dLog) }
                )
                .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
            }

            Section("Tools") {
                Button {
                    model.showSetupSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: model.toolStatus.canConvert ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(model.toolStatus.canConvert ? .green : .orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.toolStatus.canConvert ? "Ready" : "Setup Needed")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                            Text(model.toolStatus.missingRecommendedNames.isEmpty
                                 ? "Built-in tools included"
                                 : "Missing required tools")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
                .buttonStyle(AppleTactileButtonStyle(cornerRadius: 8))
                .help("Check built-in tools status")
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(DesignTokens.surfaceInset)
        .navigationSplitViewColumnWidth(min: 220, ideal: 248, max: 300)
    }

    @ViewBuilder
    private func sidebarRow(for filter: ClipFilter) -> some View {
        let count = model.count(for: filter)
        let accent = DesignTokens.color(for: filter)
        HStack(spacing: 8) {
            Image(systemName: filter.symbolName)
                .foregroundStyle(accent)
                .frame(width: 16)
            Text(filter.displayName)
                .font(.system(size: 13))
            Spacer()
            if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(filter == .needsReview ? DesignTokens.amber : DesignTokens.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(filter == .needsReview ? DesignTokens.amber.opacity(0.10) : DesignTokens.subtleBadgeFill)
                        .overlay(
                            Rectangle()
                                .strokeBorder(filter == .needsReview ? DesignTokens.amber.opacity(0.35) : DesignTokens.border, lineWidth: 1)
                        )
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(filter.displayName), \(count) clips")
    }
}

/// Low-noise inline bar chart summarizing queue profiles (highlights only the active filter).
private struct ProfileMixMiniChart: View {
    let model: AppModel

    var body: some View {
        let total = max(1, model.clips.count)
        let d2 = model.count(for: .dLog2)
        let d1 = model.count(for: .dLog)
        let rev = model.count(for: .needsReview)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(model.clips.count)")
                    .font(.system(size: 20, weight: .semibold))
                    .monospacedDigit()
                Text(model.clips.count == 1 ? "clip queued" : "clips queued")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            HStack(spacing: 3) {
                segmentBar(count: d2, total: total, color: DesignTokens.color(for: LogProfile.dLog2), active: model.selectedFilter == .all || model.selectedFilter == .dLog2)
                segmentBar(count: d1, total: total, color: DesignTokens.color(for: LogProfile.dLog), active: model.selectedFilter == .all || model.selectedFilter == .dLog)
                segmentBar(count: rev, total: total, color: DesignTokens.color(for: LogProfile.needsReview), active: model.selectedFilter == .all || model.selectedFilter == .needsReview)
            }
            .frame(height: 5)

            HStack(spacing: 8) {
                legendDot(label: "D-Log 2", value: d2, color: DesignTokens.color(for: LogProfile.dLog2))
                legendDot(label: "D-Log", value: d1, color: DesignTokens.color(for: LogProfile.dLog))
                if rev > 0 {
                    legendDot(label: "Review", value: rev, color: DesignTokens.color(for: LogProfile.needsReview))
                }
            }
        }
        .padding(10)
        .ulCard(fill: DesignTokens.surface, border: DesignTokens.border)
    }

    @ViewBuilder
    private func segmentBar(count: Int, total: Int, color: Color, active: Bool) -> some View {
        if count > 0 {
            Rectangle()
                .fill(active ? color : color.opacity(0.28))
                .frame(maxWidth: .infinity)
                .layoutPriority(Double(count) / Double(total))
        }
    }

    private func legendDot(label: String, value: Int, color: Color) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(value)")
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }
}

/// Compact sidebar LUT slot card (flat Content Layer).
private struct LUTSlotCard: View {
    let title: String
    let expectedName: String
    let accentColor: Color
    let lut: CubeLUT?
    let errorMessage: String?
    let onChoose: () -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: lut != nil ? "cube.fill" : "cube")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(lut != nil ? accentColor : .secondary)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if lut != nil {
                    Button(action: onClear) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(AppleTactileButtonStyle(cornerRadius: 8, showsBackdrop: false))
                    .help("Remove loaded LUT")
                }
            }

            if let lut {
                Text(lut.baseName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.green)
                    Text("Ready")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("No LUT selected")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }

            Button(lut == nil ? "Choose LUT…" : "Replace LUT…", action: onChoose)
                .buttonStyle(UncensoredPillButtonStyle(.secondary, compact: true))
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("Choose a 3D .cube LUT file for \(title)")
        }
        .padding(10)
        .ulCard(
            fill: DesignTokens.surface,
            border: lut != nil ? accentColor.opacity(0.32) : DesignTokens.border
        )
    }
}
