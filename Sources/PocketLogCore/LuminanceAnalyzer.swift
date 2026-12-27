import AVFoundation
import CoreGraphics
import Foundation

/// Lightweight frame-luminance and curve fallback heuristic used only when metadata is ambiguous.
public enum LuminanceAnalyzer {
    public static func analyze(url: URL, maxSamples: Int = 3) async -> LuminanceMetrics? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return nil }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        let fractions: [Double] = maxSamples == 1 ? [0.5] : [0.2, 0.5, 0.8]
        var lumaSamples: [Double] = []
        var satSum: Double = 0
        var satCount: Int = 0
        var cbValues: [Double] = []
        var crValues: [Double] = []
        var bins = Array(repeating: 0, count: 32)
        var framesAnalyzed = 0

        for frac in fractions.prefix(maxSamples) {
            let time = CMTime(seconds: max(0, min(seconds - 0.05, seconds * frac)), preferredTimescale: 600)
            guard let cgImage = try? await generator.image(at: time).image else { continue }
            guard let sampled = extractStats(from: cgImage) else { continue }

            framesAnalyzed += 1
            lumaSamples.append(contentsOf: sampled.luma)
            satSum += sampled.satSum
            satCount += sampled.pixelCount
            cbValues.append(contentsOf: sampled.cbSample)
            crValues.append(contentsOf: sampled.crSample)
            for i in 0..<32 {
                bins[i] += sampled.bins[i]
            }
        }

        guard framesAnalyzed > 0, !lumaSamples.isEmpty else { return nil }

        lumaSamples.sort()
        func percentile(_ p: Double) -> Double {
            let idx = Int((Double(lumaSamples.count - 1) * p).rounded())
            return lumaSamples[max(0, min(lumaSamples.count - 1, idx))]
        }

        let p02 = percentile(0.02)
        let p10 = percentile(0.10)
        let p50 = percentile(0.50)
        let p90 = percentile(0.90)
        let p98 = percentile(0.98)
        let meanSat = satCount > 0 ? satSum / Double(satCount) : 0
        let chromaStd = (stdDev(cbValues) + stdDev(crValues)) / 2.0
        let shadowLift = p50 > 0.01 ? min(1.0, p02 / p50) : 0
        let highlightHeadroom = max(0, 1.0 - p98)

        let maxBin = Double(bins.max() ?? 1)
        let normalizedBins = bins.map { maxBin > 0 ? Double($0) / maxBin : 0 }

        return LuminanceMetrics(
            p02: p02,
            p10: p10,
            p50: p50,
            p90: p90,
            p98: p98,
            meanSaturation: meanSat,
            chromaStdDev: chromaStd,
            shadowLiftRatio: shadowLift,
            highlightHeadroom: highlightHeadroom,
            sampledFrameCount: framesAnalyzed,
            histogramBins: normalizedBins
        )
    }

    private struct FrameStats {
        let luma: [Double]
        let satSum: Double
        let pixelCount: Int
        let cbSample: [Double]
        let crSample: [Double]
        let bins: [Int]
    }

    private static func extractStats(from image: CGImage) -> FrameStats? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var raw = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
            data: &raw,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let stride = max(1, (width * height) / 4096)
        var luma: [Double] = []
        luma.reserveCapacity(4096)
        var cbSample: [Double] = []
        var crSample: [Double] = []
        var bins = Array(repeating: 0, count: 32)
        var satSum: Double = 0
        var count = 0

        var pixelIndex = 0
        let totalPixels = width * height
        while pixelIndex < totalPixels {
            let offset = pixelIndex * bytesPerPixel
            let r = Double(raw[offset]) / 255.0
            let g = Double(raw[offset + 1]) / 255.0
            let b = Double(raw[offset + 2]) / 255.0

            // BT.709 luma approximation for curve shape comparison
            let y = max(0, min(1, 0.2126 * r + 0.7152 * g + 0.0722 * b))
            luma.append(y)
            let binIdx = min(31, max(0, Int(y * 31.999)))
            bins[binIdx] += 1

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0.0001 ? (maxC - minC) / maxC : 0
            satSum += sat

            let cb = -0.1146 * r - 0.3854 * g + 0.5 * b
            let cr = 0.5 * r - 0.4542 * g - 0.0458 * b
            cbSample.append(cb)
            crSample.append(cr)

            count += 1
            pixelIndex += stride
        }

        return FrameStats(
            luma: luma,
            satSum: satSum,
            pixelCount: count,
            cbSample: cbSample,
            crSample: crSample,
            bins: bins
        )
    }

    private static func stdDev(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count - 1)
        return sqrt(variance)
    }
}
