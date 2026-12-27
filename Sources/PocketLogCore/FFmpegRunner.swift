import Foundation

public struct FFmpegProgressSnapshot: Sendable, Equatable {
    public let progress: Double // 0.0 ... 1.0
    public let speed: String?
    public let fps: Double?
    public let outTimeSeconds: Double
    public let etaSeconds: Double?
}

public enum FFmpegRunnerError: LocalizedError, Sendable {
    case ffmpegMissing
    case sourceMatchesOutput
    case conversionFailed(exitCode: Int32, stderrTail: String)
    case cancelled
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .ffmpegMissing:
            return "ffmpeg wasn't found. Install it or choose its path in Settings."
        case .sourceMatchesOutput:
            return "Output path matches the source clip. PocketLog never overwrites originals."
        case .conversionFailed(let exitCode, let stderrTail):
            let trimmed = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "ffmpeg exited with status \(exitCode)."
            }
            return "ffmpeg exited with status \(exitCode): \(trimmed)"
        case .cancelled:
            return "Conversion cancelled."
        case .launchFailed(let msg):
            return "Couldn't start ffmpeg: \(msg)"
        }
    }
}

/// Builds and executes lossless-workflow ffmpeg commands using tetrahedral `lut3d` interpolation.
public enum FFmpegRunner {
    /// Builds the exact ffmpeg CLI arguments for converting a clip with a `.cube` LUT.
    public static func buildArguments(
        sourceURL: URL,
        lutURL: URL,
        outputURL: URL,
        settings: ExportSettings,
        technical: VideoTechnicalInfo? = nil,
        gradedProfile: LogProfile? = nil
    ) -> [String] {
        let escapedLUT = CopyFormatting.escapeFFmpegFilterPath(lutURL.path)
        var filterParts = ["lut3d=file='\(escapedLUT)':interp=tetrahedral"]

        // Append setparams so ProRes 422 HQ / 422 frame headers and MOV colr/nclc atoms reliably carry tags
        var colorArgs: [String] = []
        switch settings.colorTagPolicy {
        case .rec709:
            filterParts.append("setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv")
            colorArgs += [
                "-color_primaries", "bt709",
                "-color_trc", "bt709",
                "-colorspace", "bt709",
                "-color_range", "tv"
            ]
        case .preserveSource:
            var setparamParts: [String] = []
            if let prim = normalizedColorTag(technical?.colorPrimaries) {
                setparamParts.append("color_primaries=\(prim)")
                colorArgs += ["-color_primaries", prim]
            }
            if let trc = normalizedColorTag(technical?.transferCharacteristics) {
                setparamParts.append("color_trc=\(trc)")
                colorArgs += ["-color_trc", trc]
            }
            if let spc = normalizedColorTag(technical?.matrixCoefficients) {
                setparamParts.append("colorspace=\(spc)")
                colorArgs += ["-colorspace", spc]
            }
            if !setparamParts.isEmpty {
                filterParts.append("setparams=\(setparamParts.joined(separator: ":"))")
            }
        }

        let filter = filterParts.joined(separator: ",")

        var args: [String] = [
            "-hide_banner",
            "-nostdin",
            "-y",
            "-hwaccel", "videotoolbox",
            "-i", sourceURL.path,
            // Capital V ignores embedded `attached_pic` MJPEG cover thumbnails in DJI MP4 files
            "-map", "0:V:0",
            "-map", "0:a?",
            "-map_metadata", "0",
            "-vf", filter
        ]

        // Preserve frame rate & resolution implicitly by NOT scaling or forcing fps unless needed;
        // `-fps_mode passthrough` keeps original frame cadence intact on variable/fractional rates.
        args += ["-fps_mode", "passthrough"]

        // Video codec configuration (hardware VideoToolbox Media Engine for Apple Silicon speed)
        switch settings.codec {
        case .proRes422HQ:
            args += [
                "-c:v", "prores_videotoolbox",
                "-profile:v", "hq",
                "-pix_fmt", "p210le"
            ]
        case .proRes422:
            args += [
                "-c:v", "prores_videotoolbox",
                "-profile:v", "standard",
                "-pix_fmt", "p210le"
            ]
        case .hevc10Bit:
            let bitrate = max(20, min(400, settings.hevcBitrateMbps))
            args += [
                "-c:v", "hevc_videotoolbox",
                "-profile:v", "main10",
                "-tag:v", "hvc1",
                "-pix_fmt", "p010le",
                "-b:v", "\(bitrate)M"
            ]
        }

        // Color metadata tags
        args += colorArgs

        // Always stream-copy audio without re-encoding
        args += ["-c:a", "copy"]

        // Embed PocketLog graded marker so re-imported exports are recognized automatically
        if let gradedProfile, gradedProfile == .dLog2 || gradedProfile == .dLog {
            let token = gradedProfile.tokenValue
            args += [
                "-metadata", "com.pocketlog.gradedProfile=\(token)",
                "-metadata", "description=PocketLog Graded (\(token))",
                "-metadata", "comment=PocketLog Graded (\(token))"
            ]
        }

        // Container optimization + explicit colr/nclc atom write for Final Cut Pro
        args += ["-movflags", "+use_metadata_tags+faststart+write_colr"]

        // Machine-readable progress on stdout
        args += ["-progress", "pipe:1", "-nostats"]

        args.append(outputURL.path)
        return args
    }

    /// Formats a shell-readable command string for the audit log.
    public static func formatCommandForLog(executable: String, arguments: [String]) -> String {
        ([executable] + arguments).map { arg in
            if arg.contains(" ") || arg.contains("'") || arg.contains(":") || arg.contains("\"") {
                return "'\(arg.replacingOccurrences(of: "'", with: "'\\''"))'"
            }
            return arg
        }.joined(separator: " ")
    }

    /// Executes ffmpeg and emits live progress updates while respecting task cancellation.
    public static func run(
        executable: String,
        arguments: [String],
        durationSeconds: Double?,
        sourceURL: URL,
        outputURL: URL,
        onProgress: @escaping @Sendable (FFmpegProgressSnapshot) -> Void
    ) async throws {
        let canonicalSource = sourceURL.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalOutput = outputURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard canonicalSource != canonicalOutput else {
            throw FFmpegRunnerError.sourceMatchesOutput
        }

        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: executable) else {
            throw FFmpegRunnerError.ffmpegMissing
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let collector = StderrCollector()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                collector.append(chunk)
            }
        }

        let progressParser = ProgressLineParser(durationSeconds: durationSeconds, onProgress: onProgress)
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                progressParser.consume(chunk)
            }
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw FFmpegRunnerError.launchFailed(error.localizedDescription)
        }

        let status: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                process.terminationHandler = { proc in
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    let remOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remOut.isEmpty { progressParser.consume(remOut) }
                    let remErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remErr.isEmpty { collector.append(remErr) }
                    continuation.resume(returning: proc.terminationStatus)
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }

        if Task.isCancelled {
            try? fm.removeItem(at: outputURL)
            throw FFmpegRunnerError.cancelled
        }

        if status != 0 {
            try? fm.removeItem(at: outputURL)
            let tail = collector.tail(maxLines: 8)
            throw FFmpegRunnerError.conversionFailed(exitCode: status, stderrTail: tail)
        }

        onProgress(FFmpegProgressSnapshot(
            progress: 1.0,
            speed: nil,
            fps: nil,
            outTimeSeconds: durationSeconds ?? 0,
            etaSeconds: 0
        ))
    }

    private static func normalizedColorTag(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let lower = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if lower.isEmpty || lower == "unknown" || lower == "unspecified" || lower.hasPrefix("code(") {
            return nil
        }
        // Map common AVFoundation / CoreMedia constants to ffmpeg names
        if lower.contains("709") { return "bt709" }
        if lower.contains("2020") && lower.contains("10") { return "bt2020-10" }
        if lower.contains("2020") && lower.contains("12") { return "bt2020-12" }
        if lower.contains("2020") { return lower.contains("nc") ? "bt2020nc" : "bt2020" }
        if lower.contains("2084") || lower.contains("pq") { return "smpte2084" }
        if lower.contains("b67") || lower.contains("hlg") { return "arib-std-b67" }
        return lower
    }
}

private final class StderrCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let maxBytes = 16_384

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
        if data.count > maxBytes {
            data = data.suffix(maxBytes)
        }
    }

    func tail(maxLines: Int) -> String {
        lock.lock()
        defer { lock.unlock() }
        let text = String(data: data, encoding: .utf8) ?? ""
        return text
            .split(whereSeparator: \.isNewline)
            .suffix(maxLines)
            .joined(separator: " ")
    }
}

private final class ProgressLineParser: @unchecked Sendable {
    private let lock = NSLock()
    private let durationSeconds: Double?
    private let onProgress: @Sendable (FFmpegProgressSnapshot) -> Void
    private var buffer = ""
    private var currentOutTime: Double = 0
    private var currentSpeed: String?
    private var currentFPS: Double?

    init(durationSeconds: Double?, onProgress: @escaping @Sendable (FFmpegProgressSnapshot) -> Void) {
        self.durationSeconds = durationSeconds
        self.onProgress = onProgress
    }

    func consume(_ chunk: Data) {
        guard let text = String(data: chunk, encoding: .utf8) else { return }
        var emit: FFmpegProgressSnapshot?

        lock.lock()
        buffer.append(text)
        while let newlineIndex = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<newlineIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(...newlineIndex)

            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = String(parts[0])
            let value = String(parts[1])

            switch key {
            case "out_time_us", "out_time_ms":
                if let micros = Double(value), micros >= 0 {
                    currentOutTime = micros / 1_000_000.0
                }
            case "speed":
                currentSpeed = value == "N/A" ? nil : value
            case "fps":
                currentFPS = Double(value)
            case "progress":
                let fraction: Double
                var eta: Double?
                if value == "end" {
                    fraction = 1.0
                    eta = 0
                } else if let dur = durationSeconds, dur > 0 {
                    fraction = min(0.99, max(0, currentOutTime / dur))
                    if let speedStr = currentSpeed?.replacingOccurrences(of: "x", with: ""),
                       let speedVal = Double(speedStr), speedVal > 0.01 {
                        eta = max(0, (dur - currentOutTime) / speedVal)
                    }
                } else {
                    fraction = 0
                }
                emit = FFmpegProgressSnapshot(
                    progress: fraction,
                    speed: currentSpeed,
                    fps: currentFPS,
                    outTimeSeconds: currentOutTime,
                    etaSeconds: eta
                )
            default:
                break
            }
        }
        lock.unlock()

        if let snapshot = emit {
            onProgress(snapshot)
        }
    }
}
