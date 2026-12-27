import AVFoundation
import CoreGraphics
import Foundation
import Vision

/// Non-destructive exposure and lighting adjustments baked at 32-bit float precision
/// directly into the 3D LUT table before FFmpeg's 10-bit tetrahedral `lut3d` pass.
/// Zero extra encoding passes, zero resolution/frame-rate/bitrate changes.
public struct LightingAdjustments: Codable, Sendable, Equatable {
    /// Exposure shift in EV stops (`-2.0` to `+2.0`, default `0.0`).
    public var exposureEV: Double = 0.0
    /// Highlight recovery/boost (`-1.0` to `+1.0`, default `0.0`).
    public var highlights: Double = 0.0
    /// Shadow lift/deepening (`-1.0` to `+1.0`, default `0.0`).
    public var shadows: Double = 0.0
    /// Mid-tone S-curve contrast (`-1.0` to `+1.0`, default `0.0`).
    public var contrast: Double = 0.0
    /// Subtle additive lift (`-0.5` to `+0.5`, default `0.0`).
    public var brightness: Double = 0.0
    /// Saturation multiplier (`0.0` to `2.0`, default `1.0`).
    public var saturation: Double = 1.0
    /// Warmth / cool-warm balance (`-1.0` cool to `+1.0` warm, default `0.0`).
    public var warmth: Double = 0.0
    /// Marks whether these values were produced by AI Auto Exposure.
    public var isAutoApplied: Bool = false
    /// Detected scene/subject description from on-device Vision AI (for example, `"Portrait"`, `"Sunset"`).
    public var autoSceneLabel: String? = nil

    public init(
        exposureEV: Double = 0.0,
        highlights: Double = 0.0,
        shadows: Double = 0.0,
        contrast: Double = 0.0,
        brightness: Double = 0.0,
        saturation: Double = 1.0,
        warmth: Double = 0.0,
        isAutoApplied: Bool = false,
        autoSceneLabel: String? = nil
    ) {
        self.exposureEV = exposureEV
        self.highlights = highlights
        self.shadows = shadows
        self.contrast = contrast
        self.brightness = brightness
        self.saturation = saturation
        self.warmth = warmth
        self.isAutoApplied = isAutoApplied
        self.autoSceneLabel = autoSceneLabel
    }

    public static let neutral = LightingAdjustments()

    public var isIdentity: Bool {
        abs(exposureEV) < 0.001
            && abs(highlights) < 0.001
            && abs(shadows) < 0.001
            && abs(contrast) < 0.001
            && abs(brightness) < 0.001
            && abs(saturation - 1.0) < 0.001
            && abs(warmth) < 0.001
    }

    /// Compact summary for logs and UI badges.
    public var summaryText: String {
        if isIdentity { return "Neutral" }
        var parts: [String] = []
        if let label = autoSceneLabel, isAutoApplied { parts.append("AI:\(label)") }
        if abs(exposureEV) >= 0.01 { parts.append(String(format: "Exp %+.2f\u{00A0}EV", exposureEV)) }
        if abs(highlights) >= 0.01 { parts.append(String(format: "HL %+.2f", highlights)) }
        if abs(shadows) >= 0.01 { parts.append(String(format: "Sh %+.2f", shadows)) }
        if abs(contrast) >= 0.01 { parts.append(String(format: "Con %+.2f", contrast)) }
        if abs(brightness) >= 0.01 { parts.append(String(format: "Br %+.2f", brightness)) }
        if abs(saturation - 1.0) >= 0.01 { parts.append(String(format: "Sat %.2f×", saturation)) }
        if abs(warmth) >= 0.01 { parts.append(String(format: "Warm %+.2f", warmth)) }
        return parts.joined(separator: ", ")
    }

    /// Transforms a single Rec.709 RGB triplet in 32-bit float precision.
    /// Operating in display-referred linearized Rec.709 preserves highlight roll-off and avoids 8-bit banding.
    public func apply(r inR: Float, g inG: Float, b inB: Float) -> (Float, Float, Float) {
        if isIdentity { return (inR, inG, inB) }

        func toLinear(_ v: Float) -> Float {
            if v <= 0 { return v }
            return powf(v, 2.2)
        }
        func toGamma(_ v: Float) -> Float {
            if v <= 0 { return v }
            return powf(v, 1.0 / 2.2)
        }

        var r = toLinear(inR)
        var g = toLinear(inG)
        var b = toLinear(inB)

        // 1. Exposure in true linear stops (2^EV)
        if abs(exposureEV) >= 0.001 {
            let gain = powf(2.0, Float(exposureEV))
            r *= gain
            g *= gain
            b *= gain
        }

        // 2. Subtle warmth / white balance
        if abs(warmth) >= 0.001 {
            let w = Float(warmth) * 0.14
            r *= (1.0 + w)
            b *= max(0.2, 1.0 - w)
        }

        // Back to perceptual Rec.709 space for shadows/highlights/contrast/saturation
        r = toGamma(r)
        g = toGamma(g)
        b = toGamma(b)

        // 3. Brightness lift
        if abs(brightness) >= 0.001 {
            let offset = Float(brightness) * 0.25
            r += offset
            g += offset
            b += offset
        }

        // 4. Shadows & Highlights using smooth perceptual luminance masks
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let clampedLuma = max(0.0, min(1.0, luma))

        if abs(shadows) >= 0.001 {
            let shadowMask = powf(1.0 - clampedLuma, 2.0)
            let delta = Float(shadows) * 0.24 * shadowMask
            r += delta
            g += delta
            b += delta
        }

        if abs(highlights) >= 0.001 {
            let highlightMask = powf(clampedLuma, 2.0)
            let delta = Float(highlights) * 0.26 * highlightMask
            r += delta
            g += delta
            b += delta
        }

        // 5. Contrast around neutral mid-grey pivot (0.45)
        if abs(contrast) >= 0.001 {
            let factor = Float(1.0 + contrast * 0.45)
            let pivot: Float = 0.45
            r = (r - pivot) * factor + pivot
            g = (g - pivot) * factor + pivot
            b = (b - pivot) * factor + pivot
        }

        // 6. Saturation preserving perceptual luminance
        if abs(saturation - 1.0) >= 0.001 {
            let sat = Float(saturation)
            let newLuma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            r = newLuma + (r - newLuma) * sat
            g = newLuma + (g - newLuma) * sat
            b = newLuma + (b - newLuma) * sat
        }

        return (
            max(0.0, min(1.0, r)),
            max(0.0, min(1.0, g)),
            max(0.0, min(1.0, b))
        )
    }
}

/// On-device Apple Vision AI multi-frame scene, face, and saliency analyzer.
/// Evaluates the clip across multiple timestamps (post-LUT) on the Neural Engine to compute
/// natural cinema-style exposure, highlight recovery, shadow lift, contrast, saturation, and white balance.
public enum AutoExposureAnalyzer {
    private enum SceneProfile: String {
        case portrait = "Portrait"
        case night = "Night"
        case sunset = "Sunset"
        case brightOutdoor = "Snow/Bright"
        case indoor = "Indoor"
        case outdoor = "Outdoor"
        case subject = "Subject"
        case balanced = "Balanced"
    }

    private struct FrameSample {
        let p02: Double
        let p10: Double
        let p50: Double
        let p90: Double
        let p98: Double
        let meanSaturation: Double
        let rMean: Double
        let bMean: Double
        let faceLuma: Double?
        let subjectLuma: Double?
        let scene: SceneProfile
        let hasFace: Bool
    }

    /// Single-frame Vision AI analysis (used directly by unit tests and as fast fallback).
    public static func analyze(image: CGImage) -> LightingAdjustments {
        let sample = analyzeFrame(image: image, runVision: true)
        return computeAdjustments(from: [sample])
    }

    /// Multi-frame Vision AI analysis across 5 timestamps of the video, transformed through `baseLUT`
    /// so AI sees the exact post-LUT Rec.709 scene (faces, subject saliency, sky/night/sunset classification).
    public static func analyzeVideo(
        url: URL,
        baseLUT: CubeLUT?,
        gradeFrame: @Sendable (CGImage, CubeLUT?) -> CGImage?
    ) async -> LightingAdjustments {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return .neutral }
        let secs = CMTimeGetSeconds(duration)
        guard secs.isFinite, secs > 0 else { return .neutral }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 270)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.3, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.3, preferredTimescale: 600)

        let fractions: [Double] = secs < 1.5 ? [0.5] : [0.15, 0.32, 0.50, 0.68, 0.85]
        var samples: [FrameSample] = []

        for frac in fractions {
            let t = CMTime(seconds: max(0, min(secs - 0.05, secs * frac)), preferredTimescale: 600)
            guard let rawCG = try? await generator.image(at: t).image else { continue }
            let gradedCG = gradeFrame(rawCG, baseLUT) ?? rawCG
            samples.append(analyzeFrame(image: gradedCG, runVision: true))
        }

        guard !samples.isEmpty else { return .neutral }
        return computeAdjustments(from: samples)
    }

    private static func analyzeFrame(image: CGImage, runVision: Bool) -> FrameSample {
        let w = image.width
        let h = image.height
        let bytesPerRow = w * 4
        var raw = [UInt8](repeating: 0, count: bytesPerRow * h)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard w > 0, h > 0, let ctx = CGContext(
            data: &raw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return FrameSample(p02: 0.05, p10: 0.15, p50: 0.45, p90: 0.80, p98: 0.92, meanSaturation: 0.25, rMean: 0.45, bMean: 0.45, faceLuma: nil, subjectLuma: nil, scene: .balanced, hasFace: false)
        }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // 1. Run on-device Apple Vision AI requests (faces, attention saliency, scene classification)
        var faceBoxes: [CGRect] = []
        var salientBox: CGRect?
        var sceneLabels: [(String, Float)] = []

        if runVision {
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            let faceReq = VNDetectFaceRectanglesRequest()
            let saliencyReq = VNGenerateAttentionBasedSaliencyImageRequest()
            let classifyReq = VNClassifyImageRequest()
            try? handler.perform([faceReq, saliencyReq, classifyReq])

            if let faces = faceReq.results {
                faceBoxes = faces
                    .filter { $0.boundingBox.width > 0.04 && $0.boundingBox.height > 0.04 }
                    .map(\.boundingBox)
            }
            if let salObj = saliencyReq.results?.first?.salientObjects?.first {
                salientBox = salObj.boundingBox
            }
            if let classes = classifyReq.results {
                sceneLabels = classes.prefix(12).map { ($0.identifier.lowercased(), $0.confidence) }
            }
        }

        // 2. Sample pixel stats (global + face ROI + salient subject ROI)
        let totalPixels = w * h
        let stride = max(1, totalPixels / 6144)
        var lumas: [Double] = []
        lumas.reserveCapacity(6144)
        var satSum = 0.0
        var rSum = 0.0
        var bSum = 0.0
        var count = 0

        var idx = 0
        while idx < totalPixels {
            let off = idx * 4
            let r = Double(raw[off]) / 255.0
            let g = Double(raw[off + 1]) / 255.0
            let b = Double(raw[off + 2]) / 255.0
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lumas.append(y)
            let mx = max(r, max(g, b))
            let mn = min(r, min(g, b))
            satSum += (mx > 0.001 ? (mx - mn) / mx : 0)
            // Only collect neutral-ish midtone chroma for safe auto white balance
            if y > 0.22 && y < 0.85 && (mx - mn) < 0.28 {
                rSum += r
                bSum += b
                count += 1
            }
            idx += stride
        }

        lumas.sort()
        func percentile(_ p: Double) -> Double {
            guard !lumas.isEmpty else { return 0.45 }
            let pos = Int((Double(lumas.count - 1) * p).rounded())
            return lumas[max(0, min(lumas.count - 1, pos))]
        }

        let p02 = percentile(0.02)
        let p10 = percentile(0.10)
        let p50 = percentile(0.50)
        let p90 = percentile(0.90)
        let p98 = percentile(0.98)
        let meanSat = lumas.isEmpty ? 0.25 : satSum / Double(lumas.count)
        let rMean = count > 20 ? rSum / Double(count) : 0.45
        let bMean = count > 20 ? bSum / Double(count) : 0.45

        func meanLuma(in normalizedVisionBox: CGRect) -> Double? {
            // Vision uses bottom-left normalized coordinates
            let x0 = max(0, min(w - 1, Int(normalizedVisionBox.minX * Double(w))))
            let x1 = max(x0 + 1, min(w, Int(normalizedVisionBox.maxX * Double(w))))
            let y0 = max(0, min(h - 1, Int((1.0 - normalizedVisionBox.maxY) * Double(h))))
            let y1 = max(y0 + 1, min(h, Int((1.0 - normalizedVisionBox.minY) * Double(h))))
            var sum = 0.0
            var n = 0
            let step = max(1, min(x1 - x0, y1 - y0) / 24)
            var py = y0
            while py < y1 {
                var px = x0
                while px < x1 {
                    let off = (py * w + px) * 4
                    let r = Double(raw[off]) / 255.0
                    let g = Double(raw[off + 1]) / 255.0
                    let b = Double(raw[off + 2]) / 255.0
                    sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
                    n += 1
                    px += step
                }
                py += step
            }
            return n > 0 ? sum / Double(n) : nil
        }

        let faceLuma: Double?
        if !faceBoxes.isEmpty {
            let vals = faceBoxes.compactMap { meanLuma(in: $0) }
            faceLuma = vals.isEmpty ? nil : vals.reduce(0, +) / Double(vals.count)
        } else {
            faceLuma = nil
        }

        let subjectLuma = salientBox.flatMap { meanLuma(in: $0) }

        // 3. Infer semantic scene intent from Vision labels + luminance distribution
        func hasLabel(_ keywords: [String], minConf: Float = 0.18) -> Bool {
            sceneLabels.contains { (label, conf) in
                conf >= minConf && keywords.contains { label.contains($0) }
            }
        }

        let scene: SceneProfile
        if faceLuma != nil {
            scene = .portrait
        } else if hasLabel(["sunset", "sunrise", "dusk", "dawn", "golden"]) {
            scene = .sunset
        } else if hasLabel(["night", "dark", "evening", "fireworks", "neon"]) || p90 < 0.36 {
            scene = .night
        } else if hasLabel(["snow", "glacier", "beach", "sand", "desert"]) && p50 > 0.56 {
            scene = .brightOutdoor
        } else if hasLabel(["indoor", "room", "interior", "restaurant", "office", "kitchen", "bedroom"]) {
            scene = .indoor
        } else if hasLabel(["outdoor", "sky", "landscape", "mountain", "forest", "tree", "water", "ocean", "road", "city"]) {
            scene = .outdoor
        } else if subjectLuma != nil {
            scene = .subject
        } else {
            scene = .balanced
        }

        return FrameSample(
            p02: p02,
            p10: p10,
            p50: p50,
            p90: p90,
            p98: p98,
            meanSaturation: meanSat,
            rMean: rMean,
            bMean: bMean,
            faceLuma: faceLuma,
            subjectLuma: subjectLuma,
            scene: scene,
            hasFace: faceLuma != nil
        )
    }

    private static func computeAdjustments(from samples: [FrameSample]) -> LightingAdjustments {
        func median(_ vals: [Double]) -> Double {
            guard !vals.isEmpty else { return 0 }
            let s = vals.sorted()
            return s[s.count / 2]
        }

        let p02 = median(samples.map(\.p02))
        let p10 = median(samples.map(\.p10))
        let p50 = median(samples.map(\.p50))
        let p90 = median(samples.map(\.p90))
        let p98 = median(samples.map(\.p98))
        let meanSat = median(samples.map(\.meanSaturation))
        let rMean = median(samples.map(\.rMean))
        let bMean = median(samples.map(\.bMean))

        let faceLumas = samples.compactMap(\.faceLuma)
        let subjectLumas = samples.compactMap(\.subjectLuma)

        // Pick dominant scene intent across frames (portraits take priority when faces appear consistently)
        var sceneCounts: [SceneProfile: Int] = [:]
        for s in samples { sceneCounts[s.scene, default: 0] += 1 }
        let dominantScene: SceneProfile
        if faceLumas.count >= max(1, samples.count / 2) {
            dominantScene = .portrait
        } else {
            dominantScene = sceneCounts.max(by: { $0.value < $1.value })?.key ?? .balanced
        }

        // Select scene-aware exposure anchor & target mid-tone
        let currentAnchor: Double
        let targetAnchor: Double
        let maxPushEV: Double
        let maxPullEV: Double

        switch dominantScene {
        case .portrait:
            let faceAvg = faceLumas.isEmpty ? p50 : median(faceLumas)
            currentAnchor = faceAvg * 0.78 + p50 * 0.22
            targetAnchor = 0.56 // Natural skin-tone luminance in Rec.709
            maxPushEV = 1.25
            maxPullEV = -1.25
        case .night:
            currentAnchor = p50 * 0.65 + p90 * 0.35
            targetAnchor = 0.28 // Keep night scenes rich and moody — never wash blacks to grey
            maxPushEV = 0.75
            maxPullEV = -0.80
        case .sunset:
            currentAnchor = p50 * 0.70 + (subjectLumas.isEmpty ? p50 : median(subjectLumas)) * 0.30
            targetAnchor = 0.41 // Protect rich sky gradients
            maxPushEV = 0.90
            maxPullEV = -1.10
        case .brightOutdoor:
            currentAnchor = p50
            targetAnchor = 0.58 // Don't crush snow/beach down to middle grey
            maxPushEV = 0.60
            maxPullEV = -1.15
        case .subject:
            let subj = subjectLumas.isEmpty ? p50 : median(subjectLumas)
            currentAnchor = subj * 0.60 + p50 * 0.40
            targetAnchor = 0.47
            maxPushEV = 1.15
            maxPullEV = -1.20
        case .indoor:
            currentAnchor = p50
            targetAnchor = 0.48
            maxPushEV = 1.20
            maxPullEV = -1.10
        case .outdoor, .balanced:
            currentAnchor = p50
            targetAnchor = 0.45
            maxPushEV = 1.25
            maxPullEV = -1.25
        }

        // Compute linear-light EV correction
        let safeCurrent = max(0.035, currentAnchor)
        let linCurrent = pow(safeCurrent, 2.2)
        let linTarget = pow(targetAnchor, 2.2)
        var exposureEV = log2(linTarget / max(0.001, linCurrent)) * 0.76
        exposureEV = max(maxPullEV, min(maxPushEV, exposureEV))

        // Highlight recovery / protection
        let projectedP98 = pow(max(0.0, pow(p98, 2.2) * pow(2.0, exposureEV)), 1.0 / 2.2)
        var highlights = 0.0
        if projectedP98 > 0.93 {
            let ceiling = dominantScene == .portrait ? 0.91 : 0.92
            highlights = max(-0.85, -((projectedP98 - ceiling) * 3.4))
            if projectedP98 > 1.03 {
                exposureEV = max(maxPullEV, exposureEV - 0.25)
            }
        } else if dominantScene == .sunset && p90 > 0.72 {
            highlights = -0.25
        } else if p90 < 0.72 && exposureEV >= 0 && dominantScene != .night {
            highlights = min(0.18, (0.76 - p90) * 0.55)
        }

        // Scene-aware shadow recovery (especially effective for backlit portraits!)
        var shadows = 0.0
        if dominantScene == .portrait && p10 < 0.16 {
            shadows = min(0.60, (0.20 - p10) * 2.6)
        } else if dominantScene == .night {
            shadows = p10 < 0.06 ? 0.18 : -0.08
        } else if p10 < 0.14 && exposureEV <= 0.35 {
            shadows = min(0.50, (0.16 - p10) * 2.5)
        } else if p02 > 0.14 && dominantScene != .brightOutdoor {
            shadows = max(-0.32, -(p02 - 0.12) * 1.4)
        }

        // Contrast curve tailored to dynamic spread
        let spread = p98 - p02
        var contrast = 0.0
        if spread < 0.62 {
            contrast = min(0.32, (0.68 - spread) * 0.78)
        } else if spread > 0.92 {
            contrast = dominantScene == .night ? 0.0 : -0.10
        }

        // Subtle saturation lift if image still looks slightly muted after LUT
        var saturation = 1.0
        if dominantScene != .night && meanSat < 0.19 {
            saturation = min(1.16, 1.0 + (0.21 - meanSat) * 0.9)
        } else if meanSat > 0.56 {
            saturation = max(0.92, 1.0 - (meanSat - 0.56) * 0.35)
        }

        // Gentle gray-world auto white balance (skipped on sunsets so golden warmth stays untouched!)
        var warmth = 0.0
        if dominantScene != .sunset && dominantScene != .night {
            let imbalance = bMean - rMean // positive = too cool/blue -> warm up
            if abs(imbalance) > 0.045 {
                warmth = max(-0.32, min(0.32, imbalance * 1.1))
            }
        }

        func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

        return LightingAdjustments(
            exposureEV: round2(exposureEV),
            highlights: round2(highlights),
            shadows: round2(shadows),
            contrast: round2(contrast),
            brightness: 0.0,
            saturation: round2(saturation),
            warmth: round2(warmth),
            isAutoApplied: true,
            autoSceneLabel: dominantScene.rawValue
        )
    }

    /// Computes a normalized luminance histogram from any CGImage (for live preview histogram).
    public static func histogramBins(for image: CGImage, binCount: Int = 48) -> [Double] {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0, binCount > 1 else { return [] }
        let bytesPerRow = w * 4
        var raw = [UInt8](repeating: 0, count: bytesPerRow * h)
        guard let ctx = CGContext(
            data: &raw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return []
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let totalPixels = w * h
        let stride = max(1, totalPixels / 6144)
        var bins = Array(repeating: 0, count: binCount)
        var idx = 0
        while idx < totalPixels {
            let off = idx * 4
            let y = 0.2126 * Double(raw[off]) / 255.0 + 0.7152 * Double(raw[off + 1]) / 255.0 + 0.0722 * Double(raw[off + 2]) / 255.0
            let b = min(binCount - 1, max(0, Int(y * Double(binCount))))
            bins[b] += 1
            idx += stride
        }
        let maxVal = Double(bins.max() ?? 1)
        return bins.map { maxVal > 0 ? Double($0) / maxVal : 0 }
    }
}
