import Foundation

public struct DiscoveredTool: Sendable, Equatable {
    public let name: String
    public let path: String?
    public let versionLine: String?
    public let isUserOverride: Bool

    public var isAvailable: Bool { path != nil }
}

public struct ToolEnvironmentStatus: Sendable, Equatable {
    public let ffmpeg: DiscoveredTool
    public let ffprobe: DiscoveredTool
    public let exiftool: DiscoveredTool
    public let ditto: DiscoveredTool

    public var canConvert: Bool { ffmpeg.isAvailable }
    public var hasFullMetadataStack: Bool { ffprobe.isAvailable && exiftool.isAvailable }
    public var missingRecommendedNames: [String] {
        var list: [String] = []
        if !ffmpeg.isAvailable { list.append("ffmpeg") }
        if !ffprobe.isAvailable { list.append("ffprobe") }
        if !exiftool.isAvailable { list.append("exiftool") }
        return list
    }

    public var homebrewInstallCommand: String {
        let missing = missingRecommendedNames
        if missing.isEmpty { return "brew install ffmpeg exiftool" }
        var pkgs: [String] = []
        if !ffmpeg.isAvailable || !ffprobe.isAvailable { pkgs.append("ffmpeg") }
        if !exiftool.isAvailable { pkgs.append("exiftool") }
        return "brew install \(pkgs.joined(separator: " "))"
    }
}

/// Discovers required and optional CLI tools across bundled resources, overrides, and standard paths.
public enum ToolLocator {
    private static let searchDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/opt/local/bin",
        "/bin",
        "/Applications/Stremio.app/Contents/MacOS"
    ]

    public static func inspectEnvironment(overrides: ToolPathOverrides = ToolPathOverrides()) -> ToolEnvironmentStatus {
        let ffmpeg = discover(name: "ffmpeg", overridePath: overrides.ffmpegPath, versionArgs: ["-version"])
        let ffprobe = discover(name: "ffprobe", overridePath: overrides.ffprobePath, versionArgs: ["-version"])
        let exiftool = discover(name: "exiftool", overridePath: overrides.exiftoolPath, versionArgs: ["-ver"])
        let ditto = discover(name: "ditto", overridePath: "/usr/bin/ditto", versionArgs: nil)
        return ToolEnvironmentStatus(
            ffmpeg: ffmpeg,
            ffprobe: ffprobe,
            exiftool: exiftool,
            ditto: ditto
        )
    }

    public static func discover(name: String, overridePath: String? = nil, versionArgs: [String]? = nil) -> DiscoveredTool {
        let fm = FileManager.default

        if let overridePath, !overridePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = NSString(string: overridePath).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return DiscoveredTool(
                    name: name,
                    path: expanded,
                    versionLine: versionArgs.flatMap { readFirstOutputLine(executable: expanded, arguments: $0) },
                    isUserOverride: true
                )
            }
        }

        // Check bundled Resources/bin first if running from .app bundle
        if let resourceURL = Bundle.main.resourceURL {
            let bundled = resourceURL.appendingPathComponent("bin/\(name)").path
            if fm.isExecutableFile(atPath: bundled) {
                return DiscoveredTool(
                    name: name,
                    path: bundled,
                    versionLine: versionArgs.flatMap { readFirstOutputLine(executable: bundled, arguments: $0) },
                    isUserOverride: false
                )
            }
        }

        // Check PATH environment variable
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":").map(String.init) {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: candidate) {
                    return DiscoveredTool(
                        name: name,
                        path: candidate,
                        versionLine: versionArgs.flatMap { readFirstOutputLine(executable: candidate, arguments: $0) },
                        isUserOverride: false
                    )
                }
            }
        }

        // Check standard macOS directories (important when launched from Finder)
        for dir in searchDirectories {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate) {
                return DiscoveredTool(
                    name: name,
                    path: candidate,
                    versionLine: versionArgs.flatMap { readFirstOutputLine(executable: candidate, arguments: $0) },
                    isUserOverride: false
                )
            }
        }

        return DiscoveredTool(name: name, path: nil, versionLine: nil, isUserOverride: false)
    }

    private static func readFirstOutputLine(executable: String, arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard let output = String(data: data, encoding: .utf8) else { return nil }
            return output
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first(where: { !$0.isEmpty })
        } catch {
            return nil
        }
    }
}
