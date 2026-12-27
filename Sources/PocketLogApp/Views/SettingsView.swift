import PocketLogCore
import SwiftUI

/// Native macOS Settings window (opened with `⌘,`).
struct SettingsView: View {
    @Bindable var model: AppModel
    @Bindable var cameraMonitor: CameraVolumeMonitor

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            outputTab
                .tabItem {
                    Label("Output", systemImage: "film.stack")
                }

            namingTab
                .tabItem {
                    Label("Naming", systemImage: "textformat")
                }

            toolsTab
                .tabItem {
                    Label("Tools", systemImage: "wrench.and.screwdriver")
                }
        }
        .frame(width: 540, height: 390)
    }

    private var generalTab: some View {
        Form {
            Section("Camera Import") {
                Toggle("Show import dialog when a camera connects", isOn: $cameraMonitor.autoPromptOnConnect)
                Button("Check Connected Cameras Now") {
                    cameraMonitor.scanMountedVolumes(promptNew: true)
                }
                .controlSize(.small)
            }
        }
        .formStyle(.grouped)
    }

    private var outputTab: some View {
        Form {
            Picker("Default codec", selection: Binding(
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
                    "HEVC bitrate: \(model.exportSettings.hevcBitrateMbps)\u{00A0}Mb/s",
                    value: $model.exportSettings.hevcBitrateMbps,
                    in: 20...400,
                    step: 10
                )
                Label(
                    "Compressed delivery format reduces editing headroom compared to ProRes 422 HQ.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            }

            Picker("Color tags", selection: $model.exportSettings.colorTagPolicy) {
                ForEach(OutputColorTagPolicy.allCases) { policy in
                    Text(policy.displayName).tag(policy)
                }
            }

            Picker("Default export mode", selection: $model.exportSettings.exportMode) {
                ForEach(ExportMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Toggle("Write CSV log on export", isOn: $model.exportSettings.writeCSVLog)
            Toggle("Write JSON log on export", isOn: $model.exportSettings.writeJSONLog)
            Toggle("Store ProRes files uncompressed in ZIP", isOn: $model.exportSettings.zipStoreUncompressed)
        }
        .formStyle(.grouped)
    }

    private var namingTab: some View {
        Form {
            TextField("Template", text: Binding(
                get: { model.exportSettings.filenameTemplate },
                set: { model.updateFilenameTemplate($0) }
            ))
            .font(.system(size: 12, design: .monospaced))

            if let err = FilenameTemplate.validate(template: model.exportSettings.filenameTemplate) {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            } else {
                LabeledContent("Example") {
                    Text(exampleName)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            Picker("If filename exists", selection: $model.exportSettings.collisionPolicy) {
                ForEach(CollisionPolicy.allCases) { policy in
                    Text(policy.displayName).tag(policy)
                }
            }

            Button("Reset to Default Template") {
                model.updateFilenameTemplate(FilenameTemplate.defaultTemplate)
            }

            Section("Available tokens") {
                ForEach(FilenameTemplate.supportedTokens) { token in
                    HStack {
                        Text(token.token)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(width: 116, alignment: .leading)
                        Text(token.description)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var toolsTab: some View {
        Form {
            LabeledContent("ffmpeg") {
                toolTrailing(name: "ffmpeg", tool: model.toolStatus.ffmpeg) { path in
                    model.toolOverrides.ffmpegPath = path
                }
            }
            LabeledContent("ffprobe") {
                toolTrailing(name: "ffprobe", tool: model.toolStatus.ffprobe) { path in
                    model.toolOverrides.ffprobePath = path
                }
            }
            LabeledContent("exiftool") {
                toolTrailing(name: "exiftool", tool: model.toolStatus.exiftool) { path in
                    model.toolOverrides.exiftoolPath = path
                }
            }
            Section {
                Button("Re-scan Standard Paths") {
                    model.refreshTools()
                }
            }
        }
        .formStyle(.grouped)
    }

    private func toolTrailing(name: String, tool: DiscoveredTool, onPick: @escaping (String?) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(tool.path ?? "Not found")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(tool.isAvailable ? Color.secondary : Color.orange)
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Locate…") {
                if let url = FinderDialogs.chooseToolExecutable(toolName: name) {
                    onPick(url.path)
                }
            }
            .controlSize(.small)
        }
    }

    private var exampleName: String {
        FilenameTemplate.render(
            template: model.exportSettings.filenameTemplate,
            context: FilenameTemplate.RenderContext(
                originalBaseName: "CLIP_0042",
                profile: .dLog2,
                lutBaseName: "dlog2_to_rec709",
                codec: model.exportSettings.codec,
                recordingDate: Date(),
                sequenceNumber: 1,
                resolutionToken: "3840x2160",
                fpsToken: "59.94fps"
            )
        )
    }
}
