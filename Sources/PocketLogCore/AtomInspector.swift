import CoreGraphics
import Foundation
import ImageIO

/// Lightweight, pure-Swift ISO BMFF (MP4/MOV) atom inspector.
/// Extracts container atoms, `colr` (`nclx`/`nclc`), DJI maker notes (`djmd`, `dbgi`, `udta`, `meta`, `uuid`/XMP),
/// and QuickTime string metadata directly without external tools.
public struct AtomInspectionReport: Sendable, Equatable {
    public var atomNames: [String] = []
    public var colorPrimariesCode: UInt16?
    public var transferCharacteristicsCode: UInt16?
    public var matrixCoefficientsCode: UInt16?
    public var isFullRange: Bool?
    public var rawStrings: [String] = []
    public var djiAtomsFound: [String] = []
    public var hasXMP: Bool = false

    public var colorPrimariesName: String? {
        guard let code = colorPrimariesCode else { return nil }
        return Self.isoPrimariesName(code)
    }

    public var transferCharacteristicsName: String? {
        guard let code = transferCharacteristicsCode else { return nil }
        return Self.isoTransferName(code)
    }

    public var matrixCoefficientsName: String? {
        guard let code = matrixCoefficientsCode else { return nil }
        return Self.isoMatrixName(code)
    }

    public static func isoPrimariesName(_ code: UInt16) -> String {
        switch code {
        case 1: return "bt709"
        case 4: return "bt470m"
        case 5: return "bt470bg"
        case 6: return "smpte170m"
        case 9: return "bt2020"
        case 12: return "smpte432"
        default: return "code(\(code))"
        }
    }

    public static func isoTransferName(_ code: UInt16) -> String {
        switch code {
        case 1: return "bt709"
        case 6: return "smpte170m"
        case 13: return "iec61966-2-1"
        case 14: return "bt2020-10"
        case 15: return "bt2020-12"
        case 16: return "smpte2084"
        case 18: return "arib-std-b67"
        default: return "code(\(code))"
        }
    }

    public static func isoMatrixName(_ code: UInt16) -> String {
        switch code {
        case 0: return "rgb"
        case 1: return "bt709"
        case 5: return "bt470bg"
        case 6: return "smpte170m"
        case 9: return "bt2020nc"
        case 10: return "bt2020c"
        default: return "code(\(code))"
        }
    }
}

public enum AtomInspector {
    private static let containerAtoms: Set<String> = [
        "moov", "trak", "mdia", "minf", "stbl", "udta", "meta", "ilst", "dinf", "edts"
    ]

    private static let textSearchKeywords = [
        "d-log2", "d-log 2", "dlog2", "dlog_2", "d-log", "dlog",
        "pocket 4", "pocket4", "osmo pocket", "dji", "rec709", "rec.709",
        "colormode", "color_mode", "color profile", "gamma", "lut",
        "bt2020", "bt709", "d-cinelike", "hlg"
    ]

    /// Reads top-level and `moov`-hierarchy MP4/MOV atoms safely without loading media payloads (`mdat`) into memory.
    public static func inspect(url: URL) -> AtomInspectionReport {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return AtomInspectionReport()
        }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 8 else { return AtomInspectionReport() }

        var report = AtomInspectionReport()
        var seenAtoms = Set<String>()
        parseRange(handle: handle, start: 0, end: fileSize, depth: 0, report: &report, seenAtoms: &seenAtoms)
        report.atomNames = Array(seenAtoms).sorted()
        return report
    }

    /// Ultra-fast (<2 ms) extractor for DJI's embedded `covr` JPEG thumbnail inside `moov/udta/meta/ilst/covr/data`.
    /// Never touches the `mdat` HEVC video payload, so browsing 170+ 4K clips at key-repeat speed is instantaneous.
    public static func extractEmbeddedCoverImage(url: URL) -> CGImage? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 16 else { return nil }

        guard let jpegData = findCoverJPEGData(handle: handle, start: 0, end: fileSize, depth: 0) else {
            return nil
        }

        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func findCoverJPEGData(handle: FileHandle, start: UInt64, end: UInt64, depth: Int) -> Data? {
        guard depth <= 8 else { return nil }
        var offset = start
        var iterations = 0

        while offset + 8 <= end && iterations < 512 {
            iterations += 1
            do {
                try handle.seek(toOffset: offset)
                guard let header = try handle.read(upToCount: 8), header.count == 8 else { break }
                var size = UInt64(readUInt32BE(header, at: 0))
                let type = fourCC(header, at: 4)
                var headerSize: UInt64 = 8

                if size == 1 {
                    guard let ext = try handle.read(upToCount: 8), ext.count == 8 else { break }
                    size = readUInt64BE(ext, at: 0)
                    headerSize = 16
                } else if size == 0 {
                    size = end - offset
                }
                guard size >= headerSize, offset + size <= end else { break }
                let payloadStart = offset + headerSize
                let payloadEnd = offset + size
                let payloadLen = payloadEnd - payloadStart

                if type == "mdat" {
                    offset = payloadEnd
                    continue
                }

                if type == "covr" && payloadLen > 24 && payloadLen < 4_194_304 {
                    // Search inside `covr` for `data` atom (bounded iterations, overflow-safe)
                    var sub = payloadStart
                    var subIterations = 0
                    while sub + 8 <= payloadEnd && subIterations < 64 {
                        subIterations += 1
                        try handle.seek(toOffset: sub)
                        guard let sh = try handle.read(upToCount: 8), sh.count == 8 else { break }
                        let sSize = UInt64(readUInt32BE(sh, at: 0))
                        let sType = fourCC(sh, at: 4)
                        guard sSize >= 8, sSize <= payloadEnd - sub else { break }
                        if sType == "data" && sSize > 16 {
                            try handle.seek(toOffset: sub + 16)
                            if let img = try handle.read(upToCount: Int(sSize - 16)), img.count >= 4 {
                                // Verify JPEG magic bytes (FF D8) or PNG (89 50)
                                if (img[0] == 0xFF && img[1] == 0xD8) || (img[0] == 0x89 && img[1] == 0x50) {
                                    return img
                                }
                            }
                        }
                        sub += sSize
                    }
                } else if containerAtoms.contains(type) {
                    let childStart = type == "meta" ? min(payloadEnd, payloadStart + 4) : payloadStart
                    if let found = findCoverJPEGData(handle: handle, start: childStart, end: payloadEnd, depth: depth + 1) {
                        return found
                    }
                }

                offset = payloadEnd
            } catch {
                break
            }
        }
        return nil
    }

    /// Parses atoms directly from in-memory bytes (used by unit tests).
    public static func inspect(data: Data) -> AtomInspectionReport {
        var report = AtomInspectionReport()
        var seenAtoms = Set<String>()
        parseMemoryRange(data: data, start: 0, end: data.count, depth: 0, report: &report, seenAtoms: &seenAtoms)
        report.atomNames = Array(seenAtoms).sorted()
        return report
    }

    private static func parseRange(
        handle: FileHandle,
        start: UInt64,
        end: UInt64,
        depth: Int,
        report: inout AtomInspectionReport,
        seenAtoms: inout Set<String>
    ) {
        guard depth <= 8 else { return }
        var offset = start
        var iterations = 0

        while offset + 8 <= end && iterations < 512 {
            iterations += 1
            do {
                try handle.seek(toOffset: offset)
                guard let header = try handle.read(upToCount: 8), header.count == 8 else { break }
                var size = UInt64(readUInt32BE(header, at: 0))
                let type = fourCC(header, at: 4)
                var headerSize: UInt64 = 8

                if size == 1 {
                    guard let ext = try handle.read(upToCount: 8), ext.count == 8 else { break }
                    size = readUInt64BE(ext, at: 0)
                    headerSize = 16
                } else if size == 0 {
                    size = end - offset
                }

                guard size >= headerSize, offset + size <= end else { break }
                let payloadStart = offset + headerSize
                let payloadEnd = offset + size
                let payloadLength = payloadEnd - payloadStart

                seenAtoms.insert(type)

                if type == "djmd" || type == "dbgi" || type == "CAMM" || type == "DJI " {
                    if !report.djiAtomsFound.contains(type) {
                        report.djiAtomsFound.append(type)
                    }
                }

                // Never read large `mdat` video payload bodies
                if type == "mdat" {
                    offset = payloadEnd
                    continue
                }

                if type == "colr" && payloadLength >= 10 && payloadLength <= 1024 {
                    try handle.seek(toOffset: payloadStart)
                    if let payload = try handle.read(upToCount: Int(payloadLength)) {
                        parseColr(payload, report: &report)
                    }
                } else if type == "stsd" && payloadLength >= 16 && payloadLength <= 65_536 {
                    // stsd has 4-byte version/flags + 4-byte entry count before child sample entries
                    parseSampleEntries(handle: handle, start: payloadStart + 8, end: payloadEnd, depth: depth + 1, report: &report, seenAtoms: &seenAtoms)
                } else if type == "uuid" && payloadLength >= 16 && payloadLength <= 1_048_576 {
                    try handle.seek(toOffset: payloadStart)
                    if let payload = try handle.read(upToCount: Int(min(payloadLength, 262_144))) {
                        parseUUID(payload, report: &report)
                    }
                } else if (type == "udta" || type == "meta" || type == "ilst" || type == "djmd" || type == "dbgi" || type == "data" || type == "keys") && payloadLength <= 524_288 {
                    // Scan ASCII/UTF-8 snippets for DJI color mode strings
                    try handle.seek(toOffset: payloadStart)
                    if let payload = try handle.read(upToCount: Int(payloadLength)) {
                        extractRelevantStrings(from: payload, report: &report)
                    }
                    if containerAtoms.contains(type) {
                        let childStart = type == "meta" ? min(payloadEnd, payloadStart + 4) : payloadStart
                        parseRange(handle: handle, start: childStart, end: payloadEnd, depth: depth + 1, report: &report, seenAtoms: &seenAtoms)
                    }
                } else if containerAtoms.contains(type) {
                    let childStart = type == "meta" ? min(payloadEnd, payloadStart + 4) : payloadStart
                    parseRange(handle: handle, start: childStart, end: payloadEnd, depth: depth + 1, report: &report, seenAtoms: &seenAtoms)
                }

                offset = payloadEnd
            } catch {
                break
            }
        }
    }

    private static func parseSampleEntries(
        handle: FileHandle,
        start: UInt64,
        end: UInt64,
        depth: Int,
        report: inout AtomInspectionReport,
        seenAtoms: inout Set<String>
    ) {
        var offset = start
        while offset + 8 <= end {
            do {
                try handle.seek(toOffset: offset)
                guard let header = try handle.read(upToCount: 8), header.count == 8 else { break }
                let size = UInt64(readUInt32BE(header, at: 0))
                let type = fourCC(header, at: 4)
                guard size >= 8, offset + size <= end else { break }
                seenAtoms.insert(type)

                // Visual sample entries have 78 bytes of fixed fields after the 8-byte header
                if size > 86 {
                    parseRange(handle: handle, start: offset + 86, end: offset + size, depth: depth + 1, report: &report, seenAtoms: &seenAtoms)
                }
                offset += size
            } catch {
                break
            }
        }
    }

    private static func parseMemoryRange(
        data: Data,
        start: Int,
        end: Int,
        depth: Int,
        report: inout AtomInspectionReport,
        seenAtoms: inout Set<String>
    ) {
        guard depth <= 8 else { return }
        var offset = start
        while offset + 8 <= end {
            let size = Int(readUInt32BE(data, at: offset))
            let type = fourCC(data, at: offset + 4)
            guard size >= 8, offset + size <= end else { break }

            let payloadStart = offset + 8
            let payloadEnd = offset + size
            let payload = data.subdata(in: payloadStart..<payloadEnd)
            seenAtoms.insert(type)

            if type == "djmd" || type == "dbgi" || type == "CAMM" {
                if !report.djiAtomsFound.contains(type) {
                    report.djiAtomsFound.append(type)
                }
            }

            if type == "colr" {
                parseColr(payload, report: &report)
            } else if type == "uuid" {
                parseUUID(payload, report: &report)
            } else if type == "udta" || type == "meta" || type == "ilst" || type == "djmd" || type == "dbgi" || type == "data" {
                extractRelevantStrings(from: payload, report: &report)
                if containerAtoms.contains(type) {
                    let childStart = type == "meta" ? min(payloadEnd, payloadStart + 4) : payloadStart
                    parseMemoryRange(data: data, start: childStart, end: payloadEnd, depth: depth + 1, report: &report, seenAtoms: &seenAtoms)
                }
            } else if containerAtoms.contains(type) {
                let childStart = type == "meta" ? min(payloadEnd, payloadStart + 4) : payloadStart
                parseMemoryRange(data: data, start: childStart, end: payloadEnd, depth: depth + 1, report: &report, seenAtoms: &seenAtoms)
            }

            offset = payloadEnd
        }
    }

    private static func parseColr(_ payload: Data, report: inout AtomInspectionReport) {
        guard payload.count >= 10 else { return }
        let colorType = fourCC(payload, at: 0)
        if colorType == "nclx" || colorType == "nclc" {
            report.colorPrimariesCode = readUInt16BE(payload, at: 4)
            report.transferCharacteristicsCode = readUInt16BE(payload, at: 6)
            report.matrixCoefficientsCode = readUInt16BE(payload, at: 8)
            if colorType == "nclx" && payload.count >= 11 {
                report.isFullRange = (payload[payload.startIndex + 10] & 0x80) != 0
            }
        }
    }

    private static func parseUUID(_ payload: Data, report: inout AtomInspectionReport) {
        // Adobe XMP UUID: BE7ACFCB-97A9-42E8-9C71-999491E3AFAC
        let xmpUUID: [UInt8] = [0xBE, 0x7A, 0xCF, 0xCB, 0x97, 0xA9, 0x42, 0xE8, 0x9C, 0x71, 0x99, 0x94, 0x91, 0xE3, 0xAF, 0xAC]
        guard payload.count >= 16 else { return }
        let prefix = Array(payload.prefix(16))
        if prefix == xmpUUID {
            report.hasXMP = true
            extractRelevantStrings(from: payload.dropFirst(16), report: &report)
        }
    }

    private static func extractRelevantStrings(from data: Data, report: inout AtomInspectionReport) {
        guard !data.isEmpty else { return }
        var current = Data()
        var candidates: [String] = []

        func flush() {
            guard current.count >= 3, current.count <= 256,
                  let text = String(data: current, encoding: .utf8) else {
                current.removeAll(keepingCapacity: true)
                return
            }
            let lower = text.lowercased()
            if textSearchKeywords.contains(where: { lower.contains($0) }) {
                candidates.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            current.removeAll(keepingCapacity: true)
        }

        for byte in data {
            if (0x20...0x7E).contains(byte) {
                current.append(byte)
            } else {
                flush()
            }
        }
        flush()

        for s in candidates where !report.rawStrings.contains(s) && report.rawStrings.count < 40 {
            report.rawStrings.append(s)
        }
    }

    private static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        let idx = data.startIndex + offset
        return (UInt16(data[idx]) << 8) | UInt16(data[idx + 1])
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let idx = data.startIndex + offset
        return (UInt32(data[idx]) << 24)
            | (UInt32(data[idx + 1]) << 16)
            | (UInt32(data[idx + 2]) << 8)
            | UInt32(data[idx + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let high = UInt64(readUInt32BE(data, at: offset))
        let low = UInt64(readUInt32BE(data, at: offset + 4))
        return (high << 32) | low
    }

    private static func fourCC(_ data: Data, at offset: Int) -> String {
        let idx = data.startIndex + offset
        let bytes = [data[idx], data[idx + 1], data[idx + 2], data[idx + 3]]
        return String(bytes: bytes, encoding: .isoLatin1) ?? "????"
    }
}
