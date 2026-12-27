import CoreGraphics
import Foundation
import Testing
@testable import PocketLogCore

@Suite("CubeLUT Parsing & Validation")
struct CubeLUTTests {
    @Test("Parses valid 3D identity .cube LUT and computes SHA-256")
    func parseValidCube() throws {
        let text = CubeLUT.identityCubeText(size: 3, title: "D-Log 2 to Rec.709")
        let lut = try CubeLUT.parse(content: text, url: URL(fileURLWithPath: "/tmp/dlog2_to_rec709.cube"))

        #expect(lut.size == 3)
        #expect(lut.entryCount == 27)
        #expect(lut.title == "D-Log 2 to Rec.709")
        #expect(lut.baseName == "dlog2_to_rec709")
        #expect(lut.rgbaCubeData.count == 27 * 4 * MemoryLayout<Float>.size)
        #expect(lut.sha256Hex.count == 64)
    }

    @Test("Rejects missing LUT_3D_SIZE and wrong entry counts")
    func rejectInvalidCube() {
        #expect(throws: CubeLUTError.missing3DSize) {
            try CubeLUT.parse(content: "0.0 0.0 0.0\n", url: URL(fileURLWithPath: "/tmp/bad.cube"))
        }

        let shortCube = """
        LUT_3D_SIZE 2
        0.0 0.0 0.0
        1.0 1.0 1.0
        """
        #expect(throws: CubeLUTError.entryCountMismatch(expected: 8, actual: 2)) {
            try CubeLUT.parse(content: shortCube, url: URL(fileURLWithPath: "/tmp/short.cube"))
        }

        let oneDCube = "LUT_1D_SIZE 16\n0 0 0\n"
        #expect(throws: CubeLUTError.unsupported1DLUT) {
            try CubeLUT.parse(content: oneDCube, url: URL(fileURLWithPath: "/tmp/1d.cube"))
        }
    }

    @Test("Parses official DJI D-Log (33³) and D-Log 2 (65³) .cube LUTs and resamples preview cube")
    func parseOfficialDJILUTs() throws {
        let dlogURL = URL(fileURLWithPath: "/Users/rex/.gemini/antigravity/scratch/PocketLog/Resources/LUTs/DJI OSMO Pocket 4P D-Log to Rec.709 V2.0 size33.cube")
        let dlog2URL = URL(fileURLWithPath: "/Users/rex/.gemini/antigravity/scratch/PocketLog/Resources/LUTs/DJI OSMO Pocket 4P D-Log2 to Rec.709 V1.0 size65.cube")

        let dlog = try CubeLUT.load(from: dlogURL)
        #expect(dlog.size == 33)
        #expect(dlog.entryCount == 33 * 33 * 33)
        let dlogPreview = dlog.previewCubeData(maxDimension: 33)
        #expect(dlogPreview.dimension == 33)

        let dlog2 = try CubeLUT.load(from: dlog2URL)
        #expect(dlog2.size == 65)
        #expect(dlog2.entryCount == 65 * 65 * 65)
        // CoreImage CIColorCubeWithColorSpace max dimension is 64; verify resampling to 33³
        let dlog2Preview = dlog2.previewCubeData(maxDimension: 33)
        #expect(dlog2Preview.dimension == 33)
        #expect(dlog2Preview.data.count == 33 * 33 * 33 * 4 * MemoryLayout<Float>.size)
    }
}

@Suite("MP4/MOV Atom Inspection")
struct AtomInspectorTests {
    private func box(type: String, payload: Data) -> Data {
        var data = Data()
        var length = UInt32(8 + payload.count).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(contentsOf: type.utf8.prefix(4))
        data.append(payload)
        return data
    }

    @Test("Parses nclx color tags and DJI udta maker note strings")
    func parseColrAndUdta() {
        var colrPayload = Data("nclx".utf8)
        var prim = UInt16(9).bigEndian   // bt2020
        var trc = UInt16(14).bigEndian   // bt2020-10
        var mtx = UInt16(9).bigEndian    // bt2020nc
        withUnsafeBytes(of: &prim) { colrPayload.append(contentsOf: $0) }
        withUnsafeBytes(of: &trc) { colrPayload.append(contentsOf: $0) }
        withUnsafeBytes(of: &mtx) { colrPayload.append(contentsOf: $0) }
        colrPayload.append(0x00) // limited range

        let udtaPayload = Data("DJI Osmo Pocket 4P ColorMode=D-Log 2".utf8)
        let moovPayload = box(type: "colr", payload: colrPayload) + box(type: "udta", payload: udtaPayload)
        let fileData = box(type: "ftyp", payload: Data("mp42\0\0\0\0".utf8)) + box(type: "moov", payload: moovPayload)

        let report = AtomInspector.inspect(data: fileData)
        #expect(report.colorPrimariesName == "bt2020")
        #expect(report.transferCharacteristicsName == "bt2020-10")
        #expect(report.matrixCoefficientsName == "bt2020nc")
        #expect(report.isFullRange == false)
        #expect(report.rawStrings.contains { $0.contains("D-Log 2") })
        #expect(report.atomNames.contains("moov"))
        #expect(report.atomNames.contains("udta"))
    }
}

@Suite("Profile Detection Classifier")
struct ProfileDetectorTests {
    @Test("Classifies explicit D-Log 2 tag with high confidence")
    func classifiesDLog2() {
        var tech = VideoTechnicalInfo()
        tech.rawColorMode = "D-Log 2"
        tech.colorPrimaries = "bt2020"
        tech.transferCharacteristics = "bt2020-10"
        tech.bitDepth = 10

        let result = ProfileDetector.classify(
            technical: tech,
            atomReport: AtomInspectionReport(),
            fileName: "DJI_0100.MP4",
            primaryMethod: .exiftoolAndFFprobe
        )

        #expect(result.profile == .dLog2)
        #expect(result.confidence >= 0.85)
        #expect(result.method == .exiftoolAndFFprobe)
    }

    @Test("Classifies explicit D-Log tag without confusing it for D-Log 2")
    func classifiesDLog() {
        var tech = VideoTechnicalInfo()
        tech.rawColorMode = "D-Log"
        tech.colorPrimaries = "bt709"
        tech.transferCharacteristics = "bt709"

        let result = ProfileDetector.classify(
            technical: tech,
            atomReport: AtomInspectionReport(),
            fileName: "DJI_0101.MP4",
            primaryMethod: .exiftool
        )

        #expect(result.profile == .dLog)
        #expect(result.confidence >= 0.85)
    }

    @Test("Flags conflicting metadata as Needs Review")
    func conflictingMetadataNeedsReview() {
        var tech = VideoTechnicalInfo()
        tech.rawColorMode = "D-Log 2"
        tech.evidenceTags["DJI:ColorMode"] = "D-Log"

        let result = ProfileDetector.classify(
            technical: tech,
            atomReport: AtomInspectionReport(),
            fileName: "DJI_0102.MP4",
            primaryMethod: .exiftoolAndFFprobe
        )

        #expect(result.profile == .needsReview)
        #expect(result.confidenceTier == .low)
    }

    @Test("Uses luminance fallback heuristic only when metadata is ambiguous")
    func luminanceFallback() {
        let flatLog2 = LuminanceMetrics(
            p02: 0.14, p10: 0.24, p50: 0.46, p90: 0.72, p98: 0.82,
            meanSaturation: 0.14, chromaStdDev: 0.03,
            shadowLiftRatio: 0.30, highlightHeadroom: 0.18,
            sampledFrameCount: 3, histogramBins: Array(repeating: 0.5, count: 32)
        )

        let result = ProfileDetector.classify(
            technical: VideoTechnicalInfo(),
            atomReport: AtomInspectionReport(),
            fileName: "CLIP_001.MOV",
            primaryMethod: .nativeAtoms,
            luminance: flatLog2
        )

        #expect(result.profile == .dLog2)
        #expect(result.method == .luminanceFallback)
        #expect(result.confidenceTier == .medium)
    }

    @Test("Ignores embedded MJPEG attached_pic thumbnail stream and reads exact main stream metadata")
    func skipsDJICoverArtStream() {
        let ffprobeJSON: [String: Any] = [
            "streams": [
                [
                    "codec_type": "video",
                    "codec_name": "hevc",
                    "pix_fmt": "yuv420p10le",
                    "width": 3840,
                    "height": 2160,
                    "avg_frame_rate": "60000/1001",
                    "r_frame_rate": "60000/1001",
                    "color_primaries": "bt709",
                    "color_transfer": "bt709",
                    "color_space": "bt709",
                    "disposition": ["attached_pic": 0]
                ],
                [
                    "codec_type": "audio",
                    "codec_name": "aac",
                    "channels": 2,
                    "sample_rate": "48000"
                ],
                [
                    "codec_type": "video",
                    "codec_name": "mjpeg",
                    "pix_fmt": "yuvj420p",
                    "width": 960,
                    "height": 540,
                    "avg_frame_rate": "0/0",
                    "r_frame_rate": "90000/1",
                    "color_space": "bt470bg",
                    "disposition": ["attached_pic": 1]
                ]
            ],
            "format": [
                "duration": "12.400",
                "tags": [
                    "com.dji.camera.ColorGammaSxS": "D-Log2"
                ]
            ]
        ]

        var tech = VideoTechnicalInfo()
        ProfileDetector.enrichFromFFprobe(json: ffprobeJSON, technical: &tech)

        #expect(tech.videoCodec == "hevc")
        #expect(tech.width == 3840)
        #expect(tech.height == 2160)
        #expect(tech.bitDepth == 10)
        #expect(abs((tech.frameRate ?? 0) - 59.94) < 0.05)
        #expect(tech.matrixCoefficients == "bt709")
        #expect(tech.rawColorMode == "D-Log2")
        #expect(tech.audioCodec == "aac")
        #expect(tech.audioSampleRate == 48000)
    }
}

@Suite("Filename Template & Collision Safety")
struct FilenameTemplateTests {
    @Test("Renders default template with ISO 8601 date and sequence")
    func rendersTemplate() {
        let fixedDate = ISO8601DateFormatter().date(from: "2026-12-22T10:00:00Z")!
        let ctx = FilenameTemplate.RenderContext(
            originalBaseName: "DJI_0042",
            profile: .dLog2,
            lutBaseName: "dlog2_to_rec709",
            codec: .proRes422HQ,
            recordingDate: fixedDate,
            sequenceNumber: 7,
            resolutionToken: "3840x2160",
            fpsToken: "59.94fps"
        )

        let defaultName = FilenameTemplate.render(template: FilenameTemplate.defaultTemplate, context: ctx)
        #expect(defaultName == "DJI_0042_DLOG2.mov")

        let customName = FilenameTemplate.render(template: "{seq:03}_{orig}_{profile}_{res}.{ext}", context: ctx)
        #expect(customName == "007_DJI_0042_DLOG2_3840x2160.mov")
    }

    @Test("Prevents overwriting source files and appends suffix on collision")
    func collisionProtection() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("PocketLogTest-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let source = tempDir.appendingPathComponent("clip.mov")
        try Data("src".utf8).write(to: source)

        let resolution = FilenameTemplate.resolveDestination(
            directory: tempDir,
            fileName: "clip.mov",
            sourceURL: source,
            policy: .appendNumber
        )

        if case .writeTo(let resolvedURL) = resolution {
            #expect(resolvedURL.lastPathComponent == "clip_1.mov")
        } else {
            Issue.record("Expected numbered collision resolution")
        }

        let skipResolution = FilenameTemplate.resolveDestination(
            directory: tempDir,
            fileName: "clip.mov",
            sourceURL: source,
            policy: .skip
        )
        if case .skip = skipResolution {
            // Expected
        } else {
            Issue.record("Expected skip resolution when destination matches source")
        }
    }
}

@Suite("FFmpeg Command Builder & Logs")
struct FFmpegAndLogTests {
    @Test("Builds ProRes 422 HQ command with tetrahedral lut3d and stream-copied audio")
    func buildsProResCommand() {
        let settings = ExportSettings()
        let args = FFmpegRunner.buildArguments(
            sourceURL: URL(fileURLWithPath: "/Volumes/SD/DJI's Clip:01.MP4"),
            lutURL: URL(fileURLWithPath: "/Users/rex/LUTs/dlog2:to'rec709.cube"),
            outputURL: URL(fileURLWithPath: "/Volumes/Export/out.mov"),
            settings: settings
        )

        #expect(args.contains("prores_videotoolbox"))
        #expect(args.contains("p210le"))
        #expect(args.contains("videotoolbox"))
        #expect(args.contains("copy"))
        #expect(args.contains("bt709"))
        #expect(args.contains { $0.contains("lut3d=file=") && $0.contains(":interp=tetrahedral") })
        #expect(args.contains { $0.contains("\\:") && $0.contains("\\'") })
    }

    @Test("Builds opt-in HEVC 10-bit VideoToolbox command")
    func buildsHEVCCommand() {
        var settings = ExportSettings()
        settings.codec = .hevc10Bit
        settings.hevcBitrateMbps = 150

        let args = FFmpegRunner.buildArguments(
            sourceURL: URL(fileURLWithPath: "/in.mp4"),
            lutURL: URL(fileURLWithPath: "/lut.cube"),
            outputURL: URL(fileURLWithPath: "/out.mp4"),
            settings: settings
        )

        #expect(args.contains("hevc_videotoolbox"))
        #expect(args.contains("main10"))
        #expect(args.contains("150M"))
        #expect(args.contains("hvc1"))
        #expect(args.contains("copy"))
    }

    @Test("Serializes CSV and JSON logs and creates ZIP archive")
    func logsAndZip() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("PocketLogZip-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let record = ExportLogRecord(
            timestampISO8601: "2026-12-22T12:00:00Z",
            sourcePath: "/src/DJI_0001.MP4",
            outputPath: "/out/DJI_0001_dlog2_conv.mov",
            status: "exported",
            detectedProfile: "dlog2",
            finalProfile: "dlog2",
            manuallyOverridden: false,
            confidence: 0.94,
            detectionMethod: "exiftool+ffprobe",
            detectionReasons: ["ColorMode matched D-Log 2"],
            lutPath: "/luts/dlog2_to_rec709.cube",
            lutSHA256: "abc123",
            codec: "prores422hq",
            audioPolicy: "copy",
            resolution: "3840x2160",
            frameRate: 59.94,
            durationSeconds: 12.5,
            sourceColorTags: "bt2020 / bt2020-10 / bt2020nc",
            outputColorTags: "bt709 / bt709 / bt709",
            sourceSizeBytes: 100_000_000,
            outputSizeBytes: 420_000_000,
            elapsedSeconds: 4.2,
            ffmpegCommand: "ffmpeg -i ...",
            notes: nil
        )

        let envelope = BatchExportLog(
            appName: "PocketLog",
            appVersion: "1.0.0",
            generatedAtISO8601: "2026-12-22T12:00:05Z",
            exportMode: "folder",
            destination: tempDir.path,
            codec: "prores422hq",
            interpolation: "tetrahedral",
            template: FilenameTemplate.defaultTemplate,
            collisionPolicy: "append_number",
            totalClips: 1,
            exportedCount: 1,
            skippedCount: 0,
            failedCount: 0,
            records: [record]
        )

        let (csvURL, jsonURL) = try ExportLogWriter.writeLogs(
            to: tempDir,
            envelope: envelope,
            writeCSV: true,
            writeJSON: true
        )

        #expect(csvURL != nil)
        #expect(jsonURL != nil)

        let csvContent = try String(contentsOf: csvURL!, encoding: .utf8)
        #expect(csvContent.contains("timestamp_iso8601"))
        #expect(csvContent.contains("DJI_0001_dlog2_conv.mov"))

        let zipURL = tempDir.deletingLastPathComponent().appendingPathComponent("PocketLogTest-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: zipURL) }
        try ExportLogWriter.createZIPArchive(from: tempDir, outputZIPURL: zipURL, storeUncompressed: true)
        #expect(fm.fileExists(atPath: zipURL.path))
    }
}

@Suite("Lighting Adjustments & LUT Baking")
struct LightingTests {
    @Test("Neutral lighting returns exact identity LUT without altering table")
    func neutralIsIdentity() throws {
        let base = try CubeLUT.parse(
            content: CubeLUT.identityCubeText(size: 5, title: "Base"),
            url: URL(fileURLWithPath: "/tmp/base.cube")
        )
        let same = base.applying(.neutral)
        #expect(same.sha256Hex == base.sha256Hex)
        #expect(LightingAdjustments.neutral.isIdentity)
    }

    @Test("Exposure +1 EV raises mid-tone brightness and writes valid reloadable .cube file")
    func bakeExposureAndRoundTrip() throws {
        let base = try CubeLUT.parse(
            content: CubeLUT.identityCubeText(size: 5, title: "Base"),
            url: URL(fileURLWithPath: "/tmp/base.cube")
        )
        let brighter = LightingAdjustments(exposureEV: 1.0, highlights: -0.25, shadows: 0.2, contrast: 0.1, saturation: 1.1)
        let baked = base.applying(brighter)
        #expect(baked.size == base.size)
        #expect(baked.sha256Hex != base.sha256Hex)

        // Mid-grey (0.5, 0.5, 0.5) in a 5³ cube sits at index (2,2,2) -> (2*25 + 2*5 + 2) = 62
        let midOut = brighter.apply(r: 0.5, g: 0.5, b: 0.5)
        #expect(midOut.0 > 0.58 && midOut.0 <= 1.0)

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("PocketLogBaked-\(UUID().uuidString).cube")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try baked.writeCube(to: tempURL)
        let reloaded = try CubeLUT.load(from: tempURL)
        #expect(reloaded.size == 5)
        #expect(reloaded.entryCount == 125)
    }

    @Test("Auto exposure brightens dark frame and dims bright frame within safe bounds")
    func autoExposureBounds() {
        func solidImage(level: UInt8) -> CGImage {
            let w = 64, h = 64
            var pixels = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<(w * h) {
                pixels[i * 4] = level
                pixels[i * 4 + 1] = level
                pixels[i * 4 + 2] = level
            }
            let ctx = CGContext(
                data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )!
            return ctx.makeImage()!
        }

        let darkAuto = AutoExposureAnalyzer.analyze(image: solidImage(level: 40))
        #expect(darkAuto.exposureEV > 0.2)
        #expect(darkAuto.exposureEV <= 1.25)
        #expect(darkAuto.isAutoApplied)

        let brightAuto = AutoExposureAnalyzer.analyze(image: solidImage(level: 230))
        #expect(brightAuto.exposureEV < -0.2)
        #expect(brightAuto.exposureEV >= -1.25)
    }
}

@Suite("Security Hardening Regression Tests")
struct SecurityTests {
    @Test("Neutralizes CSV spreadsheet formula injection payloads")
    func csvFormulaInjection() {
        #expect(ExportLogWriter.neutralizeSpreadsheetFormula("=cmd|' /C calc'!A0").hasPrefix("'="))
        #expect(ExportLogWriter.neutralizeSpreadsheetFormula("+1+1").hasPrefix("'+"))
        #expect(ExportLogWriter.neutralizeSpreadsheetFormula("@SUM(A1)").hasPrefix("'@"))
        #expect(ExportLogWriter.neutralizeSpreadsheetFormula("DJI_0001.MP4") == "DJI_0001.MP4")
    }

    @Test("Sanitizes path traversal, hidden dotfiles, and control characters in output filenames")
    func sanitizesOutputFilenames() {
        let ctx = FilenameTemplate.RenderContext(
            originalBaseName: "../../.secret\nclip\0name",
            profile: .dLog2,
            lutBaseName: "lut",
            codec: .proRes422HQ,
            recordingDate: Date(),
            sequenceNumber: 1,
            resolutionToken: "3840x2160",
            fpsToken: "24fps"
        )
        let rendered = FilenameTemplate.render(template: "{orig}_{profile}.{ext}", context: ctx)
        #expect(!rendered.contains("/"))
        #expect(!rendered.contains(".."))
        #expect(!rendered.hasPrefix("."))
        #expect(!rendered.contains("\n"))
        #expect(!rendered.contains("\0"))
        #expect(rendered.hasSuffix("_DLOG2.mov"))
    }

    @Test("Rejects NaN and Infinity floats in untrusted .cube LUT files")
    func rejectsNonFiniteCubeFloats() {
        let badCube = """
        LUT_3D_SIZE 2
        nan 0.0 0.0
        0.0 inf 0.0
        0.0 0.0 0.0
        0.0 0.0 0.0
        0.0 0.0 0.0
        0.0 0.0 0.0
        0.0 0.0 0.0
        1.0 1.0 1.0
        """
        #expect(throws: CubeLUTError.self) {
            try CubeLUT.parse(content: badCube, url: URL(fileURLWithPath: "/tmp/nan.cube"))
        }
    }

    @Test("ZIP archive handles filenames starting with hyphen safely via -- separator")
    func zipOptionInjectionSafe() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("PocketLogSecZip-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let weirdFile = tempDir.appendingPathComponent("-TestFile.txt")
        try Data("ok".utf8).write(to: weirdFile)

        let zipURL = tempDir.deletingLastPathComponent().appendingPathComponent("PocketLogSecOut-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: zipURL) }

        try ExportLogWriter.createZIPArchive(from: tempDir, outputZIPURL: zipURL, storeUncompressed: true)
        #expect(fm.fileExists(atPath: zipURL.path))
    }

    @Test("Validates GPU LUT buffer layout against undersized or overflowing dimensions")
    func validatesMetalLUTLayout() {
        #expect(MetalVideoExporter.isValidLUTLayout(size: 33, byteCount: 33 * 33 * 33 * 16))
        #expect(MetalVideoExporter.isValidLUTLayout(size: 65, byteCount: 65 * 65 * 65 * 16))
        #expect(!MetalVideoExporter.isValidLUTLayout(size: 1, byteCount: 16))
        #expect(!MetalVideoExporter.isValidLUTLayout(size: 65, byteCount: 65 * 65 * 65 * 16 - 1))
        #expect(!MetalVideoExporter.isValidLUTLayout(size: 200, byteCount: 1024))
        #expect(!MetalVideoExporter.isValidLUTLayout(size: Int.max, byteCount: 1024))
    }

    @Test("Encrypts and decrypts bundled .plut LUT packs via AES-256-GCM")
    func encryptedPlutRoundTrip() throws {
        let fm = FileManager.default
        let cubeText = CubeLUT.identityCubeText(size: 4, title: "Encrypted Test")
        let packed = try CubeLUT.packToEncryptedBlob(cubeData: Data(cubeText.utf8))
        #expect(packed.prefix(4) == Data("PLUT".utf8))
        #expect(!String(decoding: packed, as: UTF8.self).contains("Encrypted Test"))

        let tempURL = fm.temporaryDirectory.appendingPathComponent("PocketLogTest-\(UUID().uuidString).plut")
        defer { try? fm.removeItem(at: tempURL) }
        try packed.write(to: tempURL)

        let loaded = try CubeLUT.load(from: tempURL)
        #expect(loaded.size == 4)
        #expect(loaded.title == "Encrypted Test")

        // Tampered ciphertext must fail AES-GCM authentication
        var tampered = packed
        tampered[tampered.count - 1] ^= 0xFF
        #expect(throws: (any Error).self) {
            try CubeLUT.unpackEncryptedBlob(tampered)
        }
    }

    @Test("Detects already-exported clips from metadata tag and legacy filename without false positives")
    func detectsAlreadyExportedClips() {
        var taggedTech = VideoTechnicalInfo()
        taggedTech.evidenceTags["ffprobe:fmt:com.pocketlog.gradedProfile"] = "DLOG2"
        let taggedResult = ProfileDetector.classify(
            technical: taggedTech,
            atomReport: AtomInspectionReport(),
            fileName: "clip_custom.mov"
        )
        #expect(taggedResult.profile == .dLog2)
        #expect(taggedResult.technical.alreadyExportedProfile == "DLOG2")

        // Legacy export created before metadata tag existed
        let legacyResult = ProfileDetector.classify(
            technical: VideoTechnicalInfo(),
            atomReport: AtomInspectionReport(),
            fileName: "DJI_20261219081455_0052_D_DLOG_1.mov"
        )
        #expect(legacyResult.profile == .dLog)
        #expect(legacyResult.technical.alreadyExportedProfile == "DLOG")

        // Legacy ProRes `.mov` export that still carries copied source `rawColorMode`
        var legacyProResTech = VideoTechnicalInfo()
        legacyProResTech.videoCodec = "prores"
        legacyProResTech.rawColorMode = "D-Log"
        let legacyProResResult = ProfileDetector.classify(
            technical: legacyProResTech,
            atomReport: AtomInspectionReport(),
            fileName: "DJI_20261219081455_0052_D_DLOG_1.mov"
        )
        #expect(legacyProResResult.profile == .dLog)
        #expect(legacyProResResult.technical.alreadyExportedProfile == "DLOG")

        // Raw camera clip MUST NOT be flagged as already exported
        var rawTech = VideoTechnicalInfo()
        rawTech.rawColorMode = "D-Log"
        let rawResult = ProfileDetector.classify(
            technical: rawTech,
            atomReport: AtomInspectionReport(),
            fileName: "DJI_20261219081455_0052_D.MP4"
        )
        #expect(rawResult.profile == .dLog)
        #expect(rawResult.technical.alreadyExportedProfile == nil)

        // FFmpeg command embeds graded marker
        let args = FFmpegRunner.buildArguments(
            sourceURL: URL(fileURLWithPath: "/in.mp4"),
            lutURL: URL(fileURLWithPath: "/lut.cube"),
            outputURL: URL(fileURLWithPath: "/out.mov"),
            settings: ExportSettings(),
            gradedProfile: .dLog2
        )
        #expect(args.contains("com.pocketlog.gradedProfile=DLOG2"))
        #expect(args.contains { $0.contains("use_metadata_tags") })
    }

    @Test("Folder discovery skips videos inside subfolders")
    func skipsSubfolderVideos() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PocketLogFolderTest-\(UUID().uuidString)")
        let sub = root.appendingPathComponent("Nested")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let topClip = root.appendingPathComponent("top.mp4")
        let nestedClip = sub.appendingPathComponent("nested.mp4")
        try Data("a".utf8).write(to: topClip)
        try Data("b".utf8).write(to: nestedClip)

        let discovered = ClipDiscovery.collectVideoFiles(from: [root])
        #expect(discovered.map { $0.url.lastPathComponent } == ["top.mp4"])

        // Camera DCIM scanning passes `recursive: true` to discover clips in subfolders (e.g. DCIM/DJI_001/)
        let recursiveDiscovered = ClipDiscovery.collectVideoFiles(from: [root], recursive: true)
        #expect(Set(recursiveDiscovered.map { $0.url.lastPathComponent }) == Set(["top.mp4", "nested.mp4"]))
    }
}
