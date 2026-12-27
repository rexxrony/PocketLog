import Foundation

public struct BatchExportSummary: Sendable, Equatable {
    public let destinationURL: URL
    public let exportedCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let csvLogURL: URL?
    public let jsonLogURL: URL?
    public let elapsedSeconds: Double

    public init(
        destinationURL: URL,
        exportedCount: Int,
        skippedCount: Int,
        failedCount: Int,
        csvLogURL: URL?,
        jsonLogURL: URL?,
        elapsedSeconds: Double
    ) {
        self.destinationURL = destinationURL
        self.exportedCount = exportedCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.csvLogURL = csvLogURL
        self.jsonLogURL = jsonLogURL
        self.elapsedSeconds = elapsedSeconds
    }
}

public enum ExportCoordinatorError: LocalizedError, Sendable {
    case zipFailed(String)
    case destinationNotWritable(String)

    public var errorDescription: String? {
        switch self {
        case .zipFailed(let detail):
            return "Couldn't create the ZIP archive: \(detail)"
        case .destinationNotWritable(let path):
            return "The destination isn't writable: \(path)"
        }
    }
}

/// Handles CSV/JSON audit log serialization and native macOS ZIP archive creation.
public enum ExportLogWriter {
    public static let csvHeaders = [
        "timestamp_iso8601",
        "status",
        "source_path",
        "output_path",
        "detected_profile",
        "final_profile",
        "manually_overridden",
        "confidence",
        "detection_method",
        "detection_reasons",
        "lut_path",
        "lut_sha256",
        "lighting_adjustments",
        "codec",
        "audio_policy",
        "resolution",
        "frame_rate",
        "duration_seconds",
        "source_color_tags",
        "output_color_tags",
        "source_size_bytes",
        "output_size_bytes",
        "elapsed_seconds",
        "ffmpeg_command",
        "notes"
    ]

    /// Neutralizes spreadsheet formula injection (`=`, `+`, `-`, `@`, tab, CR) on untrusted string cells.
    public static func neutralizeSpreadsheetFormula(_ value: String) -> String {
        guard let first = value.first else { return value }
        if first == "=" || first == "+" || first == "-" || first == "@" || first == "\t" || first == "\r" {
            return "'\(value)"
        }
        return value
    }

    public static func renderCSV(records: [ExportLogRecord]) -> String {
        var lines: [String] = [csvHeaders.joined(separator: ",")]
        for r in records {
        let fields: [String] = [
                r.timestampISO8601,
                r.status,
                neutralizeSpreadsheetFormula(r.sourcePath),
                neutralizeSpreadsheetFormula(r.outputPath ?? ""),
                r.detectedProfile,
                r.finalProfile,
                r.manuallyOverridden ? "true" : "false",
                String(format: "%.3f", r.confidence),
                r.detectionMethod,
                neutralizeSpreadsheetFormula(r.detectionReasons.joined(separator: " | ")),
                neutralizeSpreadsheetFormula(r.lutPath ?? ""),
                r.lutSHA256 ?? "",
                neutralizeSpreadsheetFormula(r.lightingSummary ?? "Neutral"),
                r.codec,
                r.audioPolicy,
                r.resolution,
                r.frameRate.map { String(format: "%.3f", $0) } ?? "",
                r.durationSeconds.map { String(format: "%.3f", $0) } ?? "",
                neutralizeSpreadsheetFormula(r.sourceColorTags),
                neutralizeSpreadsheetFormula(r.outputColorTags),
                String(r.sourceSizeBytes),
                r.outputSizeBytes.map(String.init) ?? "",
                r.elapsedSeconds.map { String(format: "%.2f", $0) } ?? "",
                neutralizeSpreadsheetFormula(r.ffmpegCommand ?? ""),
                neutralizeSpreadsheetFormula(r.notes ?? "")
            ]
            lines.append(fields.map(CopyFormatting.escapeCSV).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func renderJSON(envelope: BatchExportLog) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(envelope)
    }

    public static func writeLogs(
        to directory: URL,
        envelope: BatchExportLog,
        writeCSV: Bool,
        writeJSON: Bool
    ) throws -> (csvURL: URL?, jsonURL: URL?) {
        let stamp = CopyFormatting.iso8601DateTimeFileToken(Date())
        var csvURL: URL?
        var jsonURL: URL?

        if writeCSV {
            let url = directory.appendingPathComponent("pocketlog_report_\(stamp).csv")
            let content = renderCSV(records: envelope.records)
            try content.write(to: url, atomically: true, encoding: .utf8)
            csvURL = url
        }

        if writeJSON {
            let url = directory.appendingPathComponent("pocketlog_report_\(stamp).json")
            let data = try renderJSON(envelope: envelope)
            try data.write(to: url, options: .atomic)
            jsonURL = url
        }

        return (csvURL, jsonURL)
    }

    /// Creates a ZIP archive from a staging directory using macOS built-in `/usr/bin/zip` (supports store mode `-0` for ProRes speed).
    public static func createZIPArchive(
        from stagingDirectory: URL,
        outputZIPURL: URL,
        storeUncompressed: Bool = true
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: outputZIPURL.path) {
            try fm.removeItem(at: outputZIPURL)
        }

        let items = try fm.contentsOfDirectory(atPath: stagingDirectory.path)
            .filter { !$0.hasPrefix(".") }
            .sorted()

        guard !items.isEmpty else {
            throw ExportCoordinatorError.zipFailed("No files were available to archive.")
        }

        let zipExecutable = "/usr/bin/zip"
        if fm.isExecutableFile(atPath: zipExecutable) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: zipExecutable)
            process.currentDirectoryURL = stagingDirectory
            var args = ["-r", "-q"]
            if storeUncompressed { args.append("-0") }
            args.append(outputZIPURL.standardizedFileURL.path)
            // Always terminate option parsing with `--` so filenames starting with `-` can never be
            // interpreted as zip flags (for example, `-TT` command execution).
            args.append("--")
            args.append(contentsOf: items)
            process.arguments = args

            let errPipe = Pipe()
            process.standardError = errPipe
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "zip exit \(process.terminationStatus)"
                throw ExportCoordinatorError.zipFailed(errText)
            }
            return
        }

        // Fallback to macOS `ditto`
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", stagingDirectory.path, outputZIPURL.path]
        let errPipe = Pipe()
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "ditto exit \(process.terminationStatus)"
            throw ExportCoordinatorError.zipFailed(errText)
        }
    }
}

/// Discovers supported video files directly inside dropped/chosen folders (does not recurse into subfolders).
public enum ClipDiscovery {
    public static let supportedExtensions: Set<String> = ["mp4", "mov", "m4v", "mxf"]

    public struct DiscoveredFile: Sendable {
        public let url: URL
        public let fileSizeBytes: Int64
        public let modifiedDate: Date?
        public let relativeSubpath: String?
    }

    public static func collectVideoFiles(from urls: [URL], recursive: Bool = false) -> [DiscoveredFile] {
        let fm = FileManager.default
        var results: [DiscoveredFile] = []
        var seenPaths = Set<String>()

        var enumOptions: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !recursive {
            enumOptions.insert(.skipsSubdirectoryDescendants)
        }

        for inputURL in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: inputURL.path, isDirectory: &isDir) else { continue }

            if isDir.boolValue {
                let basePath = inputURL.resolvingSymlinksInPath().standardizedFileURL.path
                guard let enumerator = fm.enumerator(
                    at: inputURL,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                    options: enumOptions
                ) else { continue }

                var countForRoot = 0
                for case let fileURL as URL in enumerator {
                    if countForRoot >= 2000 { break }
                    let name = fileURL.lastPathComponent
                    if name.hasPrefix("._") { continue }
                    let ext = fileURL.pathExtension.lowercased()
                    guard supportedExtensions.contains(ext) else { continue }
                    let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
                    // Never follow symlinks inside dropped/camera folders (prevents out-of-volume reads)
                    guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
                    let canonical = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                    guard canonical.hasPrefix(basePath + "/") else { continue }
                    guard seenPaths.insert(canonical).inserted else { continue }

                    let fullParent = fileURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
                    var rel: String?
                    if fullParent.hasPrefix(basePath) {
                        let suffix = String(fullParent.dropFirst(basePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        rel = suffix.isEmpty ? nil : suffix
                    }

                    countForRoot += 1
                    results.append(DiscoveredFile(
                        url: fileURL,
                        fileSizeBytes: Int64(values?.fileSize ?? 0),
                        modifiedDate: values?.contentModificationDate,
                        relativeSubpath: rel
                    ))
                }
            } else {
                let name = inputURL.lastPathComponent
                if name.hasPrefix("._") { continue }
                let ext = inputURL.pathExtension.lowercased()
                guard supportedExtensions.contains(ext) else { continue }
                let canonical = inputURL.resolvingSymlinksInPath().standardizedFileURL.path
                guard seenPaths.insert(canonical).inserted else { continue }
                let values = try? inputURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                results.append(DiscoveredFile(
                    url: inputURL,
                    fileSizeBytes: Int64(values?.fileSize ?? 0),
                    modifiedDate: values?.contentModificationDate,
                    relativeSubpath: nil
                ))
            }
        }

        return results.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
    }
}
