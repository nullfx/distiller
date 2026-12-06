import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The pictures that go with a shared recipe: the game's icon (read from its program) and a
/// screenshot from the community check's test run. Both are re-encoded here, which also drops
/// any metadata, and kept within the limits `distiller-recipes/scripts/build_index.py`
/// enforces; keep the two in sync.
public enum CommunityMedia {
    /// Icons are square PNGs, 32–256 pixels a side.
    public static let iconMinPixels = 32
    public static let iconMaxPixels = 256
    public static let iconMaxBytes = 256 * 1024
    /// Screenshots are JPEGs, 320–1920 pixels wide, at most 900 KB, encoded at 70% quality or
    /// better: a large, detailed picture is made smaller rather than blurrier.
    public static let screenshotMinWidth = 320
    public static let screenshotMaxWidth = 1920
    public static let screenshotMaxBytes = 900 * 1024
    static let screenshotQualities = [0.9, 0.85, 0.8, 0.75, 0.7]

    /// Captures kept from one community check, and how many of them a recipe can share
    /// (the first shared one is its cover).
    public static let maxCaptures = 12
    public static let maxSharedScreenshots = 3
    /// Captures taken automatically while the game runs (when the player leaves that on), and
    /// how often. They're offered after the player's own, in place of none.
    public static let maxAutomaticCaptures = 6
    public static let automaticCaptureInterval: Duration = .seconds(45)

    public static let iconFile = "icon.png"
    /// The name of the check's nth capture (1-based) in the game's media folder.
    public static func captureFile(_ number: Int) -> String { "capture-\(number).jpg" }

    /// The largest image in an icon or image file, scaled down to at most 256 pixels, as PNG.
    /// Nil when there's no square image of at least 32 pixels.
    public static func icon(from data: Data) -> Data? {
        guard let png = PEIcon.png(fromImageData: data),
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == image.height, image.width >= iconMinPixels else { return nil }
        let side = min(image.width, iconMaxPixels)
        guard let scaled = draw(image, width: side, height: side, opaque: false),
              let encoded = encode(scaled, as: .png, quality: nil),
              encoded.count <= iconMaxBytes else { return nil }
        return encoded
    }

    /// A screenshot scaled to at most 1920 pixels wide, flattened onto black (window captures
    /// can have transparent corners) and saved as a JPEG of at most 900 KB at 70% quality or
    /// better; when even that is too large, it's made smaller (down to 320 pixels wide).
    /// Nil when it's too small to begin with.
    public static func screenshot(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let original = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let image = trimmingBlackBorders(original)
        guard image.width >= screenshotMinWidth, image.height >= 1 else { return nil }
        var width = min(image.width, screenshotMaxWidth)
        while width >= screenshotMinWidth {
            let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
            guard let scaled = draw(image, width: width, height: height, opaque: true) else { return nil }
            for quality in screenshotQualities {
                if let encoded = encode(scaled, as: .jpeg, quality: quality), encoded.count <= screenshotMaxBytes {
                    return encoded
                }
            }
            width = width == screenshotMinWidth ? 0 : max(screenshotMinWidth, width * 4 / 5)
        }
        return nil
    }

    /// The picture without solid black bars along its edges: a game drawing at a smaller size
    /// than its window (an OpenGL game whose window grew leaves the top and right black). An
    /// edge is trimmed only when at least `minBorder` pixels of it are black all the way
    /// across, and only while at least half the picture's width and height remain, so dark
    /// scenes keep their edges.
    public static func trimmingBlackBorders(_ image: CGImage) -> CGImage {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return image }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return image }
        // Rows from the top of the picture (the buffer's first row is the top).
        func black(_ x: Int, _ y: Int) -> Bool {
            let i = (y * width + x) * 4
            return max(pixels[i], pixels[i + 1], pixels[i + 2]) <= blackLevel
        }
        let step = 4
        func rowIsBlack(_ y: Int) -> Bool { stride(from: 0, to: width, by: step).allSatisfy { black($0, y) } }
        func columnIsBlack(_ x: Int) -> Bool { stride(from: 0, to: height, by: step).allSatisfy { black(x, $0) } }
        var top = 0, bottom = height - 1, left = 0, right = width - 1
        while top < bottom, rowIsBlack(top) { top += 1 }
        while bottom > top, rowIsBlack(bottom) { bottom -= 1 }
        while left < right, columnIsBlack(left) { left += 1 }
        while right > left, columnIsBlack(right) { right -= 1 }
        // Only bars, not a few dark pixels; and never most of the picture.
        if top < minBorder { top = 0 }
        if height - 1 - bottom < minBorder { bottom = height - 1 }
        if left < minBorder { left = 0 }
        if width - 1 - right < minBorder { right = width - 1 }
        let kept = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        guard kept.width < CGFloat(width) || kept.height < CGFloat(height),
              kept.width * 2 >= CGFloat(width), kept.height * 2 >= CGFloat(height) else { return image }
        return image.cropping(to: kept) ?? image
    }

    /// Pixels at or below this (each of red, green and blue, 0–255) count as black bars.
    static let blackLevel: UInt8 = 8
    /// The narrowest bar trimmed, in pixels.
    static let minBorder = 8

    /// Whether a picture is nearly one flat colour (a black loading screen, a blank window):
    /// not worth keeping as an automatic capture. Measured on a small grey copy.
    public static func isMostlyBlank(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return true }
        let width = 64, height = 36
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return true }
        let values = pixels.map(Double.init)
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return variance.squareRoot() < 6
    }

    private static func draw(_ image: CGImage, width: Int, height: Int, opaque: Bool) -> CGImage? {
        let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info
        ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if opaque {
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(rect)
        }
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        return context.makeImage()
    }

    private static func encode(_ image: CGImage, as type: UTType, quality: Double?) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
