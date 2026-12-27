import PocketLogCore
import SwiftUI

/// Inspects and configures external CLI tools (`ffmpeg`, `ffprobe`, `exiftool`).
struct SetupSheetView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var copiedCommand = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Command-Line Tools")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Built-in tools handle video conversion and camera details automatically.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                toolRow(
                    tool: model.toolStatus.ffmpeg,
                    role: "Video conversion",
                    onLocate: {
                        if let url = FinderDialogs.chooseToolExecutable(toolName: "ffmpeg") {
                            model.toolOverrides.ffmpegPath = url.path
                        }
                    },
                    onClear: { model.toolOverrides.ffmpegPath = nil }
                )

                toolRow(
                    tool: model.toolStatus.ffprobe,
                    role: "Video info",
                    onLocate: {
                        if let url = FinderDialogs.chooseToolExecutable(toolName: "ffprobe") {
                            model.toolOverrides.ffprobePath = url.path
                        }
                    },
                    onClear: { model.toolOverrides.ffprobePath = nil }
                )

                toolRow(
                    tool: model.toolStatus.exiftool,
                    role: "Extra camera info",
                    onLocate: {
                        if let url = FinderDialogs.chooseToolExecutable(toolName: "exiftool") {
                            model.toolOverrides.exiftoolPath = url.path
                        }
                    },
                    onClear: { model.toolOverrides.exiftoolPath = nil }
                )

                if !model.toolStatus.missingRecommendedNames.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Install with Homebrew")
                            .font(.system(size: 12, weight: .semibold))
                        HStack {
                            Text(model.toolStatus.homebrewInstallCommand)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color(nsColor: .controlBackgroundColor))
                                )

                            Button(copiedCommand ? "Copied" : "Copy Command") {
                                FinderDialogs.copyToPasteboard(model.toolStatus.homebrewInstallCommand)
                                copiedCommand = true
                            }
                            .controlSize(.regular)
                        }
                        Text("Until exiftool and ffprobe are installed, PocketLog inspects MP4/MOV atoms and AVFoundation streams natively.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 0)

                HStack {
                    Button {
                        model.refreshTools()
                    } label: {
                        Label("Re-scan Paths", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.regular)
                    Spacer()
                }
            }
            .padding(16)
        }
        .frame(width: 580, height: 456)
    }

    private func toolRow(
        tool: DiscoveredTool,
        role: String,
        onLocate: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: tool.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(tool.isAvailable ? .green : .orange)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(tool.name)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    if let version = tool.versionLine {
                        Text(version)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(tool.path ?? role)
                    .font(.system(size: 11, design: tool.path != nil ? .monospaced : .default))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if tool.isUserOverride {
                Button("Reset", action: onClear)
                    .controlSize(.small)
            }
            Button(tool.isAvailable ? "Change…" : "Locate…", action: onLocate)
                .controlSize(.small)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
        )
    }
}
