import Foundation

/// Color profile classification for DJI Osmo Pocket 4P clips.
public enum LogProfile: String, CaseIterable, Identifiable, Codable, Sendable {
    case dLog2 = "dlog2"
    case dLog = "dlog"
    case needsReview = "needs_review"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dLog2: return "D-Log 2"
        case .dLog: return "D-Log"
        case .needsReview: return "Needs Review"
        }
    }

    public var tokenValue: String {
        switch self {
        case .dLog2: return "DLOG2"
        case .dLog: return "DLOG"
        case .needsReview: return "REVIEW"
        }
    }

    public var compactLabel: String {
        switch self {
        case .dLog2: return "D-Log2"
        case .dLog: return "D-Log"
        case .needsReview: return "Review"
        }
    }

    public var symbolName: String {
        switch self {
        case .dLog2: return "camera.filters"
        case .dLog: return "camera.filters"
        case .needsReview: return "exclamationmark.triangle"
        }
    }

    public var expectedLUTFileName: String {
        switch self {
        case .dLog2: return "dlog2_to_rec709.cube"
        case .dLog: return "dlog_to_rec709.cube"
        case .needsReview: return ""
        }
    }
}

/// Primary source of the automatic detection decision.
public enum DetectionMethod: String, Codable, Sendable {
    case exiftoolAndFFprobe = "exiftool+ffprobe"
    case exiftool = "exiftool"
    case ffprobe = "ffprobe"
    case nativeAtoms = "native_atoms"
    case luminanceFallback = "luminance_fallback"
    case manualOverride = "manual_override"

    public var displayName: String {
        switch self {
        case .exiftoolAndFFprobe: return "Metadata (exiftool + ffprobe)"
        case .exiftool: return "Metadata (exiftool)"
        case .ffprobe: return "Metadata (ffprobe)"
        case .nativeAtoms: return "MP4/MOV Atoms"
        case .luminanceFallback: return "Luminance Heuristic"
        case .manualOverride: return "Manual Override"
        }
    }

    public var shortLabel: String {
        switch self {
        case .exiftoolAndFFprobe, .exiftool, .ffprobe: return "Metadata"
        case .nativeAtoms: return "Atoms"
        case .luminanceFallback: return "Heuristic"
        case .manualOverride: return "Manual"
        }
    }
}

/// Qualitative confidence tier for display alongside numeric percentage.
public enum ConfidenceTier: String, Codable, Sendable {
    case high
    case medium
    case low

    public static func from(score: Double) -> ConfidenceTier {
        if score >= 0.80 { return .high }
        if score >= 0.55 { return .medium }
        return .low
    }

    public var displayName: String {
        switch self {
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        }
    }

    public var symbolName: String {
        switch self {
        case .high: return "checkmark.seal.fill"
        case .medium: return "questionmark.diamond.fill"
        case .low: return "exclamationmark.triangle.fill"
        }
    }
}

/// Luminance curve metrics collected when metadata is ambiguous.
public struct LuminanceMetrics: Codable, Sendable, Equatable {
    public let p02: Double
    public let p10: Double
    public let p50: Double
    public let p90: Double
    public let p98: Double
    public let meanSaturation: Double
    public let chromaStdDev: Double
    public let shadowLiftRatio: Double
    public let highlightHeadroom: Double
    public let sampledFrameCount: Int
    public let histogramBins: [Double] // 32 normalized bins for compact preview chart

    public init(
        p02: Double,
        p10: Double,
        p50: Double,
        p90: Double,
        p98: Double,
        meanSaturation: Double,
        chromaStdDev: Double,
        shadowLiftRatio: Double,
        highlightHeadroom: Double,
        sampledFrameCount: Int,
        histogramBins: [Double]
    ) {
        self.p02 = p02
        self.p10 = p10
        self.p50 = p50
        self.p90 = p90
        self.p98 = p98
        self.meanSaturation = meanSaturation
        self.chromaStdDev = chromaStdDev
        self.shadowLiftRatio = shadowLiftRatio
        self.highlightHeadroom = highlightHeadroom
        self.sampledFrameCount = sampledFrameCount
        self.histogramBins = histogramBins
    }

    public var dynamicSpread: Double { max(0, p98 - p02) }
}

/// Technical stream and container metadata inspected from a video file.
public struct VideoTechnicalInfo: Codable, Sendable, Equatable {
    public var width: Int?
    public var height: Int?
    public var frameRate: Double?
    public var durationSeconds: Double?
    public var videoCodec: String?
    public var pixelFormat: String?
    public var bitDepth: Int?
    public var audioCodec: String?
    public var audioChannels: Int?
    public var audioSampleRate: Int?
    public var colorPrimaries: String?
    public var transferCharacteristics: String?
    public var matrixCoefficients: String?
    public var colorRange: String?
    public var cameraMake: String?
    public var cameraModel: String?
    public var creationDate: Date?
    public var rawColorMode: String?
    /// Set when the video was already graded & exported by PocketLog (`"DLOG2"` or `"DLOG"`).
    public var alreadyExportedProfile: String?
    public var atomNames: [String]
    public var evidenceTags: [String: String]

    public init(
        width: Int? = nil,
        height: Int? = nil,
        frameRate: Double? = nil,
        durationSeconds: Double? = nil,
        videoCodec: String? = nil,
        pixelFormat: String? = nil,
        bitDepth: Int? = nil,
        audioCodec: String? = nil,
        audioChannels: Int? = nil,
        audioSampleRate: Int? = nil,
        colorPrimaries: String? = nil,
        transferCharacteristics: String? = nil,
        matrixCoefficients: String? = nil,
        colorRange: String? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        creationDate: Date? = nil,
        rawColorMode: String? = nil,
        alreadyExportedProfile: String? = nil,
        atomNames: [String] = [],
        evidenceTags: [String: String] = [:]
    ) {
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.durationSeconds = durationSeconds
        self.videoCodec = videoCodec
        self.pixelFormat = pixelFormat
        self.bitDepth = bitDepth
        self.audioCodec = audioCodec
        self.audioChannels = audioChannels
        self.audioSampleRate = audioSampleRate
        self.colorPrimaries = colorPrimaries
        self.transferCharacteristics = transferCharacteristics
        self.matrixCoefficients = matrixCoefficients
        self.colorRange = colorRange
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.creationDate = creationDate
        self.rawColorMode = rawColorMode
        self.alreadyExportedProfile = alreadyExportedProfile
        self.atomNames = atomNames
        self.evidenceTags = evidenceTags
    }

    public var resolutionLabel: String {
        guard let w = width, let h = height, w > 0, h > 0 else { return "Unknown" }
        return "\(w)×\(h)"
    }

    public var resolutionToken: String {
        guard let w = width, let h = height, w > 0, h > 0 else { return "unknown" }
        return "\(w)x\(h)"
    }

    public var fpsLabel: String {
        guard let frameRate, frameRate > 0 else { return "—" }
        let formatted = abs(frameRate.rounded() - frameRate) < 0.01
            ? String(format: "%.0f", frameRate)
            : String(format: "%.2f", frameRate)
        return "\(formatted)\u{00A0}fps"
    }

    public var fpsToken: String {
        guard let frameRate, frameRate > 0 else { return "0fps" }
        let formatted = abs(frameRate.rounded() - frameRate) < 0.01
            ? String(format: "%.0f", frameRate)
            : String(format: "%.2f", frameRate)
        return "\(formatted)fps"
    }

    public var colorTagsSummary: String {
        let parts = [colorPrimaries, transferCharacteristics, matrixCoefficients]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "Unspecified" : parts.joined(separator: " / ")
    }
}

/// Complete detection outcome for a single clip.
public struct DetectionResult: Codable, Sendable, Equatable {
    public var profile: LogProfile
    public var confidence: Double // 0.0 ... 1.0
    public var method: DetectionMethod
    public var reasons: [String]
    public var technical: VideoTechnicalInfo
    public var luminance: LuminanceMetrics?
    public var inspectedAt: Date

    public init(
        profile: LogProfile,
        confidence: Double,
        method: DetectionMethod,
        reasons: [String],
        technical: VideoTechnicalInfo,
        luminance: LuminanceMetrics? = nil,
        inspectedAt: Date = Date()
    ) {
        self.profile = profile
        self.confidence = min(1.0, max(0.0, confidence))
        self.method = method
        self.reasons = reasons
        self.technical = technical
        self.luminance = luminance
        self.inspectedAt = inspectedAt
    }

    public var confidenceTier: ConfidenceTier {
        ConfidenceTier.from(score: confidence)
    }

    public var confidencePercentText: String {
        "\(Int((confidence * 100).rounded()))%"
    }
}

/// Conversion status for a clip in the queue.
public enum ClipJobStatus: Equatable, Sendable {
    case pending
    case inspecting
    case ready
    case converting(progress: Double, speed: String?, etaSeconds: Double?)
    case completed(outputURL: URL, elapsedSeconds: Double, outputBytes: Int64)
    case skipped(reason: String)
    case failed(message: String)

    public var isTerminal: Bool {
        switch self {
        case .completed, .skipped, .failed: return true
        default: return false
        }
    }

    public var isConverting: Bool {
        if case .converting = self { return true }
        return false
    }

    public var displayText: String {
        switch self {
        case .pending: return "Queued"
        case .inspecting: return "Inspecting…"
        case .ready: return "Ready"
        case .converting(let progress, _, _):
            return "\(Int((progress * 100).rounded()))%"
        case .completed: return "Exported"
        case .skipped: return "Skipped"
        case .failed: return "Failed"
        }
    }
}

/// Output video codec selection. Defaults to 10-bit ProRes mezzanine codecs.
public enum OutputCodec: String, CaseIterable, Identifiable, Codable, Sendable {
    case proRes422HQ = "prores422hq"
    case proRes422 = "prores422"
    case hevc10Bit = "hevc10"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .proRes422HQ: return "Apple ProRes 422 HQ"
        case .proRes422: return "Apple ProRes 422"
        case .hevc10Bit: return "HEVC 10-bit (VideoToolbox)"
        }
    }

    public var shortName: String {
        switch self {
        case .proRes422HQ: return "ProRes 422 HQ"
        case .proRes422: return "ProRes 422"
        case .hevc10Bit: return "HEVC 10-bit"
        }
    }

    public var tokenValue: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .proRes422HQ, .proRes422: return "mov"
        case .hevc10Bit: return "mp4"
        }
    }

    public var proResProfileIndex: Int? {
        switch self {
        case .proRes422HQ: return 3
        case .proRes422: return 2
        case .hevc10Bit: return nil
        }
    }

    public var isCompressedDeliveryOptIn: Bool {
        self == .hevc10Bit
    }

    public var bitDepthSummary: String {
        switch self {
        case .proRes422HQ: return "Highest editing quality for Final Cut Pro (largest files)"
        case .proRes422: return "Great editing quality with smaller files than HQ"
        case .hevc10Bit: return "Compact sharing format (less flexible for editing)"
        }
    }
}

/// Strategy when the rendered output filename already exists.
public enum CollisionPolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case appendNumber = "append_number"
    case appendTimestamp = "append_timestamp"
    case skip = "skip"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appendNumber: return "Add number suffix (_1, _2)"
        case .appendTimestamp: return "Add timestamp suffix"
        case .skip: return "Skip existing file"
        }
    }
}

/// Export destination mode.
public enum ExportMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case folder = "folder"
    case zipArchive = "zip_archive"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .folder: return "Folder"
        case .zipArchive: return "ZIP Archive"
        }
    }

    public var symbolName: String {
        switch self {
        case .folder: return "folder"
        case .zipArchive: return "doc.zipper"
        }
    }
}

/// Queue sidebar filter.
public enum ClipFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "all"
    case dLog2 = "dlog2"
    case dLog = "dlog"
    case needsReview = "needs_review"
    case edited = "edited"
    case completed = "completed"
    case failed = "failed"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "All Clips"
        case .dLog2: return "D-Log 2"
        case .dLog: return "D-Log"
        case .needsReview: return "Needs Review"
        case .edited: return "Edited"
        case .completed: return "Exported"
        case .failed: return "Failed"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "film.stack"
        case .dLog2: return "camera.filters"
        case .dLog: return "camera.filters"
        case .needsReview: return "exclamationmark.triangle"
        case .edited: return "sparkles"
        case .completed: return "checkmark.circle"
        case .failed: return "xmark.circle"
        }
    }
}

/// Color tag preservation policy for converted output files.
public enum OutputColorTagPolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case rec709 = "rec709"
    case preserveSource = "preserve_source"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rec709: return "Tag output as Rec.709 (recommended after LUT)"
        case .preserveSource: return "Preserve source color tags verbatim"
        }
    }
}

/// Persistent export settings.
public struct ExportSettings: Codable, Sendable, Equatable {
    public var codec: OutputCodec = .proRes422HQ
    public var hevcBitrateMbps: Int = 120
    public var filenameTemplate: String = "{orig}_{profile}.{ext}"
    public var collisionPolicy: CollisionPolicy = .appendNumber
    public var exportMode: ExportMode = .folder
    public var preserveSubfolders: Bool = false
    public var colorTagPolicy: OutputColorTagPolicy = .rec709
    public var writeCSVLog: Bool = true
    public var writeJSONLog: Bool = true
    public var zipStoreUncompressed: Bool = true
    public var fallbackLUTForReview: LogProfile? = nil

    public init() {}
}

/// User-configurable paths for external CLI tools.
public struct ToolPathOverrides: Codable, Sendable, Equatable {
    public var ffmpegPath: String?
    public var ffprobePath: String?
    public var exiftoolPath: String?

    public init(ffmpegPath: String? = nil, ffprobePath: String? = nil, exiftoolPath: String? = nil) {
        self.ffmpegPath = ffmpegPath
        self.ffprobePath = ffprobePath
        self.exiftoolPath = exiftoolPath
    }
}

/// Represents a single queued DJI video clip.
public struct VideoClip: Identifiable, Sendable {
    public let id: UUID
    public let sourceURL: URL
    public let fileSizeBytes: Int64
    public let fileModifiedDate: Date?
    public var detection: DetectionResult?
    public var manualOverride: LogProfile?
    public var lightingAdjustments: LightingAdjustments
    public var status: ClipJobStatus
    public var relativeSubpath: String?

    public init(
        id: UUID = UUID(),
        sourceURL: URL,
        fileSizeBytes: Int64,
        fileModifiedDate: Date? = nil,
        detection: DetectionResult? = nil,
        manualOverride: LogProfile? = nil,
        lightingAdjustments: LightingAdjustments = .neutral,
        status: ClipJobStatus = .pending,
        relativeSubpath: String? = nil
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.fileSizeBytes = fileSizeBytes
        self.fileModifiedDate = fileModifiedDate
        self.detection = detection
        self.manualOverride = manualOverride
        self.lightingAdjustments = lightingAdjustments
        self.status = status
        self.relativeSubpath = relativeSubpath
    }

    public var fileName: String { sourceURL.lastPathComponent }
    public var baseName: String { sourceURL.deletingPathExtension().lastPathComponent }

    public var detectedProfile: LogProfile {
        detection?.profile ?? .needsReview
    }

    /// Final profile applied during LUT mapping (manual override wins).
    public var effectiveProfile: LogProfile {
        manualOverride ?? detectedProfile
    }

    public var isOverridden: Bool {
        manualOverride != nil
    }

    public var hasLightingEdits: Bool {
        !lightingAdjustments.isIdentity
    }

    public var isEdited: Bool {
        isOverridden || hasLightingEdits
    }

    public var effectiveMethod: DetectionMethod {
        if manualOverride != nil { return .manualOverride }
        return detection?.method ?? .nativeAtoms
    }

    public var confidenceScore: Double {
        if manualOverride != nil { return 1.0 }
        return detection?.confidence ?? 0.0
    }

    public var confidenceTier: ConfidenceTier {
        if manualOverride != nil { return .high }
        return ConfidenceTier.from(score: confidenceScore)
    }

    public var recordingDate: Date {
        detection?.technical.creationDate ?? fileModifiedDate ?? Date()
    }

    /// True when the source file itself was previously graded and exported by PocketLog.
    public var isAlreadyExported: Bool {
        detection?.technical.alreadyExportedProfile != nil
    }

    /// Profile used when this file was previously graded & exported (`dLog2` or `dLog`).
    public var alreadyExportedProfile: LogProfile? {
        guard let token = detection?.technical.alreadyExportedProfile?.uppercased() else { return nil }
        if token == "DLOG2" { return .dLog2 }
        if token == "DLOG" { return .dLog }
        return nil
    }

    /// Compact badge text shown for previously graded clips (for example, `"Graded D-Log 2"`).
    public var alreadyExportedBadgeText: String? {
        guard let profile = alreadyExportedProfile else { return nil }
        return "Graded \(profile.displayName)"
    }

    /// True when the clip either finished exporting in this session or was already exported earlier.
    public var isExportedOrCompleted: Bool {
        if case .completed = status { return true }
        return isAlreadyExported
    }
}

/// Record written to the CSV and JSON audit logs after export.
public struct ExportLogRecord: Codable, Sendable, Equatable {
    public let timestampISO8601: String
    public let sourcePath: String
    public let outputPath: String?
    public let status: String
    public let detectedProfile: String
    public let finalProfile: String
    public let manuallyOverridden: Bool
    public let confidence: Double
    public let detectionMethod: String
    public let detectionReasons: [String]
    public let lutPath: String?
    public let lutSHA256: String?
    public let lightingSummary: String?
    public let codec: String
    public let audioPolicy: String
    public let resolution: String
    public let frameRate: Double?
    public let durationSeconds: Double?
    public let sourceColorTags: String
    public let outputColorTags: String
    public let sourceSizeBytes: Int64
    public let outputSizeBytes: Int64?
    public let elapsedSeconds: Double?
    public let ffmpegCommand: String?
    public let notes: String?

    public init(
        timestampISO8601: String,
        sourcePath: String,
        outputPath: String?,
        status: String,
        detectedProfile: String,
        finalProfile: String,
        manuallyOverridden: Bool,
        confidence: Double,
        detectionMethod: String,
        detectionReasons: [String],
        lutPath: String?,
        lutSHA256: String?,
        lightingSummary: String? = nil,
        codec: String,
        audioPolicy: String,
        resolution: String,
        frameRate: Double?,
        durationSeconds: Double?,
        sourceColorTags: String,
        outputColorTags: String,
        sourceSizeBytes: Int64,
        outputSizeBytes: Int64?,
        elapsedSeconds: Double?,
        ffmpegCommand: String?,
        notes: String?
    ) {
        self.timestampISO8601 = timestampISO8601
        self.sourcePath = sourcePath
        self.outputPath = outputPath
        self.status = status
        self.detectedProfile = detectedProfile
        self.finalProfile = finalProfile
        self.manuallyOverridden = manuallyOverridden
        self.confidence = confidence
        self.detectionMethod = detectionMethod
        self.detectionReasons = detectionReasons
        self.lutPath = lutPath
        self.lutSHA256 = lutSHA256
        self.lightingSummary = lightingSummary
        self.codec = codec
        self.audioPolicy = audioPolicy
        self.resolution = resolution
        self.frameRate = frameRate
        self.durationSeconds = durationSeconds
        self.sourceColorTags = sourceColorTags
        self.outputColorTags = outputColorTags
        self.sourceSizeBytes = sourceSizeBytes
        self.outputSizeBytes = outputSizeBytes
        self.elapsedSeconds = elapsedSeconds
        self.ffmpegCommand = ffmpegCommand
        self.notes = notes
    }
}

/// Top-level JSON batch log envelope.
public struct BatchExportLog: Codable, Sendable, Equatable {
    public let appName: String
    public let appVersion: String
    public let generatedAtISO8601: String
    public let exportMode: String
    public let destination: String
    public let codec: String
    public let interpolation: String
    public let template: String
    public let collisionPolicy: String
    public let totalClips: Int
    public let exportedCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let records: [ExportLogRecord]

    public init(
        appName: String,
        appVersion: String,
        generatedAtISO8601: String,
        exportMode: String,
        destination: String,
        codec: String,
        interpolation: String,
        template: String,
        collisionPolicy: String,
        totalClips: Int,
        exportedCount: Int,
        skippedCount: Int,
        failedCount: Int,
        records: [ExportLogRecord]
    ) {
        self.appName = appName
        self.appVersion = appVersion
        self.generatedAtISO8601 = generatedAtISO8601
        self.exportMode = exportMode
        self.destination = destination
        self.codec = codec
        self.interpolation = interpolation
        self.template = template
        self.collisionPolicy = collisionPolicy
        self.totalClips = totalClips
        self.exportedCount = exportedCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.records = records
    }
}
