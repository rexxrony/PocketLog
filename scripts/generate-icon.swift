import AppKit
import CoreGraphics
import Foundation

// Generates adaptive Light, Dark, and transparent pure-white Glyph PNGs + AppIcon.icns
// from the user-supplied DJI logo source image so PocketLog supports macOS 26/27
// Default, Dark, Clear, and Tinted icon styles seamlessly (both in Dock and inside the app).
let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args[1])
let sourcePath = args.count > 2
    ? args[2]
    : URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/icon-source.jpg").path

let resourcesOutDir = args.count > 3 ? URL(fileURLWithPath: args[3]) : outDir
let iconsetDir = outDir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: resourcesOutDir, withIntermediateDirectories: true)

guard let nsImage = NSImage(contentsOfFile: sourcePath),
      let srcCG = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("ERROR: Could not load icon source at \(sourcePath)\n", stderr)
    exit(1)
}

func makeGlyphMask(from cgImage: CGImage) -> CGImage {
    let w = cgImage.width
    let h = cgImage.height
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    let rgbSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: &rgba,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w * 4,
        space: rgbSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )!
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

    var alphaOnly = [UInt8](repeating: 0, count: w * h)
    for i in 0..<(w * h) {
        let r = Double(rgba[i * 4]) / 255.0
        let g = Double(rgba[i * 4 + 1]) / 255.0
        let b = Double(rgba[i * 4 + 2]) / 255.0
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let rawAlpha = (0.90 - luma) / 0.75
        let clamped = max(0.0, min(1.0, rawAlpha))
        alphaOnly[i] = UInt8((clamped * 255.0).rounded())
    }

    let graySpace = CGColorSpaceCreateDeviceGray()
    let maskCtx = CGContext(
        data: &alphaOnly,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w,
        space: graySpace,
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    )!
    return maskCtx.makeImage()!
}

let glyphMask = makeGlyphMask(from: srcCG)

func makeTintedGlyphCGImage(white: Bool) -> CGImage {
    let fw = glyphMask.width
    let fh = glyphMask.height
    var fgPixels = [UInt8](repeating: 0, count: fw * fh * 4)
    let grayData = glyphMask.dataProvider!.data!
    let grayPtr = CFDataGetBytePtr(grayData)!
    for i in 0..<(fw * fh) {
        let a = grayPtr[i]
        let val: UInt8 = white ? a : 0
        fgPixels[i * 4] = val
        fgPixels[i * 4 + 1] = val
        fgPixels[i * 4 + 2] = val
        fgPixels[i * 4 + 3] = a
    }
    let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    let fgCtx = CGContext(
        data: &fgPixels,
        width: fw,
        height: fh,
        bitsPerComponent: 8,
        bytesPerRow: fw * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )!
    return fgCtx.makeImage()!
}

func renderTransparentGlyph(size: Int, white: Bool) -> Data {
    let s = CGFloat(size)
    let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    let fg = makeTintedGlyphCGImage(white: white)
    // Tight padding so the DJI wordmark fills the icon boldly with crisp proportions
    let pad = s * 0.03
    let inner = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: pad, dy: pad)
    let scale = max(inner.width / CGFloat(fg.width), inner.height / CGFloat(fg.height))
    let dw = CGFloat(fg.width) * scale
    let dh = CGFloat(fg.height) * scale
    ctx.draw(fg, in: CGRect(x: inner.midX - dw / 2, y: inner.midY - dh / 2, width: dw, height: dh))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

func renderIcon(size: Int, isDark: Bool) -> Data {
    let s = CGFloat(size)
    let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    let rect = CGRect(x: 0, y: 0, width: s, height: s)
    let pad = s * 0.085
    let inner = rect.insetBy(dx: pad, dy: pad)
    let radius = inner.width * 0.225
    let squircle = CGPath(roundedRect: inner, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.012),
        blur: s * 0.032,
        color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, isDark ? 0.35 : 0.18])!
    )
    ctx.addPath(squircle)
    ctx.setFillColor(
        CGColor(colorSpace: colorSpace, components: isDark ? [0.11, 0.11, 0.12, 1.0] : [1.0, 1.0, 1.0, 1.0])!
    )
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    if isDark {
        let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(colorSpace: colorSpace, components: [0.15, 0.15, 0.16, 1.0])!,
                CGColor(colorSpace: colorSpace, components: [0.08, 0.08, 0.09, 1.0])!
            ] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(grad, start: CGPoint(x: inner.midX, y: inner.maxY), end: CGPoint(x: inner.midX, y: inner.minY), options: [])
    } else {
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 1.0])!)
        ctx.fill(inner)
    }

    let fgImage = makeTintedGlyphCGImage(white: isDark)
    let srcW = CGFloat(fgImage.width)
    let srcH = CGFloat(fgImage.height)
    let scale = max(inner.width / srcW, inner.height / srcH) * 1.18
    let drawW = srcW * scale
    let drawH = srcH * scale
    ctx.interpolationQuality = .high
    ctx.draw(fgImage, in: CGRect(x: inner.midX - drawW / 2, y: inner.midY - drawH / 2, width: drawW, height: drawH))
    ctx.restoreGState()

    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: isDark ? [1, 1, 1, 0.14] : [0, 0, 0, 0.10])!)
    ctx.setLineWidth(max(1.0, s * 0.004))
    ctx.strokePath()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

// 1. Export high-res Light, Dark, AND pure-white transparent Glyph (used for live Clear & Tinted rendering!)
try renderIcon(size: 1024, isDark: false).write(to: resourcesOutDir.appendingPathComponent("AppIcon-Light.png"))
try renderIcon(size: 1024, isDark: true).write(to: resourcesOutDir.appendingPathComponent("AppIcon-Dark.png"))
try renderTransparentGlyph(size: 1024, white: true).write(to: resourcesOutDir.appendingPathComponent("AppIcon-Glyph.png"))

// 2. Also build a clean static AppIcon.icns (transparent-centered white glyph on dark squircle)
let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, filename) in specs {
    try renderIcon(size: px, isDark: true).write(to: iconsetDir.appendingPathComponent(filename))
}
print("Generated AppIcon-Light.png, AppIcon-Dark.png, AppIcon-Glyph.png, and AppIcon.iconset")
