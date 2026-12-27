import PocketLogCore
import SwiftUI

/// Detached floating Liquid Glass capsule hovering over the clip table (Control Layer).
/// Keeps ONLY ONE tinted primary CTA (`Export Batch`).
struct ExportSettingsBar: View {
    @Bindable var model: AppModel
    @Namespace private var glassNamespace

    var body: some View {
        HStack(spacing: 12) {
            if model.isExporting {
                activeExportProgressContent
            } else if model.isRunningAIAll {
                activeAIBatchProgressContent
            } else {
                readyToolbarContent
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .ulCard(fill: DesignTokens.surfaceDeep, border: DesignTokens.borderStrong)
    }

    private var readyToolbarContent: some View {
        Group {
            // Codec pop-up picker
            Picker("Codec", selection: Binding(
                get: { model.exportSettings.codec },
                set: { model.updateCodec($0) }
            )) {
                ForEach(OutputCodec.allCases) { codec in
                    Text(codec.shortName).tag(codec)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 118)
            .help("Choose output video codec (ProRes 422 HQ recommended)")

            Divider().frame(height: 18)

            // Export mode (Folder vs ZIP)
            Picker("Export mode", selection: $model.exportSettings.exportMode) {
                Text("Folder").tag(ExportMode.folder)
                Text("ZIP").tag(ExportMode.zipArchive)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 108)
            .help("Choose Folder export or ZIP archive export")

            Divider().frame(height: 18)

            // Destination picker button
            Button {
                if model.exportSettings.exportMode == .folder {
                    if let folder = FinderDialogs.chooseFolder(title: "Choose Export Folder", prompt: "Choose") {
                        model.outputFolderURL = folder
                    }
                } else {
                    model.showExportSheet = true
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.exportSettings.exportMode == .zipArchive ? "doc.zipper" : "folder")
                    Text(destinationLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.system(size: 12))
                .frame(minWidth: 56, maxWidth: 132, alignment: .leading)
            }
            .buttonStyle(AppleTactileButtonStyle(cornerRadius: 8))
            .help("Choose export destination and renaming options")

            Button {
                model.showExportSheet = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12))
            }
            .buttonStyle(AppleTactileButtonStyle(cornerRadius: 8))
            .help("Configure renaming template, collisions, and logs")

            Spacer(minLength: 4)

            // Signature inverted #f2f1ee pill primary CTA
            Button {
                model.startExport()
            } label: {
                Label(model.exportButtonTitle, systemImage: "square.and.arrow.up")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(UncensoredPillButtonStyle(.primary, compact: false))
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(3)
            .disabled(model.clips.isEmpty || !model.toolStatus.canConvert)
            .help(exportHelpTag)
        }
    }

    private var activeAIBatchProgressContent: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .foregroundStyle(Color.accentColor)
            ProgressView(value: model.aiBatchProgress)
                .progressViewStyle(.linear)
                .frame(minWidth: 160, maxWidth: 300)
            Text(model.aiBatchStatusText)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Stop", role: .cancel) {
                model.cancelAIBatch()
            }
            .controlSize(.small)
        }
    }

    private var activeExportProgressContent: some View {
        HStack(spacing: 12) {
            ProgressView(value: model.overallExportProgress)
                .progressViewStyle(.linear)
                .frame(minWidth: 180, maxWidth: 320)

            VStack(alignment: .leading, spacing: 1) {
                Text(model.activeExportClipName.isEmpty ? "Exporting…" : model.activeExportClipName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(Int((model.overallExportProgress * 100).rounded()))%")
                        .monospacedDigit()
                    if let speed = model.activeExportSpeed {
                        Text("· \(speed)")
                    }
                    if let eta = model.activeExportETA, eta.isFinite, eta > 0 {
                        Text("· \(CopyFormatting.formatDuration(eta)) left")
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button("Cancel", role: .cancel) {
                model.cancelExport()
            }
            .controlSize(.small)
            .keyboardShortcut(".", modifiers: .command)
        }
    }

    private var destinationLabel: String {
        if model.exportSettings.exportMode == .zipArchive {
            return "Choose ZIP…"
        }
        return model.outputFolderURL?.lastPathComponent ?? "Folder…"
    }

    private var exportHelpTag: String {
        if !model.toolStatus.canConvert {
            return "Install ffmpeg or choose its path before exporting"
        }
        if model.clips.isEmpty {
            return "Add video clips to begin"
        }
        let selected = model.selectedClipCount
        if selected > 0 {
            return "Export \(selected) selected \(selected == 1 ? "clip" : "clips") (⌘E). ⌘-Click or press ⇧⌘A to deselect."
        }
        return "Export all \(model.clips.count) queued \(model.clips.count == 1 ? "clip" : "clips") (⌘E)"
    }
}

/// Clean, user-friendly dialog for quality, file naming, and destination.
/// Advanced technical controls stay neatly tucked inside a collapsed disclosure group.
struct ExportOptionsSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Export Options")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            Form {
                Section("Quality") {
                    Picker("Video quality", selection: Binding(
                        get: { model.exportSettings.codec },
                        set: { model.updateCodec($0) }
                    )) {
                        ForEach(OutputCodec.allCases) { codec in
                            Text(codec.displayName).tag(codec)
                        }
                    }

                    Text(model.exportSettings.codec.bitDepthSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    if model.exportSettings.codec.isCompressedDeliveryOptIn {
                        Stepper(
                            "Target bitrate: \(model.exportSettings.hevcBitrateMbps)\u{00A0}Mb/s",
                            value: $model.exportSettings.hevcBitrateMbps,
                            in: 20...400,
                            step: 10
                        )
                        Label(
                            "Smaller compressed file — less flexible for color grading than ProRes 422 HQ.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    } else {
                        Label("Original resolution, frame rate, and audio are kept.", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                    }
                }

                Section("File Names") {
                    TextField("Name template", text: Binding(
                        get: { model.exportSettings.filenameTemplate },
                        set: { model.updateFilenameTemplate($0) }
                    ))
                    .font(.system(size: 12))

                    if let error = FilenameTemplate.validate(template: model.exportSettings.filenameTemplate) {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    } else {
                        LabeledContent("Example") {
                            Text(exampleOutputName)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    Picker("If a file already exists", selection: $model.exportSettings.collisionPolicy) {
                        Text("Add a number (_1, _2)").tag(CollisionPolicy.appendNumber)
                        Text("Add date and time").tag(CollisionPolicy.appendTimestamp)
                        Text("Skip file").tag(CollisionPolicy.skip)
                    }

                    DisclosureGroup("Insert name tags") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(FilenameTemplate.supportedTokens) { info in
                                    Button(info.token) {
                                        model.updateFilenameTemplate(model.exportSettings.filenameTemplate + info.token)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .font(.system(size: 10, design: .monospaced))
                                    .help("\(info.description) (for example, \(info.example))")
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }

                Section("Save To") {
                    Picker("Export as", selection: $model.exportSettings.exportMode) {
                        ForEach(ExportMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)

                    if model.exportSettings.exportMode == .folder {
                        Toggle("Keep original folder layout", isOn: $model.exportSettings.preserveSubfolders)
                    } else {
                        Toggle("Fast archive (recommended for large videos)", isOn: $model.exportSettings.zipStoreUncompressed)
                    }
                }

                Section {
                    DisclosureGroup("Advanced options") {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("Color tags", selection: $model.exportSettings.colorTagPolicy) {
                                Text("Standard Rec.709 (recommended)").tag(OutputColorTagPolicy.rec709)
                                Text("Keep camera tags").tag(OutputColorTagPolicy.preserveSource)
                            }
                            Toggle("Save summary spreadsheet (CSV)", isOn: $model.exportSettings.writeCSVLog)
                            Toggle("Save detailed report (JSON)", isOn: $model.exportSettings.writeJSONLog)
                            Picker("If a clip needs review", selection: $model.exportSettings.fallbackLUTForReview) {
                                Text("Skip clip").tag(LogProfile?.none)
                                Text("Use D-Log 2 LUT").tag(LogProfile?.some(.dLog2))
                                Text("Use D-Log LUT").tag(LogProfile?.some(.dLog))
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.system(size: 12))
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 500, height: 500)
    }

    private var exampleOutputName: String {
        if let sample = model.primarySelectedClip {
            return model.sampleRenderedFilename(for: sample)
        }
        return "CLIP_0042_DLOG2.\(model.exportSettings.codec.fileExtension)"
    }
}
