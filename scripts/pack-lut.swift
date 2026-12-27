import CryptoKit
import Foundation

// Usage: swift scripts/pack-lut.swift <input.cube> <output.plut>
guard CommandLine.arguments.count == 3 else {
    fputs("Usage: pack-lut.swift <input.cube> <output.plut>\n", stderr)
    exit(1)
}

let inURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outURL = URL(fileURLWithPath: CommandLine.arguments[2])

// Matches CubeLUT.deriveBundleKey()
let s1: [UInt8] = [0x92, 0x4B, 0x17, 0xC8, 0x3D, 0x6A, 0xF1, 0x24]
let s2: [UInt8] = [0x5E, 0xB3, 0x09, 0x71, 0xA6, 0x84, 0x2F, 0xD5]
let s3: [UInt8] = [0x33, 0xE7, 0x5C, 0x88, 0x1B, 0x9F, 0x40, 0x62]
let s4: [UInt8] = [0xC1, 0x0E, 0x76, 0xA9, 0x4D, 0x28, 0xB5, 0xF0]
var material = Data(capacity: 32)
for (i, b) in (s1 + s2 + s3 + s4).enumerated() {
    material.append(b ^ UInt8((i * 19 + 0x5A) & 0xFF))
}
let key = SymmetricKey(data: SHA256.hash(data: material))

let raw = try Data(contentsOf: inURL)
let compressed = try (raw as NSData).compressed(using: .zlib) as Data
let sealed = try AES.GCM.seal(compressed, using: key)
guard let combined = sealed.combined else {
    fputs("AES-GCM seal failed\n", stderr)
    exit(1)
}
var blob = Data([0x50, 0x4C, 0x55, 0x54]) // "PLUT"
blob.append(combined)
try blob.write(to: outURL, options: .atomic)
print("Packed \(inURL.lastPathComponent) (\(raw.count) B) -> \(outURL.lastPathComponent) (\(blob.count) B)")
