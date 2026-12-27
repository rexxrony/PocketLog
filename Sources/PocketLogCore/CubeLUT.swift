import CryptoKit
import Foundation

public enum CubeLUTError: LocalizedError, Sendable, Equatable {
    case fileNotReadable(String)
    case fileTooLarge(Int64)
    case missing3DSize
    case invalid3DSize(Int)
    case invalidDomain
    case entryCountMismatch(expected: Int, actual: Int)
    case malformedTriplet(line: Int, content: String)
    case unsupported1DLUT

    public var errorDescription: String? {
        switch self {
        case .fileNotReadable(let path):
            return "The LUT file couldn't be read at \(path)."
        case .fileTooLarge(let bytes):
            return "This .cube file (\(CopyFormatting.formatBytes(bytes))) exceeds the 64\u{00A0}MB safety limit."
        case .missing3DSize:
            return "This .cube file doesn't declare LUT_3D_SIZE."
        case .invalid3DSize(let size):
            return "LUT_3D_SIZE \(size) is outside the supported range (2–256)."
        case .invalidDomain:
            return "DOMAIN_MIN and DOMAIN_MAX must each contain 3 numeric values."
        case .entryCountMismatch(let expected, let actual):
            return "Expected \(expected) RGB entries, but found \(actual)."
        case .malformedTriplet(let line, let content):
            return "Line \(line) isn't a valid RGB triplet: \"\(content)\"."
        case .unsupported1DLUT:
            return "Only 3D .cube LUTs are supported. Convert 1D LUTs to 3D before loading."
        }
    }
}

/// Validated metadata and float table for an Adobe/Resolve `.cube` 3D LUT.
public struct CubeLUT: Sendable, Equatable {
    public let url: URL
    public let title: String?
    public let size: Int
    public let domainMin: (Float, Float, Float)
    public let domainMax: (Float, Float, Float)
    public let sha256Hex: String
    /// Packed RGBA Float32 cube data suitable for `CIColorCubeWithColorSpace` (R fastest, then G, then B).
    public let rgbaCubeData: Data

    public static func == (lhs: CubeLUT, rhs: CubeLUT) -> Bool {
        lhs.url == rhs.url &&
        lhs.title == rhs.title &&
        lhs.size == rhs.size &&
        lhs.sha256Hex == rhs.sha256Hex &&
        lhs.domainMin.0 == rhs.domainMin.0 &&
        lhs.domainMin.1 == rhs.domainMin.1 &&
        lhs.domainMin.2 == rhs.domainMin.2 &&
        lhs.domainMax.0 == rhs.domainMax.0 &&
        lhs.domainMax.1 == rhs.domainMax.1 &&
        lhs.domainMax.2 == rhs.domainMax.2
    }

    public var baseName: String {
        url.deletingPathExtension().lastPathComponent
    }

    public var entryCount: Int {
        size * size * size
    }

    /// Returns RGBA Float32 cube data guaranteed to fit CoreImage's `CIColorCubeWithColorSpace` limit (max 64³).
    /// When the source LUT is larger (for example, DJI's 65×65×65 D-Log 2 LUT), this trilinearly resamples
    /// a preview-only table while ffmpeg export always uses the full-resolution `.cube` file on disk.
    public func previewCubeData(maxDimension: Int = 33) -> (dimension: Int, data: Data) {
        let clampedMax = max(2, min(64, maxDimension))
        if size <= clampedMax {
            return (size, rgbaCubeData)
        }

        let target = clampedMax
        let srcCount = size
        var out: [Float] = []
        out.reserveCapacity(target * target * target * 4)

        rgbaCubeData.withUnsafeBytes { rawBuffer in
            let src = rawBuffer.bindMemory(to: Float.self)

            func sample(ri: Int, gi: Int, bi: Int, channel: Int) -> Float {
                let idx = ((bi * srcCount + gi) * srcCount + ri) * 4 + channel
                return src[idx]
            }

            let srcMax = Float(srcCount - 1)
            let dstMax = Float(target - 1)

            for bz in 0..<target {
                let fb = (Float(bz) / dstMax) * srcMax
                let b0 = min(srcCount - 1, Int(fb))
                let b1 = min(srcCount - 1, b0 + 1)
                let db = fb - Float(b0)

                for gy in 0..<target {
                    let fg = (Float(gy) / dstMax) * srcMax
                    let g0 = min(srcCount - 1, Int(fg))
                    let g1 = min(srcCount - 1, g0 + 1)
                    let dg = fg - Float(g0)

                    for rx in 0..<target {
                        let fr = (Float(rx) / dstMax) * srcMax
                        let r0 = min(srcCount - 1, Int(fr))
                        let r1 = min(srcCount - 1, r0 + 1)
                        let dr = fr - Float(r0)

                        for ch in 0..<3 {
                            let c000 = sample(ri: r0, gi: g0, bi: b0, channel: ch)
                            let c100 = sample(ri: r1, gi: g0, bi: b0, channel: ch)
                            let c010 = sample(ri: r0, gi: g1, bi: b0, channel: ch)
                            let c110 = sample(ri: r1, gi: g1, bi: b0, channel: ch)
                            let c001 = sample(ri: r0, gi: g0, bi: b1, channel: ch)
                            let c101 = sample(ri: r1, gi: g0, bi: b1, channel: ch)
                            let c011 = sample(ri: r0, gi: g1, bi: b1, channel: ch)
                            let c111 = sample(ri: r1, gi: g1, bi: b1, channel: ch)

                            let c00 = c000 + (c100 - c000) * dr
                            let c10 = c010 + (c110 - c010) * dr
                            let c01 = c001 + (c101 - c001) * dr
                            let c11 = c011 + (c111 - c011) * dr
                            let c0 = c00 + (c10 - c00) * dg
                            let c1 = c01 + (c11 - c01) * dg
                            let val = c0 + (c1 - c0) * db
                            out.append(val)
                        }
                        out.append(1.0)
                    }
                }
            }
        }

        let resampledData = out.withUnsafeBufferPointer { Data(buffer: $0) }
        return (target, resampledData)
    }

    /// Returns a new `CubeLUT` with 32-bit float exposure/lighting adjustments baked directly into
    /// the 3D LUT table. Preserves full LUT resolution (for example, 65×65×65) with zero extra encode passes.
    public func applying(_ adjustments: LightingAdjustments) -> CubeLUT {
        if adjustments.isIdentity { return self }

        let total = entryCount
        var baked = [Float](repeating: 1.0, count: total * 4)

        rgbaCubeData.withUnsafeBytes { rawBuffer in
            let src = rawBuffer.bindMemory(to: Float.self)
            for i in 0..<total {
                let base = i * 4
                let (r, g, b) = adjustments.apply(r: src[base], g: src[base + 1], b: src[base + 2])
                baked[base] = r
                baked[base + 1] = g
                baked[base + 2] = b
                baked[base + 3] = 1.0
            }
        }

        let newData = baked.withUnsafeBufferPointer { Data(buffer: $0) }
        let digest = SHA256.hash(data: newData)
        let newHex = digest.map { String(format: "%02x", $0) }.joined()

        return CubeLUT(
            url: url,
            title: (title ?? baseName) + " [Adjusted]",
            size: size,
            domainMin: domainMin,
            domainMax: domainMax,
            sha256Hex: newHex,
            rgbaCubeData: newData
        )
    }

    /// Writes this LUT to a `.cube` file (used during export when baking lighting adjustments into FFmpeg's single `lut3d` pass).
    public func writeCube(to destinationURL: URL) throws {
        var lines: [String] = []
        lines.reserveCapacity(entryCount + 6)
        if let title, !title.isEmpty {
            lines.append("TITLE \"\(title)\"")
        }
        lines.append("LUT_3D_SIZE \(size)")
        lines.append(String(format: "DOMAIN_MIN %.6f %.6f %.6f", domainMin.0, domainMin.1, domainMin.2))
        lines.append(String(format: "DOMAIN_MAX %.6f %.6f %.6f", domainMax.0, domainMax.1, domainMax.2))
        lines.append("")

        rgbaCubeData.withUnsafeBytes { rawBuffer in
            let src = rawBuffer.bindMemory(to: Float.self)
            for i in 0..<entryCount {
                let base = i * 4
                lines.append(String(format: "%.6f %.6f %.6f", src[base], src[base + 1], src[base + 2]))
            }
        }

        let content = lines.joined(separator: "\n") + "\n"
        try content.write(to: destinationURL, atomically: true, encoding: .utf8)
    }

    /// Maximum `.cube` file size accepted to prevent accidental memory exhaustion (64 MB).
    public static let maxCubeFileBytes: Int64 = 64 * 1024 * 1024

    private static let plutMagic = Data([0x50, 0x4C, 0x55, 0x54]) // "PLUT"

    private static func deriveBundleKey() -> SymmetricKey {
        // Split, masked key material so bundled LUT packs aren't stored as plain-text `.cube` files.
        let s1: [UInt8] = [0x92, 0x4B, 0x17, 0xC8, 0x3D, 0x6A, 0xF1, 0x24]
        let s2: [UInt8] = [0x5E, 0xB3, 0x09, 0x71, 0xA6, 0x84, 0x2F, 0xD5]
        let s3: [UInt8] = [0x33, 0xE7, 0x5C, 0x88, 0x1B, 0x9F, 0x40, 0x62]
        let s4: [UInt8] = [0xC1, 0x0E, 0x76, 0xA9, 0x4D, 0x28, 0xB5, 0xF0]
        var material = Data(capacity: 32)
        for (i, b) in (s1 + s2 + s3 + s4).enumerated() {
            material.append(b ^ UInt8((i * 19 + 0x5A) & 0xFF))
        }
        let hash = SHA256.hash(data: material)
        return SymmetricKey(data: hash)
    }

    /// Compresses and encrypts raw `.cube` bytes into a binary `.plut` pack (`"PLUT"` + AES-256-GCM).
    public static func packToEncryptedBlob(cubeData: Data) throws -> Data {
        let compressed = try (cubeData as NSData).compressed(using: .zlib) as Data
        let sealed = try AES.GCM.seal(compressed, using: deriveBundleKey())
        guard let combined = sealed.combined else {
            throw CubeLUTError.fileNotReadable("Couldn't seal encrypted LUT blob.")
        }
        var out = Data(capacity: plutMagic.count + combined.count)
        out.append(plutMagic)
        out.append(combined)
        return out
    }

    /// Decrypts and decompresses a binary `.plut` pack back into UTF-8 `.cube` bytes.
    public static func unpackEncryptedBlob(_ data: Data) throws -> Data {
        guard data.count > plutMagic.count + 28,
              data.prefix(plutMagic.count) == plutMagic else {
            throw CubeLUTError.fileNotReadable("Invalid .plut header.")
        }
        let payload = data.dropFirst(plutMagic.count)
        let box = try AES.GCM.SealedBox(combined: payload)
        let compressed = try AES.GCM.open(box, using: deriveBundleKey())
        let decompressed = try (compressed as NSData).decompressed(using: .zlib) as Data
        guard Int64(decompressed.count) <= maxCubeFileBytes else {
            throw CubeLUTError.fileTooLarge(Int64(decompressed.count))
        }
        return decompressed
    }

    /// Loads and validates a `.cube` 3D LUT (or encrypted bundled `.plut` pack) from disk.
    public static func load(from url: URL) throws -> CubeLUT {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        if let sizeBytes = attrs?[.size] as? Int64, sizeBytes > maxCubeFileBytes {
            throw CubeLUTError.fileTooLarge(sizeBytes)
        }
        guard let diskData = try? Data(contentsOf: url) else {
            throw CubeLUTError.fileNotReadable(url.path)
        }
        let rawData: Data
        if url.pathExtension.lowercased() == "plut" || diskData.prefix(plutMagic.count) == plutMagic {
            rawData = try unpackEncryptedBlob(diskData)
        } else {
            rawData = diskData
        }
        guard let content = String(data: rawData, encoding: .utf8) ?? String(data: rawData, encoding: .isoLatin1) else {
            throw CubeLUTError.fileNotReadable(url.path)
        }
        let digest = SHA256.hash(data: rawData)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return try parse(content: content, url: url, sha256Hex: hex)
    }

    /// Parses `.cube` text into a validated `CubeLUT`.
    public static func parse(content: String, url: URL, sha256Hex: String = "") throws -> CubeLUT {
        var title: String?
        var lutSize: Int?
        var domainMin: (Float, Float, Float) = (0, 0, 0)
        var domainMax: (Float, Float, Float) = (1, 1, 1)
        var triplets: [Float] = []

        let lines = content.components(separatedBy: .newlines)
        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("TITLE") {
                let remainder = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                title = remainder.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                continue
            }

            if line.hasPrefix("LUT_1D_SIZE") {
                throw CubeLUTError.unsupported1DLUT
            }

            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 2, let parsed = Int(parts[1]) else {
                    throw CubeLUTError.missing3DSize
                }
                guard (2...256).contains(parsed) else {
                    throw CubeLUTError.invalid3DSize(parsed)
                }
                lutSize = parsed
                triplets.reserveCapacity(parsed * parsed * parsed * 4)
                continue
            }

            if line.hasPrefix("DOMAIN_MIN") {
                let parts = line.split(whereSeparator: \.isWhitespace).dropFirst()
                let vals = parts.compactMap { Float($0) }
                guard vals.count == 3 else { throw CubeLUTError.invalidDomain }
                domainMin = (vals[0], vals[1], vals[2])
                continue
            }

            if line.hasPrefix("DOMAIN_MAX") {
                let parts = line.split(whereSeparator: \.isWhitespace).dropFirst()
                let vals = parts.compactMap { Float($0) }
                guard vals.count == 3 else { throw CubeLUTError.invalidDomain }
                domainMax = (vals[0], vals[1], vals[2])
                continue
            }

            if line.hasPrefix("LUT_3D_INPUT_RANGE") || line.hasPrefix("LUT_1D_INPUT_RANGE") {
                continue
            }

            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 3,
                  let r = Float(parts[0]), r.isFinite,
                  let g = Float(parts[1]), g.isFinite,
                  let b = Float(parts[2]), b.isFinite else {
                throw CubeLUTError.malformedTriplet(line: index + 1, content: line)
            }
            triplets.append(r)
            triplets.append(g)
            triplets.append(b)
            triplets.append(1.0)
        }

        guard let size = lutSize else {
            throw CubeLUTError.missing3DSize
        }

        let expectedEntries = size * size * size
        let actualEntries = triplets.count / 4
        guard actualEntries == expectedEntries else {
            throw CubeLUTError.entryCountMismatch(expected: expectedEntries, actual: actualEntries)
        }

        // Compute SHA-256 if not provided
        let hashHex: String
        if !sha256Hex.isEmpty {
            hashHex = sha256Hex
        } else {
            let digest = SHA256.hash(data: Data(content.utf8))
            hashHex = digest.map { String(format: "%02x", $0) }.joined()
        }

        let data = triplets.withUnsafeBufferPointer { buffer in
            Data(buffer: buffer)
        }

        return CubeLUT(
            url: url,
            title: title,
            size: size,
            domainMin: domainMin,
            domainMax: domainMax,
            sha256Hex: hashHex,
            rgbaCubeData: data
        )
    }

    /// Generates a safe neutral identity 3D `.cube` string (useful for tests).
    public static func identityCubeText(size: Int = 2, title: String = "Identity") -> String {
        var lines = ["TITLE \"\(title)\"", "LUT_3D_SIZE \(size)", "DOMAIN_MIN 0.0 0.0 0.0", "DOMAIN_MAX 1.0 1.0 1.0"]
        let denom = Float(max(1, size - 1))
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    lines.append(String(format: "%.6f %.6f %.6f", Float(r) / denom, Float(g) / denom, Float(b) / denom))
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
