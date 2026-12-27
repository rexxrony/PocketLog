import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Metal
import VideoToolbox

public enum MetalExporterError: LocalizedError, Sendable {
    case unavailable(String)
    case sourceMatchesOutput
    case unsupportedFormat(String)
    case failed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): return "GPU exporter unavailable: \(reason)"
        case .sourceMatchesOutput: return "Output path matches the source clip. PocketLog never overwrites originals."
        case .unsupportedFormat(let reason): return "Unsupported input format for GPU export: \(reason)"
        case .failed(let reason): return "GPU export failed: \(reason)"
        case .cancelled: return "Conversion cancelled."
        }
    }
}

/// Zero-copy Apple Silicon GPU + Media Engine video exporter.
///
/// Pipeline:
/// 1. `AVAssetReader` hardware-decodes video (VideoToolbox) into an IOSurface-backed `CVPixelBuffer`.
/// 2. A Metal compute shader runs **exact 32-bit float tetrahedral 3D LUT interpolation** at the full
///    `.cube` resolution (33³, 65³, or any size) directly on GPU with zero CPU RGB conversion.
/// 3. `AVAssetWriter` hardware-encodes ProRes 422 HQ / ProRes 422 (10-bit 4:2:2) or HEVC 10-bit
///    straight from unified memory while stream-copying all audio tracks without re-encoding.
///
/// Any exotic container/codec unsupported by AVFoundation automatically falls back to `FFmpegRunner`.
public final class MetalVideoExporter: @unchecked Sendable {
    public static let shared = MetalVideoExporter()

    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let pipeline422: MTLComputePipelineState?
    private let pipeline420: MTLComputePipelineState?
    private let textureCache: CVMetalTextureCache?
    private let lock = NSLock()
    private var cachedLUTBuffers: [String: MTLBuffer] = [:]
    private var cachedLUTOrder: [String] = []
    private let maxCachedLUTs = 6

    private struct ShaderParams {
        var lutSize: UInt32
        var outWidth: UInt32
        var outHeight: UInt32
        var isFullRangeIn: UInt32
        var inputMatrixMode: UInt32 // 0 = BT.709, 1 = BT.2020
        var is8BitIn: UInt32
        var pad0: UInt32 = 0
        var pad1: UInt32 = 0
        var domainMin: SIMD4<Float>
        var domainInvSpan: SIMD4<Float>
    }

    // Compressed + masked MSL compute shader (avoids plain-text shader source in binary strings).
    // Note: compiling to a .metallib bytecode archive requires full Xcode.
    private static let shaderKey: [UInt8] = [
        0xA7, 0x3C, 0x91, 0x5E, 0xD2, 0x48, 0x6F, 0xB3,
        0x19, 0x84, 0xE5, 0x2A, 0x7D, 0x06, 0xC8, 0x51
    ]

    private static let encodedShaderBytes: [UInt8] = [
        0x4A, 0x7A, 0xC2, 0x6C, 0x75, 0x95, 0xC7, 0x94, 0x4F, 0xCC, 0x62, 0x3A, 0x88, 0x96, 0x6F, 0x53,
        0x9B, 0x1D, 0xFA, 0x59, 0x4C, 0x28, 0x64, 0x74, 0x5F, 0xF6, 0x43, 0xCB, 0xCE, 0xCE, 0xF6, 0x74,
        0xC5, 0x03, 0xBF, 0x4B, 0x1F, 0xA7, 0x7C, 0x99, 0x89, 0x11, 0xB6, 0x25, 0x8D, 0xAE, 0x26, 0x0D,
        0x78, 0x3B, 0xD0, 0xCF, 0xC1, 0x51, 0xD6, 0xA1, 0x9A, 0x11, 0xB4, 0xAD, 0xC5, 0x77, 0x9E, 0x1D,
        0x1A, 0x8B, 0x51, 0x6B, 0x0A, 0xDF, 0xF9, 0x96, 0x9D, 0x68, 0xA0, 0x0C, 0x15, 0x2A, 0x21, 0x64,
        0xE4, 0x96, 0x66, 0x15, 0x1A, 0x7B, 0x10, 0x2F, 0x70, 0xB1, 0x69, 0x72, 0xDD, 0x8E, 0xCE, 0xA6,
        0x3D, 0xAB, 0x98, 0xEA, 0x74, 0x53, 0x5C, 0x7A, 0x0B, 0xE5, 0x4A, 0xEF, 0xE6, 0xBD, 0x7A, 0x3E,
        0x3A, 0x95, 0xB4, 0x31, 0x49, 0x90, 0xA7, 0x66, 0x2C, 0x2D, 0xE1, 0x47, 0x86, 0x31, 0x7A, 0x50,
        0x92, 0x85, 0x10, 0x8C, 0x26, 0xAF, 0x7E, 0x79, 0xD5, 0x33, 0x98, 0x4D, 0xF1, 0x8E, 0x26, 0x46,
        0x90, 0xAE, 0x1A, 0xB8, 0xB5, 0x4C, 0x0C, 0xA2, 0x2D, 0x98, 0xE7, 0x1C, 0xB1, 0x5C, 0xB6, 0x07,
        0xDD, 0x6E, 0x56, 0x9C, 0x51, 0x9D, 0xE2, 0xE5, 0xC3, 0x87, 0x62, 0x22, 0xE5, 0x80, 0xA0, 0xFA,
        0x60, 0x96, 0xF4, 0x53, 0xFE, 0xEA, 0x90, 0xA0, 0x5A, 0xC0, 0x00, 0x4A, 0x4D, 0xC9, 0xE3, 0x7C,
        0x06, 0x5F, 0xE7, 0x6A, 0x97, 0x59, 0x71, 0xC1, 0x9D, 0x1F, 0x11, 0x7D, 0xEA, 0xB4, 0x8C, 0x4A,
        0x05, 0x87, 0x8A, 0x41, 0x88, 0xD3, 0xDA, 0x1C, 0x06, 0xAC, 0x70, 0xAF, 0xE1, 0x9A, 0x6E, 0xC4,
        0xC6, 0x92, 0x03, 0xE2, 0xB6, 0xC1, 0xFC, 0x69, 0x28, 0x84, 0x91, 0x1A, 0xBD, 0x45, 0xFA, 0x9A,
        0xBD, 0x6A, 0x6F, 0x4F, 0xAB, 0x0D, 0x67, 0xB0, 0x45, 0x2F, 0xAB, 0x10, 0x35, 0xC9, 0xFB, 0xAE,
        0xE1, 0x14, 0xA6, 0xA3, 0x9B, 0x1C, 0x07, 0x1F, 0x40, 0x67, 0xEC, 0x3C, 0x59, 0x79, 0xB4, 0x2B,
        0x83, 0xE5, 0xE8, 0x95, 0x5E, 0x4E, 0x8C, 0x2A, 0x7F, 0x8F, 0x45, 0x65, 0x4E, 0xC0, 0x25, 0xA3,
        0xF9, 0xE1, 0xA8, 0x07, 0x30, 0x3F, 0xA3, 0xB3, 0xA4, 0xF2, 0xB2, 0xAD, 0x06, 0x63, 0x55, 0x29,
        0xC4, 0xA5, 0x12, 0x3E, 0x36, 0x60, 0x86, 0x81, 0xE1, 0x9B, 0xFE, 0x65, 0x08, 0xF7, 0x1F, 0xA0,
        0xDA, 0xEF, 0x44, 0x1B, 0xC0, 0x4D, 0xB8, 0x3E, 0x77, 0xE1, 0x41, 0xA8, 0x51, 0xC4, 0x83, 0xB0,
        0x92, 0x7E, 0x18, 0x19, 0x24, 0xE3, 0xC3, 0x71, 0x08, 0x7B, 0xE0, 0xF9, 0x25, 0x9D, 0xEB, 0xEC,
        0x25, 0x8A, 0x4A, 0x25, 0xB6, 0xC7, 0xD7, 0x6F, 0x48, 0x52, 0xF3, 0x86, 0x4C, 0x9C, 0x9F, 0x02,
        0x4C, 0xF3, 0x91, 0xE5, 0xBC, 0xA9, 0x9D, 0xB3, 0xAC, 0xE5, 0xF3, 0x4F, 0x68, 0x46, 0x04, 0x45,
        0x77, 0x1A, 0xC7, 0x97, 0x56, 0xF7, 0x3A, 0xD8, 0x05, 0x73, 0x41, 0xB9, 0xB6, 0x35, 0x9D, 0x8B,
        0xAD, 0x35, 0x6B, 0xC4, 0x97, 0x2B, 0x47, 0x59, 0x65, 0x7E, 0xC7, 0xA2, 0x61, 0x91, 0xBA, 0xB7,
        0xC5, 0x1C, 0xEF, 0x5C, 0x14, 0x27, 0x43, 0x00, 0x45, 0x12, 0xC5, 0xBA, 0x35, 0xA8, 0xE0, 0xE0,
        0x59, 0xDA, 0x12, 0x90, 0xB2, 0xF2, 0xA4, 0x3E, 0x5B, 0x55, 0xCA, 0x0D, 0x4C, 0x4D, 0xFA, 0x22,
        0xC3, 0x39, 0xA4, 0x5E, 0x27, 0xDF, 0x39, 0xB2, 0xB5, 0x4F, 0x01, 0x67, 0x60, 0x4E, 0x77, 0xAE,
        0x8F, 0xC6, 0x9F, 0x0F, 0x94, 0x8F, 0x46, 0x29, 0x1F, 0xDB, 0x75, 0x67, 0xB9, 0x73, 0x7E, 0x61,
        0xFD, 0x5C, 0x9F, 0xD4, 0xE7, 0x71, 0x15, 0x3A, 0xE2, 0xA3, 0x52, 0x62, 0x6B, 0xF4, 0x27, 0x83,
        0x21, 0x63, 0xAE, 0x6C, 0x4E, 0x64, 0x27, 0x00, 0x5A, 0x89, 0xB0, 0x1B, 0x2F, 0xF5, 0x65, 0xA5,
        0x32, 0x2A, 0x85, 0xA0, 0x6D, 0x9D, 0x26, 0x7D, 0xF3, 0xBE, 0x04, 0xEE, 0x08, 0x41, 0x65, 0x02,
        0x50, 0x56, 0x48, 0xBA, 0xDC, 0x7C, 0xC2, 0x64, 0xDB, 0xF1, 0x09, 0x63, 0x25, 0xEF, 0x69, 0x9F,
        0x8D, 0x75, 0x7E, 0x8B, 0x89, 0xB3, 0x83, 0x54, 0x12, 0xDC, 0x07, 0xE5, 0xC0, 0x75, 0xCA, 0x41,
        0x25, 0xCA, 0xF5, 0x78, 0xDE, 0x86, 0xE6, 0x1A, 0x1D, 0x98, 0xE2, 0x17, 0xCD, 0xA7, 0x6A, 0xE3,
        0x83, 0x95, 0xD4, 0xD1, 0x70, 0x1B, 0x0A, 0xE0, 0x97, 0x06, 0xA2, 0x18, 0x88, 0x12, 0x98, 0x81,
        0x8E, 0x7A, 0x30, 0xF6, 0x1D, 0x00, 0xC9, 0x67, 0xB4, 0x60, 0xF2, 0x87, 0x2F, 0xA7, 0x6B, 0x38,
        0x7A, 0xC2, 0x9F, 0x9C, 0xC3, 0xFC, 0x13, 0x38, 0x3F, 0xB1, 0x5A, 0x2F, 0x09, 0xC1, 0x3B, 0x58,
        0x0B, 0xAA, 0x5F, 0x0C, 0x21, 0x6A, 0xFF, 0xD5, 0xD1, 0x86, 0xBC, 0x6F, 0x54, 0x25, 0xFD, 0xAD,
        0x87, 0x20, 0xC1, 0x14, 0x69, 0x16, 0x9C, 0xB9, 0x54, 0x2B, 0xD3, 0x46, 0x04, 0x34, 0x1B, 0xCB,
        0x59, 0xDA, 0x98, 0x0D, 0xF1, 0xA5, 0xB9, 0xD8, 0x0A, 0xF0, 0x80, 0x76, 0xBC, 0x62, 0x62, 0xCA,
        0x91, 0x80, 0xCB, 0x9F, 0xD8, 0x8D, 0x04, 0xD1, 0xCF, 0xC9, 0x32, 0xF5, 0x27, 0x71, 0xA5, 0x43,
        0x4E, 0x62, 0xA1, 0x63, 0x04, 0xAF, 0xAB, 0xFD, 0xA9, 0x20, 0x80, 0x21, 0xB4, 0x03, 0x44, 0x41,
        0x11, 0xF2, 0x80, 0x8D, 0x66, 0xBE, 0x60, 0x6E, 0x8C, 0xA2, 0xBD, 0x17, 0x72, 0x6D, 0x7A, 0x45,
        0x35, 0xF6, 0x4C, 0xDC, 0x0B, 0x7F, 0xDD, 0xD9, 0x41, 0x02, 0x63, 0xA9, 0x9A, 0xEE, 0x21, 0xE4,
        0xA3, 0xC4, 0x0A, 0x3E, 0x08, 0xDF, 0xF1, 0x94, 0xF4, 0xCE, 0xB3, 0x5A, 0x0E, 0x26, 0x2B, 0x22,
        0x34, 0xEB, 0xFD, 0x79, 0xBA, 0xDA, 0xD4, 0x83, 0x50, 0x94, 0xF0, 0x3A, 0x67, 0xFD, 0xEA, 0x3A,
        0x19, 0xEF, 0x32, 0x6D, 0x00, 0xA0, 0x68, 0xE7, 0x94, 0xCF, 0x7D, 0x9C, 0x86, 0xCD, 0xCD, 0x15,
        0x99, 0xFC, 0x20, 0x80, 0xA9, 0xDA, 0x4A, 0xA4, 0xB2, 0xCD, 0xA6, 0xEB, 0xC8, 0x78, 0x33, 0xC2,
        0xD7, 0x9A, 0x3D, 0xFC, 0xA1, 0xB0, 0xC1, 0xEA, 0x51, 0x1F, 0xEA, 0x79, 0xBC, 0xD7, 0x85, 0xE4,
        0xBC, 0xC1, 0x41, 0xE1, 0x0A, 0xB7, 0x9C, 0x04, 0xA0, 0x43, 0x60, 0x67, 0x88, 0x43, 0x13, 0xFC,
        0x36, 0xE9, 0xE6, 0x8C, 0xF7, 0x1C, 0x9C, 0x5F, 0xDD, 0x1F, 0xD5, 0x7C, 0xEE, 0x52, 0xAE, 0xAB,
        0xFB, 0x08, 0x5C, 0x0C, 0x44, 0x36, 0x13, 0x64, 0x30, 0x84, 0xE9, 0x8E, 0x2A, 0x3D, 0x90, 0xC9,
        0xE8, 0x85, 0xE7, 0xF4, 0x4B, 0xBC, 0xE9, 0x87, 0x9C, 0x34, 0xD0, 0x02, 0x09, 0x48, 0x17, 0xAE,
        0x18, 0x90, 0x62, 0x66, 0x12, 0x4C, 0x2C, 0xA8, 0xE3, 0xA1, 0x40, 0x67, 0xF0, 0xCF, 0x53, 0xB5,
        0xC4, 0xF1, 0xB8, 0x11, 0x31, 0x0C, 0xE9, 0xF0, 0x79, 0xD6, 0x1D, 0xC7, 0xAF, 0x77, 0x76, 0x83,
        0x7B, 0x50, 0x72, 0x2F, 0x4F, 0x4F, 0x63, 0x21, 0x25, 0xED, 0xE7, 0xF9, 0xCB, 0x0F, 0x79, 0x80,
        0x4A, 0x7E, 0x7F, 0x7B, 0x83, 0x37, 0x91, 0xC6, 0x93, 0x0F, 0x7A, 0x84, 0x1C, 0x41, 0x37, 0xB5,
        0x44, 0x9D, 0xD9, 0x87, 0xD4, 0x9F, 0xD0, 0x28, 0xC2, 0xB1, 0xF6, 0xA3, 0xB2, 0x31, 0x48, 0xAA,
        0xBC, 0xBB, 0x8B, 0xB5, 0x29, 0x1D, 0xD5, 0x9E, 0x32, 0xA9, 0x23, 0x84, 0xD9, 0xAA, 0xD8, 0x0D,
        0x88, 0x63, 0x37, 0xA7, 0x4C, 0xF1, 0xB8, 0xCD, 0x93, 0xC4, 0x61, 0x22, 0x7E, 0x69, 0x8F, 0x8D,
        0x9A, 0x8B, 0x20, 0xAC, 0x51, 0xE4, 0x7D, 0x84, 0x12, 0xBA, 0x7D, 0x91, 0x62, 0x59, 0xF6, 0xA2,
        0xF5, 0x69, 0x4A, 0x9F, 0xCC, 0xC1, 0xAF, 0x43, 0xA4, 0x99, 0x75, 0x89, 0x80, 0xE6, 0xCA, 0xB5,
        0xD7, 0xF7, 0xCA, 0xAD, 0x9E, 0xDC, 0xD7, 0x64, 0xE6, 0x14, 0x7B, 0x4C, 0x68, 0x2B, 0xA1, 0xD0,
        0x41, 0xB1, 0xFD, 0x34, 0xD0, 0x88, 0x14, 0x9D, 0x8F, 0xBF, 0xA4, 0x21, 0xD1, 0xBB, 0x4A, 0x50,
        0x7B, 0xBC, 0x6D, 0xD1, 0xC0, 0x3C, 0xB7, 0x3A, 0x5B, 0x89, 0xF3, 0xDF, 0xA8, 0xDC, 0x90, 0x0F,
        0xA0, 0x10, 0x3A, 0x40, 0x20, 0x8A, 0x24, 0xE9, 0xEC, 0x93, 0xA6, 0xDC, 0xB9, 0x21, 0xA0, 0x09,
        0x34, 0x8C, 0xAD, 0x39, 0x1B, 0xC7, 0x45, 0x91, 0x4C, 0x74, 0xB3, 0x97, 0x48, 0x65, 0x30, 0xE5,
        0x3D, 0x78, 0xB0, 0xC5, 0x8B, 0x62, 0x96, 0x39, 0x3E, 0x75, 0x56, 0x0E, 0xFC, 0xE5, 0xC8, 0x84,
        0xF6, 0x8F, 0x82, 0x5B, 0x8A, 0x8C, 0xA7, 0x30, 0xE5, 0x1A, 0xB2, 0x9D, 0x38, 0x84, 0x28, 0xAC,
        0x0D, 0x1E, 0xBC, 0xB4, 0xB4, 0x87, 0x98, 0xC0, 0x68, 0xF4, 0x4B, 0xFB, 0xEA, 0x21, 0xE8, 0x87,
        0xA2, 0x60, 0x99, 0xB3, 0x0C, 0x48, 0x42, 0x0E, 0xD9, 0x48, 0x62, 0xAD, 0xD5, 0xE6, 0xD2, 0x08,
        0x9E, 0x2F, 0x5A, 0xD6, 0xF0, 0xB2, 0x26, 0x0A, 0xCE, 0xBC, 0xBD, 0xA9, 0x3B, 0x2F, 0x72, 0x07,
        0x0A, 0x62, 0xE7, 0xFE, 0xB4, 0x34, 0xDB, 0xFC, 0x05, 0x95, 0x16, 0x9E, 0x2E, 0xF4, 0x6B, 0x1E,
        0x15, 0x8A, 0x04, 0xCB, 0x02, 0x9E, 0xB2, 0xBF, 0xB6, 0x1C, 0x61, 0x98, 0x03, 0x12, 0x2B, 0x90,
        0xD8, 0x72, 0xA0, 0x60, 0x4B, 0x2A, 0x5C, 0x38, 0x31, 0x88, 0x6F, 0x97, 0x75, 0xFF, 0x88, 0xEB,
        0x4B, 0xF6, 0x5B, 0xC0, 0x90, 0x96, 0xD4, 0xBF, 0xCF, 0x86, 0xED, 0xD7, 0xF5, 0xF9, 0x9E, 0x19,
        0xB7, 0x9C, 0x88, 0xC8, 0xBB, 0x12, 0x94, 0xB0, 0x73, 0xB9, 0x1A, 0xA4, 0x78, 0xC9, 0xE0, 0x04,
        0x33, 0x3F, 0xE5, 0x8F, 0xE2, 0x57, 0xBA, 0xEC, 0xFD, 0x7E, 0xD8, 0x22, 0xE4, 0x1E, 0x75, 0x6D,
        0xC0, 0x2D, 0x0A, 0x73, 0x24, 0xC2, 0x3C, 0x6C, 0x3C, 0x54, 0xFF, 0x4B, 0x45, 0x1B, 0xA0, 0x15,
        0xEC, 0xDD, 0x8D, 0x53, 0xC6, 0x95, 0x03, 0x0B, 0x35, 0x36, 0x73, 0x19, 0x54, 0x84, 0xF7, 0xFC,
        0x50, 0xC9, 0xF1, 0xCC, 0x35, 0x57, 0xF4, 0xBA, 0x43, 0x26, 0x42, 0x6A, 0x7E, 0x0C, 0xEC, 0xAE,
        0xFD, 0xF7, 0xD4, 0xDC, 0x0C, 0xD7, 0x8F, 0x1B, 0x72, 0xB1, 0x06, 0x6A, 0x42, 0x98, 0x6B, 0x4E,
        0x89, 0xC8, 0xA3, 0x69, 0xB6, 0x32, 0x33, 0x0B, 0x16, 0x87, 0xAD, 0xC4, 0x22, 0x90, 0x12, 0x7B,
        0xBE, 0xF1, 0xFB, 0x1C, 0xB1, 0x4B, 0xEB, 0x0E, 0x86, 0x0C, 0xE7, 0xB8, 0x06, 0x05, 0x06, 0xF1,
        0xCE, 0x18, 0xE8, 0x02, 0x84, 0x5C, 0xC8, 0x7C, 0x20, 0xCD, 0x33, 0x65, 0x09, 0xEA, 0x06, 0x65,
        0x63, 0xCF, 0x22, 0x75, 0x4B, 0xB5, 0x75, 0x6D, 0xE5, 0x8D, 0x92, 0x60, 0xFC, 0x33, 0x09, 0x6F,
        0xF9, 0x6B, 0xDA, 0x6C, 0xF0, 0xBC, 0x05, 0xBA, 0xBF, 0x8F, 0xB8, 0xFD, 0x2F, 0x1F, 0x8E, 0x1C,
        0xCA, 0x73, 0xDE, 0xD7, 0x06, 0x3F, 0x9B, 0xC7, 0x7A, 0xCE, 0x9E, 0x64, 0x7B, 0x71, 0xCB, 0x78,
        0xD1, 0xBD, 0xA2, 0x0D, 0x52, 0xB7, 0x23, 0x3C, 0x19, 0x5A, 0x2E, 0x6A, 0x81, 0x54, 0x55, 0x2A,
        0xFF, 0x13, 0x26, 0x66, 0x09, 0x90, 0xC5, 0xE9, 0x02, 0x8F, 0x3E, 0xB8, 0xEB, 0xD3, 0xF0, 0xC3,
        0x22, 0x75, 0xB4, 0x41, 0x92, 0x99, 0xDF, 0x18, 0xDF, 0x63, 0xE6, 0x1C, 0x2D, 0x57, 0xEC, 0x66,
        0xCB, 0xAF, 0x9C, 0x98, 0x12, 0x38, 0x80, 0x94, 0x93, 0x7E, 0x0C, 0x6C, 0xF8, 0x09, 0xE8, 0xB6,
        0x8A, 0x0A, 0xA3, 0x2D, 0xA4, 0x1F, 0x8E, 0xAC, 0xDA, 0x7D, 0x02, 0x2E, 0xEE, 0x12, 0x17, 0x09,
        0x0F, 0x20, 0x45, 0xAE, 0x6B, 0x59, 0x10, 0xF4, 0xC0, 0xAF, 0x79, 0xDC, 0x99, 0x9D, 0x1A, 0xFB,
        0x99, 0x97, 0x6A, 0x86, 0xB2, 0xB7, 0x56, 0xD0, 0x4D, 0x57, 0x14, 0x89, 0x6F, 0x45, 0xD3, 0x6A,
        0x8C, 0xBD, 0x1F, 0xFD, 0x6B, 0x53, 0xFD, 0x6E, 0xCF, 0x2B, 0xCB, 0xDE, 0xC3, 0x99, 0x3B, 0xD0,
        0xF5, 0xC0, 0xF6, 0x75, 0xB4, 0xBC, 0xB3, 0xEE, 0xAD, 0xDE, 0xBE, 0xC7, 0xDB, 0xAF, 0x91, 0x75,
        0x47, 0x32, 0x32, 0xE4, 0x97, 0xF2, 0xDA, 0xBB, 0x4F, 0x2D, 0xA7, 0xE7, 0x77, 0x18, 0xE1, 0x11,
        0x3C, 0x02, 0xC8, 0x16, 0xCB, 0x7C, 0xDB, 0x9E, 0x75, 0x35, 0xF7, 0x67, 0x82, 0x39, 0xC7, 0xBA,
        0x46, 0x48, 0xAD, 0x0F, 0x44, 0x56, 0x69, 0x49, 0xE6, 0x0F, 0xA7, 0xF6, 0x24, 0x0D, 0x95, 0xC2,
        0x6A, 0x75, 0x5B, 0xCB, 0xA5, 0xFB, 0xDA, 0x8E, 0x1C, 0xEE, 0xBE, 0xE5, 0x3A, 0x9D, 0x2D, 0x10,
        0x1E, 0x57, 0x0A, 0x84, 0x68, 0x77, 0xD7, 0x5A, 0x22, 0xF3, 0x26, 0x59, 0xF6, 0x91, 0xE5, 0x17,
        0x56, 0x9B, 0xB5, 0xA5, 0xAB, 0x51, 0x4C, 0xCA, 0x5F, 0xC7, 0xEE, 0x99, 0xDC, 0xEC, 0xF3, 0xCB,
        0x9A, 0x2C, 0x4D, 0x8C, 0xE6, 0xE4, 0x2D, 0xB5, 0xEE, 0x39, 0xBC, 0x28, 0x62, 0x12, 0xA0, 0x76,
        0x90, 0x20, 0xAD, 0x9C, 0x3B, 0x15, 0x8A, 0x25, 0x87, 0x27, 0x03, 0xF5, 0x24, 0x46, 0x69, 0x5D,
        0x26, 0xEC, 0xE5, 0x20, 0x68, 0xDC, 0x77, 0x72, 0x3C, 0x96, 0xC4, 0x20, 0x53, 0xCB, 0xE2, 0x8F,
        0x51, 0x3F, 0xDA, 0xBC, 0x6F, 0xE2, 0xB8, 0x10, 0x14, 0x69, 0xF5, 0xDA, 0xE3, 0xDA, 0x3C, 0x5A,
        0xA0, 0x58, 0xCC, 0x9D, 0xFA, 0xE1, 0x97, 0xD8, 0x02, 0x67, 0x66, 0xBE, 0xE7, 0xD9, 0xC9, 0x3E,
        0x15, 0xBE, 0x72, 0x93, 0x90, 0xC9, 0xCB, 0x39, 0x15, 0x18, 0x42, 0x8F, 0xE7, 0x00, 0x51, 0xAB,
        0x46, 0xEA, 0x66, 0x0E, 0xDE, 0xA3, 0xC3, 0x4C, 0x58, 0xF9, 0xE5, 0x08, 0xE2, 0xE2, 0x72, 0x63,
        0xD0, 0xD0, 0x02, 0xC5, 0x15, 0x32, 0x86, 0xBF, 0x19, 0xC7, 0xA6, 0x41, 0x64, 0xC8, 0x81, 0xC9,
        0xE8, 0x99, 0x19, 0x8A, 0x8A, 0xBC, 0x13, 0x4B, 0x8D, 0x28, 0x0F, 0xEB, 0xF5, 0xF6, 0x27, 0x7B,
        0x77, 0x4E, 0xF4, 0x36, 0xD1, 0xB0, 0xC4, 0x91, 0x0D, 0x30, 0x89, 0xD3, 0x0A, 0x8E, 0x96, 0xB3,
        0xC2, 0x4A, 0x12, 0x25, 0x2D, 0x90, 0x38, 0xC6, 0x08, 0x0E, 0xF3, 0x9C, 0xE5, 0x0D, 0x7D, 0x42,
        0x82, 0x83, 0x89, 0xAE, 0x67, 0x3D, 0xCA, 0x1C, 0x58, 0xA5, 0x99, 0x7C, 0xED, 0x48, 0x8A, 0x59,
        0xDF, 0x48, 0xC1, 0x58, 0x42, 0x35, 0x84, 0x85, 0x0A, 0x82, 0xCC, 0x5D, 0xE0, 0xA7, 0xFE, 0x08,
        0x20, 0xFC, 0xC8, 0xC7, 0xDE, 0x99, 0xAA, 0x81, 0x7B, 0xA3, 0x2F, 0xA9, 0x70, 0xDB, 0x5D, 0xFD,
        0x8F, 0x21, 0x82, 0x75, 0x9E, 0xF8, 0x21, 0xCA, 0x8E, 0x15, 0xF8, 0xD7, 0xED, 0x3B, 0x3C, 0x9E,
        0xD8, 0xA2
    ]

    private static func decodeShaderSource() -> String? {
        var inflated = Data(capacity: encodedShaderBytes.count)
        for (i, b) in encodedShaderBytes.enumerated() {
            let mask = shaderKey[i % shaderKey.count] ^ UInt8((i * 31) & 0xFF)
            inflated.append(b ^ mask)
        }
        guard let raw = try? (inflated as NSData).decompressed(using: .zlib) as Data else {
            return nil
        }
        return String(data: raw, encoding: .utf8)
    }

    private init() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue(),
              let msl = Self.decodeShaderSource(),
              let lib = try? dev.makeLibrary(source: msl, options: nil),
              let fn422 = lib.makeFunction(name: "lut3d_to_p210"),
              let fn420 = lib.makeFunction(name: "lut3d_to_p010"),
              let p422 = try? dev.makeComputePipelineState(function: fn422),
              let p420 = try? dev.makeComputePipelineState(function: fn420) else {
            self.device = nil
            self.commandQueue = nil
            self.pipeline422 = nil
            self.pipeline420 = nil
            self.textureCache = nil
            return
        }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, dev, nil, &cache)
        self.device = dev
        self.commandQueue = queue
        self.pipeline422 = p422
        self.pipeline420 = p420
        self.textureCache = cache
    }

    public var isAvailable: Bool {
        device != nil && commandQueue != nil && pipeline422 != nil && pipeline420 != nil && textureCache != nil
    }

    /// Returns a human-readable audit log descriptor for the GPU export path.
    public static func auditDescription(lutSize: Int, codec: OutputCodec) -> String {
        "metal-videotoolbox-lut3d (tetrahedral, \(lutSize)³, \(codec.rawValue), audio=copy)"
    }

    /// Overflow-safe validation ensuring GPU LUT buffer matches `size³ * sizeof(float4)`.
    static func isValidLUTLayout(size: Int, byteCount: Int) -> Bool {
        guard size >= 2, size <= 129 else { return false }
        let (sq, o1) = size.multipliedReportingOverflow(by: size)
        guard !o1 else { return false }
        let (cube, o2) = sq.multipliedReportingOverflow(by: size)
        guard !o2 else { return false }
        let (expectedBytes, o3) = cube.multipliedReportingOverflow(by: 4 * MemoryLayout<Float>.size)
        guard !o3 else { return false }
        return byteCount >= expectedBytes
    }

    private func lutBuffer(for lut: CubeLUT) throws -> MTLBuffer {
        guard let device else { throw MetalExporterError.unavailable("No Metal device.") }
        guard Self.isValidLUTLayout(size: lut.size, byteCount: lut.rgbaCubeData.count) else {
            throw MetalExporterError.failed("LUT dimensions don't match buffer size.")
        }
        lock.lock()
        if let existing = cachedLUTBuffers[lut.sha256Hex] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        guard let buffer = lut.rgbaCubeData.withUnsafeBytes({ raw -> MTLBuffer? in
            guard let base = raw.baseAddress, raw.count > 0 else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }) else {
            throw MetalExporterError.failed("Couldn't upload LUT buffer to GPU.")
        }

        lock.lock()
        cachedLUTBuffers[lut.sha256Hex] = buffer
        cachedLUTOrder.append(lut.sha256Hex)
        while cachedLUTOrder.count > maxCachedLUTs {
            let evicted = cachedLUTOrder.removeFirst()
            cachedLUTBuffers.removeValue(forKey: evicted)
        }
        lock.unlock()
        return buffer
    }

    /// Converts a video file with exact full-resolution tetrahedral 3D LUT interpolation on GPU
    /// and hardware ProRes / HEVC VideoToolbox encoding.
    public func export(
        sourceURL: URL,
        outputURL: URL,
        lut: CubeLUT,
        settings: ExportSettings,
        technical: VideoTechnicalInfo? = nil,
        durationSeconds: Double? = nil,
        gradedProfile: LogProfile? = nil,
        onProgress: @escaping @Sendable (FFmpegProgressSnapshot) -> Void
    ) async throws {
        guard let device, let commandQueue, let pipeline422, let pipeline420, let textureCache else {
            throw MetalExporterError.unavailable("Metal pipeline not initialized.")
        }

        let canonicalSource = sourceURL.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalOutput = outputURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard canonicalSource != canonicalOutput else {
            throw MetalExporterError.sourceMatchesOutput
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            try? fm.removeItem(at: outputURL)
        }

        let asset = AVURLAsset(url: sourceURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw MetalExporterError.unsupportedFormat("No video track found.")
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let naturalTimeScale = try await videoTrack.load(.naturalTimeScale)
        let formatDescriptions = try await videoTrack.load(.formatDescriptions)
        var metadata = ((try? await asset.load(.metadata)) ?? []).filter { item in
            if item.commonKey == .commonKeyArtwork { return false }
            if let keyStr = item.key as? String {
                let lower = keyStr.lowercased()
                if lower == "covr" || lower == "com.pocketlog.gradedprofile" { return false }
            }
            return true
        }
        if let gradedProfile, gradedProfile == .dLog2 || gradedProfile == .dLog {
            let token = gradedProfile.tokenValue
            let tagItem = AVMutableMetadataItem()
            tagItem.keySpace = .quickTimeMetadata
            tagItem.key = "com.pocketlog.gradedProfile" as NSString
            tagItem.value = token as NSString
            tagItem.dataType = kCMMetadataBaseDataType_UTF8 as String
            metadata.append(tagItem)

            let descItem = AVMutableMetadataItem()
            descItem.keySpace = .common
            descItem.key = AVMetadataKey.commonKeyDescription as NSString
            descItem.value = "PocketLog Graded (\(token))" as NSString
            metadata.append(descItem)

            let swItem = AVMutableMetadataItem()
            swItem.keySpace = .common
            swItem.key = AVMetadataKey.commonKeySoftware as NSString
            swItem.value = "PocketLog" as NSString
            metadata.append(swItem)
        }

        let width = Int(naturalSize.width.rounded())
        let height = Int(naturalSize.height.rounded())
        guard width > 0, height > 0 else {
            throw MetalExporterError.unsupportedFormat("Invalid video dimensions.")
        }

        // Determine input bit depth, range, and matrix cleanly from format description & metadata
        let (is8BitIn, isFullRangeIn, isBT2020In) = Self.detectInputColorFormat(
            formatDescription: formatDescriptions.first,
            technical: technical
        )

        let inputPixelFormat: OSType
        switch (is8BitIn, isFullRangeIn) {
        case (false, false): inputPixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case (false, true):  inputPixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        case (true, false):  inputPixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case (true, true):   inputPixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }

        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: inputPixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else {
            throw MetalExporterError.unsupportedFormat("Couldn't attach video reader.")
        }
        reader.add(videoOut)

        // Passthrough every audio track without re-encoding
        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        let fileType: AVFileType = settings.codec == .hevc10Bit ? .mp4 : .mov
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = true
        if !metadata.isEmpty {
            writer.metadata = metadata
        }

        let colorProps = Self.outputColorProperties(policy: settings.colorTagPolicy, technical: technical)
        let is420Output = (settings.codec == .hevc10Bit)
        let outputPixelFormat: OSType = is420Output
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange

        let videoSettings: [String: Any]
        switch settings.codec {
        case .proRes422HQ:
            videoSettings = [
                AVVideoCodecKey: AVVideoCodecType.proRes422HQ,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: colorProps
            ]
        case .proRes422:
            videoSettings = [
                AVVideoCodecKey: AVVideoCodecType.proRes422,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: colorProps
            ]
        case .hevc10Bit:
            let bitrateMbps = max(20, min(400, settings.hevcBitrateMbps))
            videoSettings = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: colorProps,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrateMbps * 1_000_000,
                    AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String
                ]
            ]
        }

        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoIn.expectsMediaDataInRealTime = false
        videoIn.transform = preferredTransform
        if naturalTimeScale > 0 {
            videoIn.mediaTimeScale = naturalTimeScale
        }
        guard writer.canAdd(videoIn) else {
            throw MetalExporterError.unsupportedFormat("Couldn't attach video writer.")
        }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoIn,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: outputPixelFormat,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
        )
        writer.add(videoIn)

        for track in audioTracks {
            let fmtDesc = try await track.load(.formatDescriptions).first
            let aOut = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: fmtDesc)
            aIn.expectsMediaDataInRealTime = false
            if reader.canAdd(aOut), writer.canAdd(aIn) {
                reader.add(aOut)
                writer.add(aIn)
                audioPairs.append((aOut, aIn))
            }
        }

        let lutBuf = try lutBuffer(for: lut)
        let dMin = SIMD4<Float>(lut.domainMin.0, lut.domainMin.1, lut.domainMin.2, 0)
        let spanX = max(1e-6, lut.domainMax.0 - lut.domainMin.0)
        let spanY = max(1e-6, lut.domainMax.1 - lut.domainMin.1)
        let spanZ = max(1e-6, lut.domainMax.2 - lut.domainMin.2)
        let shaderParams = ShaderParams(
            lutSize: UInt32(lut.size),
            outWidth: UInt32(width),
            outHeight: UInt32(height),
            isFullRangeIn: isFullRangeIn ? 1 : 0,
            inputMatrixMode: isBT2020In ? 1 : 0,
            is8BitIn: is8BitIn ? 1 : 0,
            domainMin: dMin,
            domainInvSpan: SIMD4<Float>(1 / spanX, 1 / spanY, 1 / spanZ, 0)
        )

        guard reader.startReading() else {
            throw MetalExporterError.failed(reader.error?.localizedDescription ?? "Reader failed to start.")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw MetalExporterError.failed(writer.error?.localizedDescription ?? "Writer failed to start.")
        }

        let duration: Double
        if let durationSeconds {
            duration = durationSeconds
        } else {
            let loadedDur = try await asset.load(.duration)
            duration = CMTimeGetSeconds(loadedDur)
        }
        let safeDuration = (duration.isFinite && duration > 0) ? duration : 0
        let firstPrimaries = colorProps[AVVideoColorPrimariesKey] as? String ?? AVVideoColorPrimaries_ITU_R_709_2
        let firstTransfer = colorProps[AVVideoTransferFunctionKey] as? String ?? AVVideoTransferFunction_ITU_R_709_2
        let firstMatrix = colorProps[AVVideoYCbCrMatrixKey] as? String ?? AVVideoYCbCrMatrix_ITU_R_709_2

        // Wait for the very first video frame so startSession matches exact source start PTS.
        guard let firstSample = videoOut.copyNextSampleBuffer() else {
            reader.cancelReading()
            writer.cancelWriting()
            try? fm.removeItem(at: outputURL)
            throw MetalExporterError.failed(reader.error?.localizedDescription ?? "No video frames decoded.")
        }
        let firstPTS = CMSampleBufferGetPresentationTimeStamp(firstSample)
        writer.startSession(atSourceTime: firstPTS.isValid ? firstPTS : .zero)

        let pipeline = is420Output ? pipeline420 : pipeline422
        let yFormat: MTLPixelFormat = is8BitIn ? .r8Unorm : .r16Unorm
        let uvFormat: MTLPixelFormat = is8BitIn ? .rg8Unorm : .rg16Unorm
        let startWall = CFAbsoluteTimeGetCurrent()
        let outUVHeight = is420Output ? (height + 1) / 2 : height
        let gridSize = is420Output
            ? MTLSize(width: ((width + 1) / 2 + 15) / 16, height: ((height + 1) / 2 + 15) / 16, depth: 1)
            : MTLSize(width: ((width + 1) / 2 + 15) / 16, height: (height + 15) / 16, depth: 1)
        let tgSize = MTLSize(width: 16, height: 16, depth: 1)
        let cancelFlag = CancelFlag()
        let errorBox = ErrorBox()
        let pendingFrame = FirstSampleBox(sample: firstSample)
        let progressState = ProgressState(startWall: startWall)
        let videoBox = VideoPumpBox(
            readerOutput: videoOut,
            writerInput: videoIn,
            adaptor: adaptor,
            writer: writer,
            textureCache: textureCache,
            commandQueue: commandQueue,
            pipeline: pipeline,
            lutBuffer: lutBuf
        )
        let audioBoxes = audioPairs.map { AudioPumpBox(readerOutput: $0.0, writerInput: $0.1) }
        _ = device // retain

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let group = DispatchGroup()
                group.enter()
                let vQueue = DispatchQueue(label: "pocketlog.metal.video", qos: .userInitiated)

                videoBox.writerInput.requestMediaDataWhenReady(on: vQueue) {
                    while videoBox.writerInput.isReadyForMoreMediaData {
                        if cancelFlag.isCancelled {
                            videoBox.writerInput.markAsFinished()
                            group.leave()
                            return
                        }

                        guard let sample = pendingFrame.take() ?? videoBox.readerOutput.copyNextSampleBuffer() else {
                            videoBox.writerInput.markAsFinished()
                            group.leave()
                            return
                        }

                        autoreleasepool {
                            guard let inPB = CMSampleBufferGetImageBuffer(sample),
                                  let pool = videoBox.adaptor.pixelBufferPool else {
                                return
                            }
                            let pts = CMSampleBufferGetPresentationTimeStamp(sample)

                            var outPBOpt: CVPixelBuffer?
                            let poolStatus = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPBOpt)
                            guard poolStatus == kCVReturnSuccess, let outPB = outPBOpt else {
                                errorBox.set(MetalExporterError.failed("Couldn't allocate output frame buffer."))
                                cancelFlag.cancel()
                                return
                            }

                            CVBufferSetAttachment(outPB, kCVImageBufferColorPrimariesKey, firstPrimaries as CFTypeRef, .shouldPropagate)
                            CVBufferSetAttachment(outPB, kCVImageBufferTransferFunctionKey, firstTransfer as CFTypeRef, .shouldPropagate)
                            CVBufferSetAttachment(outPB, kCVImageBufferYCbCrMatrixKey, firstMatrix as CFTypeRef, .shouldPropagate)

                            var inYRef: CVMetalTexture?
                            var inUVRef: CVMetalTexture?
                            var outYRef: CVMetalTexture?
                            var outUVRef: CVMetalTexture?
                            let inW = CVPixelBufferGetWidth(inPB)
                            let inH = CVPixelBufferGetHeight(inPB)

                            CVMetalTextureCacheCreateTextureFromImage(nil, videoBox.textureCache, inPB, nil, yFormat, inW, inH, 0, &inYRef)
                            CVMetalTextureCacheCreateTextureFromImage(nil, videoBox.textureCache, inPB, nil, uvFormat, (inW + 1) / 2, (inH + 1) / 2, 1, &inUVRef)
                            CVMetalTextureCacheCreateTextureFromImage(nil, videoBox.textureCache, outPB, nil, .r16Unorm, width, height, 0, &outYRef)
                            CVMetalTextureCacheCreateTextureFromImage(nil, videoBox.textureCache, outPB, nil, .rg16Unorm, (width + 1) / 2, outUVHeight, 1, &outUVRef)

                            guard let inY = inYRef.flatMap(CVMetalTextureGetTexture),
                                  let inUV = inUVRef.flatMap(CVMetalTextureGetTexture),
                                  let outY = outYRef.flatMap(CVMetalTextureGetTexture),
                                  let outUV = outUVRef.flatMap(CVMetalTextureGetTexture),
                                  let cmd = videoBox.commandQueue.makeCommandBuffer(),
                                  let enc = cmd.makeComputeCommandEncoder() else {
                                errorBox.set(MetalExporterError.failed("Couldn't create GPU texture bindings."))
                                cancelFlag.cancel()
                                return
                            }

                            var localParams = shaderParams
                            enc.setComputePipelineState(videoBox.pipeline)
                            enc.setTexture(inY, index: 0)
                            enc.setTexture(inUV, index: 1)
                            enc.setTexture(outY, index: 2)
                            enc.setTexture(outUV, index: 3)
                            enc.setBuffer(videoBox.lutBuffer, offset: 0, index: 0)
                            enc.setBytes(&localParams, length: MemoryLayout<ShaderParams>.size, index: 1)
                            enc.dispatchThreadgroups(gridSize, threadsPerThreadgroup: tgSize)
                            enc.endEncoding()
                            cmd.commit()
                            cmd.waitUntilCompleted()

                            if !videoBox.adaptor.append(outPB, withPresentationTime: pts) {
                                errorBox.set(MetalExporterError.failed(videoBox.writer.error?.localizedDescription ?? "Writer rejected frame."))
                                cancelFlag.cancel()
                                return
                            }

                            let outSec = max(0, CMTimeGetSeconds(pts) - (firstPTS.isValid ? CMTimeGetSeconds(firstPTS) : 0))
                            if let snapshot = progressState.recordFrame(outTimeSeconds: outSec, durationSeconds: safeDuration) {
                                onProgress(snapshot)
                            }
                        }
                    }
                }

                for (idx, audioBox) in audioBoxes.enumerated() {
                    group.enter()
                    let aQueue = DispatchQueue(label: "pocketlog.metal.audio.\(idx)", qos: .userInitiated)
                    audioBox.writerInput.requestMediaDataWhenReady(on: aQueue) {
                        while audioBox.writerInput.isReadyForMoreMediaData {
                            if cancelFlag.isCancelled {
                                audioBox.writerInput.markAsFinished()
                                group.leave()
                                return
                            }
                            guard let sample = audioBox.readerOutput.copyNextSampleBuffer() else {
                                audioBox.writerInput.markAsFinished()
                                group.leave()
                                return
                            }
                            if !audioBox.writerInput.append(sample) {
                                audioBox.writerInput.markAsFinished()
                                group.leave()
                                return
                            }
                        }
                    }
                }

                group.notify(queue: .global(qos: .userInitiated)) {
                    continuation.resume()
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }

        if Task.isCancelled || cancelFlag.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            try? fm.removeItem(at: outputURL)
            if let err = errorBox.get() {
                throw err
            }
            throw MetalExporterError.cancelled
        }

        await writer.finishWriting()
        CVMetalTextureCacheFlush(textureCache, 0)

        if writer.status != .completed {
            try? fm.removeItem(at: outputURL)
            throw MetalExporterError.failed(writer.error?.localizedDescription ?? "Writer ended with status \(writer.status.rawValue).")
        }

        onProgress(FFmpegProgressSnapshot(
            progress: 1.0,
            speed: nil,
            fps: nil,
            outTimeSeconds: safeDuration,
            etaSeconds: 0
        ))
    }

    private static func detectInputColorFormat(
        formatDescription: CMFormatDescription?,
        technical: VideoTechnicalInfo?
    ) -> (is8Bit: Bool, isFullRange: Bool, isBT2020: Bool) {
        let is8Bit: Bool
        if let bd = technical?.bitDepth {
            is8Bit = bd <= 8
        } else if let desc = formatDescription {
            let sub = CMFormatDescriptionGetMediaSubType(desc)
            // Main10 HEVC / 10-bit ProRes tags vs 8-bit
            let is10Sub = (sub == kCMVideoCodecType_HEVC || sub == kCMVideoCodecType_AppleProRes422HQ || sub == kCMVideoCodecType_AppleProRes422)
            let ext = CMFormatDescriptionGetExtensions(desc) as? [CFString: Any]
            let depth = (ext?[kCMFormatDescriptionExtension_Depth] as? Int) ?? (is10Sub ? 10 : 8)
            is8Bit = depth <= 8 && !(technical?.pixelFormat?.contains("10") ?? false)
        } else {
            is8Bit = !(technical?.pixelFormat?.contains("10") ?? true)
        }

        var isFullRange = false
        var isBT2020 = false
        if let desc = formatDescription,
           let ext = CMFormatDescriptionGetExtensions(desc) as? [CFString: Any] {
            if let full = ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool {
                isFullRange = full
            }
            if let mtx = ext[kCMFormatDescriptionExtension_YCbCrMatrix] as? String,
               mtx.contains("2020") {
                isBT2020 = true
            }
        }
        if let mtx = technical?.matrixCoefficients?.lowercased() {
            if mtx.contains("2020") { isBT2020 = true }
        }
        return (is8Bit, isFullRange, isBT2020)
    }

    private static func outputColorProperties(
        policy: OutputColorTagPolicy,
        technical: VideoTechnicalInfo?
    ) -> [String: Any] {
        switch policy {
        case .rec709:
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        case .preserveSource:
            let p = technical?.colorPrimaries?.lowercased() ?? ""
            let t = technical?.transferCharacteristics?.lowercased() ?? ""
            let m = technical?.matrixCoefficients?.lowercased() ?? ""

            let primaries = p.contains("2020") ? AVVideoColorPrimaries_ITU_R_2020
                : (p.contains("p3") ? AVVideoColorPrimaries_P3_D65 : AVVideoColorPrimaries_ITU_R_709_2)
            let transfer = t.contains("2084") || t.contains("pq") ? AVVideoTransferFunction_SMPTE_ST_2084_PQ
                : (t.contains("b67") || t.contains("hlg") ? AVVideoTransferFunction_ITU_R_2100_HLG : AVVideoTransferFunction_ITU_R_709_2)
            let matrix = m.contains("2020") ? AVVideoYCbCrMatrix_ITU_R_2020 : AVVideoYCbCrMatrix_ITU_R_709_2
            return [
                AVVideoColorPrimariesKey: primaries,
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: matrix
            ]
        }
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}

private final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var error: Error?
    func set(_ err: Error) { lock.lock(); if error == nil { error = err }; lock.unlock() }
    func get() -> Error? { lock.lock(); defer { lock.unlock() }; return error }
}

private final class FirstSampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var sample: CMSampleBuffer?
    init(sample: CMSampleBuffer) { self.sample = sample }
    func take() -> CMSampleBuffer? { lock.lock(); defer { lock.unlock() }; let s = sample; sample = nil; return s }
}

private final class ProgressState: @unchecked Sendable {
    private let startWall: CFAbsoluteTime
    private var lastProgressWall: CFAbsoluteTime
    private var frameCount = 0

    init(startWall: CFAbsoluteTime) {
        self.startWall = startWall
        self.lastProgressWall = startWall
    }

    func recordFrame(outTimeSeconds: Double, durationSeconds: Double) -> FFmpegProgressSnapshot? {
        frameCount += 1
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastProgressWall >= 0.06 else { return nil }
        lastProgressWall = now
        let elapsed = max(0.001, now - startWall)
        let fpsVal = Double(frameCount) / elapsed
        let frac = durationSeconds > 0 ? min(0.99, outTimeSeconds / durationSeconds) : 0
        let speedRatio = durationSeconds > 0 ? (outTimeSeconds / elapsed) : 0
        let eta = speedRatio > 0.05 ? max(0, (durationSeconds - outTimeSeconds) / speedRatio) : nil
        return FFmpegProgressSnapshot(
            progress: frac,
            speed: speedRatio > 0 ? String(format: "%.1fx", speedRatio) : nil,
            fps: fpsVal,
            outTimeSeconds: outTimeSeconds,
            etaSeconds: eta
        )
    }
}

private final class VideoPumpBox: @unchecked Sendable {
    let readerOutput: AVAssetReaderTrackOutput
    let writerInput: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let writer: AVAssetWriter
    let textureCache: CVMetalTextureCache
    let commandQueue: MTLCommandQueue
    let pipeline: MTLComputePipelineState
    let lutBuffer: MTLBuffer

    init(
        readerOutput: AVAssetReaderTrackOutput,
        writerInput: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        writer: AVAssetWriter,
        textureCache: CVMetalTextureCache,
        commandQueue: MTLCommandQueue,
        pipeline: MTLComputePipelineState,
        lutBuffer: MTLBuffer
    ) {
        self.readerOutput = readerOutput
        self.writerInput = writerInput
        self.adaptor = adaptor
        self.writer = writer
        self.textureCache = textureCache
        self.commandQueue = commandQueue
        self.pipeline = pipeline
        self.lutBuffer = lutBuffer
    }
}

private final class AudioPumpBox: @unchecked Sendable {
    let readerOutput: AVAssetReaderTrackOutput
    let writerInput: AVAssetWriterInput

    init(readerOutput: AVAssetReaderTrackOutput, writerInput: AVAssetWriterInput) {
        self.readerOutput = readerOutput
        self.writerInput = writerInput
    }
}
