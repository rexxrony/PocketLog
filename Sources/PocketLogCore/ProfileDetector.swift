import AVFoundation
import Foundation

/// Multi-stage classifier for DJI Osmo Pocket 4P D-Log vs. D-Log 2 video clips.
/// Priority order: exiftool + ffprobe metadata -> native MP4/MOV atoms -> luminance curve fallback.
public enum ProfileDetector {
    /// Inspects a video clip on disk using fast-path container atoms + ffprobe first,
    /// spawning Perl exiftool or frame-luminance fallback ONLY when metadata is ambiguous.
    /// Makes batch-loading 170+ DJI Osmo Pocket 4P clips ~10–15× faster.
    public static func inspect(url: URL, tools: ToolEnvironmentStatus) async -> DetectionResult {
        var technical = VideoTechnicalInfo()
        var usedExiftool = false
        var usedFFprobe = false

        // 1. Native MP4/MOV atom inspection (~1 ms, zero subprocesses)
        let atomReport = AtomInspector.inspect(url: url)
        technical.atomNames = atomReport.atomNames
        if let primaries = atomReport.colorPrimariesName {
            technical.colorPrimaries = primaries
        }
        if let transfer = atomReport.transferCharacteristicsName {
            technical.transferCharacteristics = transfer
        }
        if let matrix = atomReport.matrixCoefficientsName {
            technical.matrixCoefficients = matrix
        }
        if let full = atomReport.isFullRange {
            technical.colorRange = full ? "pc" : "tv"
        }
        if !atomReport.djiAtomsFound.isEmpty {
            technical.evidenceTags["DJIAtoms"] = atomReport.djiAtomsFound.joined(separator: ",")
        }
        if !atomReport.rawStrings.isEmpty {
            technical.evidenceTags["AtomStrings"] = atomReport.rawStrings.prefix(8).joined(separator: " | ")
        }

        // 2. Fast C `ffprobe` pass (~35 ms) — use canonical path and explicit `-i`
        if let ffprobePath = tools.ffprobe.path {
            if let probeJSON = runSubprocessJSON(executable: ffprobePath, arguments: [
                "-v", "quiet",
                "-print_format", "json",
                "-show_format",
                "-show_streams",
                "-i", url.standardizedFileURL.path
            ]) {
                usedFFprobe = true
                enrichFromFFprobe(json: probeJSON, technical: &technical)
            }
        }

        // Only query AVFoundation if ffprobe didn't supply core stream specs
        if technical.width == nil || technical.height == nil || technical.frameRate == nil || technical.durationSeconds == nil {
            await enrichFromAVFoundation(url: url, technical: &technical)
        }

        let fastMethod: DetectionMethod = usedFFprobe ? .ffprobe : .nativeAtoms
        var result = classify(
            technical: technical,
            atomReport: atomReport,
            fileName: url.lastPathComponent,
            primaryMethod: fastMethod,
            luminance: nil
        )

        // 3. Only spawn Perl `exiftool` (~200 ms) when atoms + ffprobe did NOT cleanly determine D-Log vs D-Log 2
        if (result.profile == .needsReview || result.confidence < 0.72), let exiftoolPath = tools.exiftool.path {
            if let exifJSON = runSubprocessJSONArray(executable: exiftoolPath, arguments: [
                "-j", "-n", "-G1", "-s",
                "-ColorMode*",
                "-ColorProfile*",
                "-ColorSpace*",
                "-ColorPrimaries*",
                "-TransferCharacteristics*",
                "-MatrixCoefficients*",
                "-Gamma*",
                "-Make*",
                "-Model*",
                "-CreateDate*",
                "-MediaCreateDate*",
                "-DJI*",
                "-XMP*",
                "-UserData*",
                "-CompressorName*",
                "-BitDepth*",
                "--",
                url.standardizedFileURL.path
            ], sanitizePerlEnvironment: true), let first = exifJSON.first {
                usedExiftool = true
                enrichFromExiftool(dict: first, technical: &technical)
            }

            let fullMethod: DetectionMethod = usedFFprobe ? .exiftoolAndFFprobe : .exiftool
            if usedExiftool {
                result = classify(
                    technical: technical,
                    atomReport: atomReport,
                    fileName: url.lastPathComponent,
                    primaryMethod: fullMethod,
                    luminance: nil
                )
            }
        }

        let reasons = result.reasons

        // 4. Lightweight luminance/curve fallback ONLY when all metadata is still ambiguous
        if result.profile == .needsReview || result.confidence < 0.72 {
            if let metrics = await LuminanceAnalyzer.analyze(url: url, maxSamples: 3) {
                result = classify(
                    technical: technical,
                    atomReport: atomReport,
                    fileName: url.lastPathComponent,
                    primaryMethod: usedExiftool ? (usedFFprobe ? .exiftoolAndFFprobe : .exiftool) : fastMethod,
                    luminance: metrics
                )
            } else {
                result.reasons = reasons + ["Frame-luminance fallback couldn't decode sample frames."]
            }
        }

        return result
    }

    /// Detects whether a clip was already graded and exported by PocketLog, either via explicit
    /// embedded metadata (`com.pocketlog.gradedProfile` / `PocketLog Graded (...)`) or legacy
    /// PocketLog filename suffixes (`_DLOG2` / `_DLOG`) when no raw camera log tag is present.
    public static func detectAlreadyExportedProfile(
        technical: VideoTechnicalInfo,
        atomReport: AtomInspectionReport,
        fileName: String
    ) -> String? {
        if let existing = technical.alreadyExportedProfile?.uppercased(),
           existing == "DLOG2" || existing == "DLOG" {
            return existing
        }

        func matchTagValue(_ value: String) -> String? {
            let upper = value.uppercased()
            if upper == "DLOG2" { return "DLOG2" }
            if upper == "DLOG" { return "DLOG" }
            if upper.contains("POCKETLOG GRADED (DLOG2)") || upper.contains("POCKETLOG GRADED (D-LOG 2)") {
                return "DLOG2"
            }
            if upper.contains("POCKETLOG GRADED (DLOG)") || upper.contains("POCKETLOG GRADED (D-LOG)") {
                return "DLOG"
            }
            return nil
        }

        for (key, value) in technical.evidenceTags {
            let lk = key.lowercased()
            if lk.contains("pocketlog.gradedprofile") {
                if let matched = matchTagValue(value) { return matched }
            }
            if let matched = matchTagValue(value) {
                return matched
            }
        }
        for raw in atomReport.rawStrings {
            if let matched = matchTagValue(raw) {
                return matched
            }
        }

        // Legacy fallback for exports created before metadata tagging was added
        // (older PocketLog ProRes `.mov` exports copied DJI's `rawColorMode` via `-map_metadata 0`).
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        let isLegacyProResExport = (technical.videoCodec?.lowercased() == "prores") && (ext == "mov")
        if (technical.rawColorMode == nil || isLegacyProResExport) && !fileName.isEmpty {
            let base = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent.uppercased()
            // Match trailing `_DLOG2` / `_DLOG` with optional numeric collision suffixes (`_1`, `_2`, etc.)
            var trimmed = base
            while let underscoreIdx = trimmed.lastIndex(of: "_") {
                let suffix = trimmed[trimmed.index(after: underscoreIdx)...]
                guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) else { break }
                trimmed = String(trimmed[..<underscoreIdx])
            }
            if trimmed.hasSuffix("_DLOG2") { return "DLOG2" }
            if trimmed.hasSuffix("_DLOG") { return "DLOG" }
        }
        return nil
    }

    /// Pure deterministic rule engine (unit-testable with zero disk/subprocess IO).
    public static func classify(
        technical: VideoTechnicalInfo,
        atomReport: AtomInspectionReport,
        fileName: String = "",
        primaryMethod: DetectionMethod = .nativeAtoms,
        luminance: LuminanceMetrics? = nil
    ) -> DetectionResult {
        if let exportedToken = detectAlreadyExportedProfile(
            technical: technical,
            atomReport: atomReport,
            fileName: fileName
        ) {
            var updatedTech = technical
            updatedTech.alreadyExportedProfile = exportedToken
            let profile: LogProfile = exportedToken == "DLOG2" ? .dLog2 : .dLog
            return DetectionResult(
                profile: profile,
                confidence: 0.99,
                method: primaryMethod,
                reasons: ["Already graded and exported in \(profile.displayName) by PocketLog."],
                technical: updatedTech,
                luminance: luminance
            )
        }

        var dlog2Score = 0.0
        var dlogScore = 0.0
        var reasons: [String] = []

        func scanText(_ text: String, label: String, weight: Double) {
            let normalized = text
                .lowercased()
                .replacingOccurrences(of: "_", with: "-")
                .replacingOccurrences(of: "  ", with: " ")

            // Check D-Log 2 patterns first so "d-log 2" doesn't also increment "d-log"
            let isDLog2 = normalized.contains("d-log 2")
                || normalized.contains("d-log2")
                || normalized.contains("dlog2")
                || normalized.contains("dlog 2")
                || normalized.contains("d-log-2")
                || normalized.contains("dlog-2")

            let isDLogM = normalized.contains("d-log m")
                || normalized.contains("d-logm")
                || normalized.contains("dlogm")

            if isDLog2 {
                dlog2Score += weight
                reasons.append("\(label) matched D-Log 2 (\"\(text.prefix(60))\").")
            } else if !isDLogM && (normalized.contains("d-log") || normalized.contains("dlog")) {
                dlogScore += weight
                reasons.append("\(label) matched D-Log (\"\(text.prefix(60))\").")
            } else if isDLogM {
                // D-Log M is distinct from D-Log / D-Log 2 — flag gently for review
                reasons.append("\(label) reports D-Log M; verify LUT before converting.")
            }
        }

        // 1. Explicit color mode / maker note tags (strongest signal)
        if let rawColorMode = technical.rawColorMode, !rawColorMode.isEmpty {
            scanText(rawColorMode, label: "ColorMode tag", weight: 0.92)
        }

        for (key, value) in technical.evidenceTags.sorted(by: { $0.key < $1.key }) {
            let lowerKey = key.lowercased()
            if lowerKey.contains("colormode") || lowerKey.contains("colorprofile") || lowerKey.contains("dji") || lowerKey.contains("xmp") || lowerKey.contains("gamma") || lowerKey.contains("userdata") || lowerKey.contains("comment") || lowerKey.contains("description") || lowerKey.contains("atomstrings") {
                scanText(value, label: key, weight: lowerKey == "atomstrings" ? 0.72 : 0.85)
            }
        }

        for raw in atomReport.rawStrings {
            scanText(raw, label: "Container atom", weight: 0.72)
        }

        // 2. Color primaries & transfer characteristics (secondary signal)
        let primaries = (technical.colorPrimaries ?? atomReport.colorPrimariesName ?? "").lowercased()
        let transfer = (technical.transferCharacteristics ?? atomReport.transferCharacteristicsName ?? "").lowercased()
        let matrix = (technical.matrixCoefficients ?? atomReport.matrixCoefficientsName ?? "").lowercased()

        if primaries.contains("bt2020") && (transfer.contains("bt2020") || transfer.contains("bt709") || transfer.contains("smpte2084")) {
            dlog2Score += 0.28
            reasons.append("Color tags signal wide-gamut BT.2020 (\(primaries) / \(transfer)).")
        } else if primaries.contains("bt709") && transfer.contains("bt709") {
            // Standard DJI Pocket D-Log 1 often carries BT.709/BT.709 container tags
            dlogScore += 0.18
            reasons.append("Container tags signal BT.709 (\(primaries) / \(transfer)).")
        } else if !primaries.isEmpty || !transfer.isEmpty {
            reasons.append("Color tags: \(primaries.isEmpty ? "—" : primaries) / \(transfer.isEmpty ? "—" : transfer) / \(matrix.isEmpty ? "—" : matrix).")
        }

        if let bitDepth = technical.bitDepth, bitDepth >= 10 {
            reasons.append("Source is 10-bit (\(bitDepth)-bit video stream).")
        }

        // 3. Soft filename hint (very weak, never overrides strong metadata)
        if !fileName.isEmpty {
            scanText(fileName, label: "Filename hint", weight: 0.24)
        }

        // Evaluate metadata-only decision first
        let clamped2 = min(1.0, dlog2Score)
        let clamped1 = min(1.0, dlogScore)

        if clamped2 >= 0.72 && clamped1 < 0.45 {
            return DetectionResult(
                profile: .dLog2,
                confidence: min(0.99, max(0.75, clamped2)),
                method: primaryMethod,
                reasons: deduplicated(reasons),
                technical: technical,
                luminance: luminance
            )
        }

        if clamped1 >= 0.72 && clamped2 < 0.45 {
            return DetectionResult(
                profile: .dLog,
                confidence: min(0.99, max(0.75, clamped1)),
                method: primaryMethod,
                reasons: deduplicated(reasons),
                technical: technical,
                luminance: luminance
            )
        }

        // Conflicting strong signals -> Needs Review
        if clamped1 >= 0.50 && clamped2 >= 0.50 {
            reasons.append("Conflicting D-Log and D-Log 2 metadata detected; review before exporting.")
            return DetectionResult(
                profile: .needsReview,
                confidence: 0.35,
                method: primaryMethod,
                reasons: deduplicated(reasons),
                technical: technical,
                luminance: luminance
            )
        }

        // 4. Lightweight frame-luminance/curve fallback heuristic (only invoked when metadata is ambiguous)
        if let metrics = luminance {
            let spread = metrics.dynamicSpread
            let isFlatLog = metrics.meanSaturation < 0.28 && metrics.p02 >= 0.05 && metrics.p98 <= 0.94

            if isFlatLog {
                // D-Log 2 typically exhibits slightly higher shadow lift + wider flat mid-range compression
                if metrics.shadowLiftRatio >= 0.19 && metrics.highlightHeadroom >= 0.09 && spread <= 0.72 {
                    reasons.append(
                        String(
                            format: "Luminance heuristic: flat curve with raised shadows (P02=%.2f, P50=%.2f, P98=%.2f, sat=%.2f) suggests D-Log 2.",
                            metrics.p02, metrics.p50, metrics.p98, metrics.meanSaturation
                        )
                    )
                    let conf = min(0.68, 0.52 + (0.28 - metrics.meanSaturation) * 0.5)
                    return DetectionResult(
                        profile: .dLog2,
                        confidence: max(0.50, conf),
                        method: .luminanceFallback,
                        reasons: deduplicated(reasons),
                        technical: technical,
                        luminance: metrics
                    )
                } else {
                    reasons.append(
                        String(
                            format: "Luminance heuristic: log-like curve (P02=%.2f, P50=%.2f, P98=%.2f, sat=%.2f) suggests D-Log.",
                            metrics.p02, metrics.p50, metrics.p98, metrics.meanSaturation
                        )
                    )
                    let conf = min(0.64, 0.48 + (0.28 - metrics.meanSaturation) * 0.4)
                    return DetectionResult(
                        profile: .dLog,
                        confidence: max(0.46, conf),
                        method: .luminanceFallback,
                        reasons: deduplicated(reasons),
                        technical: technical,
                        luminance: metrics
                    )
                }
            } else {
                reasons.append(
                    String(
                        format: "Luminance heuristic inconclusive: contrast/saturation appears non-flat (P02=%.2f, P98=%.2f, sat=%.2f).",
                        metrics.p02, metrics.p98, metrics.meanSaturation
                    )
                )
            }
        }

        if reasons.isEmpty {
            reasons.append("No D-Log or D-Log 2 maker note or transfer tag found.")
        }

        let maxPartial = max(clamped1, clamped2)
        return DetectionResult(
            profile: .needsReview,
            confidence: maxPartial > 0 ? min(0.50, maxPartial) : 0.20,
            method: luminance != nil ? .luminanceFallback : primaryMethod,
            reasons: deduplicated(reasons),
            technical: technical,
            luminance: luminance
        )
    }

    // MARK: - Metadata Enrichment Helpers

    private static func enrichFromAVFoundation(url: URL, technical: inout VideoTechnicalInfo) async {
        let asset = AVURLAsset(url: url)

        if let duration = try? await asset.load(.duration) {
            let secs = CMTimeGetSeconds(duration)
            if secs.isFinite && secs > 0 {
                technical.durationSeconds = secs
            }
        }

        if let creationItem = try? await asset.load(.creationDate),
           let dateValue = try? await creationItem.load(.dateValue) {
            technical.creationDate = dateValue
        }

        if let videoTracks = try? await asset.loadTracks(withMediaType: .video), let track = videoTracks.first {
            if let size = try? await track.load(.naturalSize),
               let transform = try? await track.load(.preferredTransform) {
                let transformed = size.applying(transform)
                technical.width = Int(abs(transformed.width).rounded())
                technical.height = Int(abs(transformed.height).rounded())
            }
            if let fps = try? await track.load(.nominalFrameRate), fps > 0 {
                technical.frameRate = Double(fps)
            }
            if let descriptions = try? await track.load(.formatDescriptions), let desc = descriptions.first {
                let subType = CMFormatDescriptionGetMediaSubType(desc)
                technical.videoCodec = fourCCString(subType)
                if let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
                    if let prim = ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String {
                        technical.colorPrimaries = technical.colorPrimaries ?? prim
                    }
                    if let trc = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String {
                        technical.transferCharacteristics = technical.transferCharacteristics ?? trc
                    }
                    if let mtx = ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String {
                        technical.matrixCoefficients = technical.matrixCoefficients ?? mtx
                    }
                    if let depth = ext[kCMFormatDescriptionExtension_Depth as String] as? Int {
                        technical.bitDepth = depth >= 30 ? 10 : (depth >= 24 ? 8 : technical.bitDepth)
                    }
                }
            }
        }

        if let audioTracks = try? await asset.loadTracks(withMediaType: .audio), let aTrack = audioTracks.first {
            if let descriptions = try? await aTrack.load(.formatDescriptions), let desc = descriptions.first {
                let subType = CMFormatDescriptionGetMediaSubType(desc)
                technical.audioCodec = fourCCString(subType)
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                    technical.audioChannels = Int(asbd.mChannelsPerFrame)
                    technical.audioSampleRate = Int(asbd.mSampleRate.rounded())
                }
            }
        }

        if let metadataItems = try? await asset.load(.commonMetadata) {
            for item in metadataItems {
                let keyString = item.commonKey?.rawValue ?? item.identifier?.rawValue ?? ""
                if let val = try? await item.load(.stringValue), !val.isEmpty {
                    let lowerKey = keyString.lowercased()
                    if lowerKey.contains("make") {
                        technical.cameraMake = technical.cameraMake ?? val
                    } else if lowerKey.contains("model") {
                        technical.cameraModel = technical.cameraModel ?? val
                    } else if lowerKey.contains("description") || lowerKey.contains("title") || lowerKey.contains("comment") {
                        technical.evidenceTags["QT:\(keyString)"] = val
                    }
                }
            }
        }
    }

    internal static func enrichFromFFprobe(json: [String: Any], technical: inout VideoTechnicalInfo) {
        if let streams = json["streams"] as? [[String: Any]] {
            // Select the REAL primary video stream — NEVER an embedded `attached_pic` MJPEG cover thumbnail!
            let stillImageCodecs: Set<String> = ["mjpeg", "png", "bmp", "webp", "tiff", "gif"]
            let videoCandidates = streams.filter { stream in
                guard (stream["codec_type"] as? String) == "video" else { return false }
                if let disp = stream["disposition"] as? [String: Any],
                   let attached = disp["attached_pic"] as? Int, attached == 1 {
                    return false
                }
                let codec = (stream["codec_name"] as? String ?? "").lowercased()
                if stillImageCodecs.contains(codec) {
                    return false
                }
                return true
            }

            // Pick the highest-resolution real video stream (preferring non-proxy / main stream)
            let primaryVideo = videoCandidates.max { a, b in
                let areaA = (a["width"] as? Int ?? 0) * (a["height"] as? Int ?? 0)
                let areaB = (b["width"] as? Int ?? 0) * (b["height"] as? Int ?? 0)
                return areaA < areaB
            }

            if let stream = primaryVideo {
                var w = stream["width"] as? Int
                var h = stream["height"] as? Int

                // Honor 90°/270° rotation metadata for vertical Osmo Pocket 4P clips
                if let sideData = stream["side_data_list"] as? [[String: Any]] {
                    for entry in sideData {
                        if let rot = entry["rotation"] as? Int, abs(rot) == 90 || abs(rot) == 270 {
                            swap(&w, &h)
                            break
                        }
                    }
                } else if let tags = stream["tags"] as? [String: Any],
                          let rotateStr = tags["rotate"] as? String,
                          let rot = Int(rotateStr), abs(rot) == 90 || abs(rot) == 270 {
                    swap(&w, &h)
                }

                if let w { technical.width = w }
                if let h { technical.height = h }
                if let codec = stream["codec_name"] as? String { technical.videoCodec = codec }
                if let pixFmt = stream["pix_fmt"] as? String {
                    technical.pixelFormat = pixFmt
                    if pixFmt.contains("12") { technical.bitDepth = 12 }
                    else if pixFmt.contains("10") { technical.bitDepth = 10 }
                    else { technical.bitDepth = 8 }
                }

                // Prefer exact `avg_frame_rate` first, then `r_frame_rate`, rejecting bogus timebase rates (> 1000 fps)
                let avgFPS = (stream["avg_frame_rate"] as? String).flatMap(parseRational)
                let rawFPS = (stream["r_frame_rate"] as? String).flatMap(parseRational)
                if let fps = avgFPS, fps > 0, fps <= 1000 {
                    technical.frameRate = fps
                } else if let fps = rawFPS, fps > 0, fps <= 1000 {
                    technical.frameRate = fps
                }

                if let durStr = stream["duration"] as? String, let dur = Double(durStr), dur > 0 {
                    technical.durationSeconds = dur
                }

                if let prim = stream["color_primaries"] as? String, prim != "unknown" {
                    technical.colorPrimaries = prim
                }
                if let trc = stream["color_transfer"] as? String, trc != "unknown" {
                    technical.transferCharacteristics = trc
                }
                if let spc = stream["color_space"] as? String, spc != "unknown" {
                    technical.matrixCoefficients = spc
                }
                if let rng = stream["color_range"] as? String, rng != "unknown" {
                    technical.colorRange = rng
                }
                if let tags = stream["tags"] as? [String: Any] {
                    for (k, v) in tags {
                        if let s = v as? String {
                            technical.evidenceTags["ffprobe:v:\(k)"] = s
                        }
                    }
                }
            }

            // Pick the primary audio stream
            for stream in streams where (stream["codec_type"] as? String) == "audio" {
                if technical.audioCodec == nil {
                    technical.audioCodec = stream["codec_name"] as? String
                    technical.audioChannels = stream["channels"] as? Int
                    if let sr = stream["sample_rate"] as? String, let parsed = Int(sr) {
                        technical.audioSampleRate = parsed
                    }
                    break
                }
            }
        }

        if let format = json["format"] as? [String: Any] {
            if let dur = format["duration"] as? String, let secs = Double(dur), secs > 0 {
                technical.durationSeconds = technical.durationSeconds ?? secs
            }
            if let tags = format["tags"] as? [String: Any] {
                for (k, v) in tags {
                    if let s = v as? String {
                        technical.evidenceTags["ffprobe:fmt:\(k)"] = s
                        let lk = k.lowercased()
                        if lk.contains("colormode") || lk.contains("color_mode") || lk.contains("colorgamma") {
                            technical.rawColorMode = technical.rawColorMode ?? s
                        } else if lk == "com.pocketlog.gradedprofile" {
                            let up = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                            if up == "DLOG2" || up == "DLOG" {
                                technical.alreadyExportedProfile = up
                            }
                        }
                        if lk == "creation_time", let dt = parseISO8601(s) {
                            technical.creationDate = technical.creationDate ?? dt
                        }
                    }
                }
            }
        }
    }

    private static func enrichFromExiftool(dict: [String: Any], technical: inout VideoTechnicalInfo) {
        for (rawKey, rawValue) in dict {
            let value = "\(rawValue)".trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, rawKey != "SourceFile" else { continue }
            let lk = rawKey.lowercased()

            if lk.contains("colormode") || lk.contains("colorprofile") {
                technical.rawColorMode = value
                technical.evidenceTags[rawKey] = value
            } else if lk.contains("make") {
                technical.cameraMake = value
            } else if lk.contains("model") {
                technical.cameraModel = value
            } else if lk.contains("colorprimaries") {
                technical.colorPrimaries = value
                technical.evidenceTags[rawKey] = value
            } else if lk.contains("transfercharacteristics") {
                technical.transferCharacteristics = value
                technical.evidenceTags[rawKey] = value
            } else if lk.contains("matrixcoefficients") {
                technical.matrixCoefficients = value
                technical.evidenceTags[rawKey] = value
            } else if lk.contains("dji") || lk.contains("xmp") || lk.contains("gamma") || lk.contains("userdata") || lk.contains("colorspace") {
                technical.evidenceTags[rawKey] = value
            } else if lk.contains("bitdepth"), let bd = Int(value), bd > 0, bd <= 16 {
                technical.bitDepth = technical.bitDepth ?? bd
            } else if lk.contains("createdate"), let dt = parseExifDate(value) {
                technical.creationDate = technical.creationDate ?? dt
            }
        }
    }

    // MARK: - Subprocess & Parsing Helpers

    private static func runSubprocessJSON(executable: String, arguments: [String]) -> [String: Any]? {
        guard let data = runSubprocessData(executable: executable, arguments: arguments) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func runSubprocessJSONArray(executable: String, arguments: [String], sanitizePerlEnvironment: Bool = false) -> [[String: Any]]? {
        guard let data = runSubprocessData(executable: executable, arguments: arguments, sanitizePerlEnvironment: sanitizePerlEnvironment) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
    }

    private static func runSubprocessData(executable: String, arguments: [String], sanitizePerlEnvironment: Bool = false) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        if sanitizePerlEnvironment {
            var env = ProcessInfo.processInfo.environment
            for key in ["PERL5OPT", "PERL5LIB", "PERLLIB", "PERL_UNICODE", "EXIFTOOL_CONFIG"] {
                env.removeValue(forKey: key)
            }
            process.environment = env
        }

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        } catch {
            return nil
        }
    }

    private static func parseRational(_ value: String) -> Double? {
        let parts = value.split(separator: "/")
        if parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]), d != 0 {
            return n / d
        }
        return Double(value)
    }

    private static func parseISO8601(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = formatter.date(from: text) { return d }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    private static func parseExifDate(_ text: String) -> Date? {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy:MM:dd HH:mm:ss"
        if let d = df.date(from: String(text.prefix(19))) { return d }
        return parseISO8601(text)
    }

    private static func fourCCString(_ code: FourCharCode) -> String {
        let chars: [CChar] = [
            CChar(bitPattern: UInt8((code >> 24) & 0xFF)),
            CChar(bitPattern: UInt8((code >> 16) & 0xFF)),
            CChar(bitPattern: UInt8((code >> 8) & 0xFF)),
            CChar(bitPattern: UInt8(code & 0xFF)),
            0
        ]
        return chars.withUnsafeBufferPointer {
            String(cString: $0.baseAddress!).trimmingCharacters(in: .whitespaces)
        }
    }

    private static func deduplicated(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }
}
