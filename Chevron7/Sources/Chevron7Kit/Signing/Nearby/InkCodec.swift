// SPDX-License-Identifier: EUPL-1.2
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The shared representation is a metadata-free ink mask plus a single sRGB color.
/// The Mac always keeps its original artwork locally, including full color originals.
public enum InkCodec {
    private struct Raster {
        let width, height: Int
        let rgba: [UInt8]

        init(png: Data, thumbnail: Bool) throws {
            guard !png.isEmpty, png.count <= 20 * 1024 * 1024,
                  let source = CGImageSourceCreateWithData(png as CFData, nil),
                  CGImageSourceGetType(source) == UTType.png.identifier as CFString,
                  CGImageSourceGetCount(source) == 1,
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = info[kCGImagePropertyPixelWidth] as? Int,
                  let h = info[kCGImagePropertyPixelHeight] as? Int,
                  (2...16384).contains(w), (2...16384).contains(h), w * h <= 40_000_000,
                  thumbnail || max(w, h) <= 1024,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1024
                  ] as CFDictionary),
                  let space = CGColorSpace(name: CGColorSpace.sRGB)
            else { throw CocoaError(.fileReadCorruptFile) }
            let width = image.width, height = image.height
            guard min(width, height) >= 2, max(width, height) <= 1024 else { throw CocoaError(.fileReadCorruptFile) }
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            try buffer.withUnsafeMutableBytes { raw in
                guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                        bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
                else { throw CocoaError(.fileReadCorruptFile) }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            self.width = width
            self.height = height
            self.rgba = buffer
        }

        func encode(_ bytes: Data, gray: Bool) throws -> Data {
            let output = NSMutableData()
            let components = gray ? 2 : 4
            guard let space = gray ? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) : CGColorSpace(name: CGColorSpace.sRGB),
                  let provider = CGDataProvider(data: bytes as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                        bitsPerPixel: 8 * components, bytesPerRow: width * components, space: space,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
                  let dest = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
            return output as Data
        }
    }

    /// Transparent artwork retains its alpha. With a sheet of white paper, estimate
    /// the dominant ink from the strongest strokes and derive the mask from contrast.
    public static func fromMac(id: UUID, png: Data) throws -> InkExchange.Item {
        let bitmap = try Raster(png: png, thumbnail: true)
        let pixels = bitmap.rgba
        let count = bitmap.width * bitmap.height
        let transparent = (0..<count).contains { pixels[$0 * 4 + 3] < 16 }
        var alpha = [UInt8](repeating: 0, count: count)
        var peak = 0
        for i in 0..<count {
            let p = i * 4
            alpha[i] = transparent ? pixels[p + 3] : 255 - min(pixels[p], pixels[p + 1], pixels[p + 2])
            peak = max(peak, Int(alpha[i]))
        }
        guard peak > 0 else { throw CocoaError(.fileReadCorruptFile) }
        var sum = (r: 0, g: 0, b: 0, weight: 0)
        var mask = Data(count: count * 2)
        var strokes = 0
        for i in 0..<count {
            let p = i * 4, a = Int(alpha[i])
            mask[i * 2 + 1] = UInt8((a * 255 + peak / 2) / peak)
            if mask[i * 2 + 1] > 45 { strokes += 1 }
            guard a * 10 >= peak * 9 else { continue }
            sum.r += Int(pixels[p])
            sum.g += Int(pixels[p + 1])
            sum.b += Int(pixels[p + 2])
            sum.weight += Int(pixels[p + 3])
        }
        guard strokes >= 12, strokes < count, sum.weight > 0 else { throw CocoaError(.fileReadCorruptFile) }
        func channel(_ value: Int) -> UInt8 { UInt8(clamping: (value * 255 + sum.weight / 2) / sum.weight) }
        return try InkExchange.Item(id: id, png: bitmap.encode(mask, gray: true),
            red: channel(sum.r), green: channel(sum.g), blue: channel(sum.b),
            coverage: transparent ? UInt8(max(1, (peak * 100 + 127) / 255)) : 100)
    }

    /// Rebuild an RGBA PNG for the existing macOS renderer. Never use a cloud
    /// file as a local managed image directly and never re-apply coverage twice.
    public static func renderedPNG(_ item: InkExchange.Item) throws -> Data {
        guard (1...100).contains(item.coverage) else { throw CocoaError(.fileReadCorruptFile) }
        let bitmap = try Raster(png: item.png, thumbnail: false)
        var rgba = Data(count: bitmap.rgba.count)
        var strokes = 0
        for index in stride(from: 0, to: rgba.count, by: 4) {
            let mask = Int(bitmap.rgba[index + 3])
            if mask > 45 { strokes += 1 }
            let alpha = UInt8((mask * Int(item.coverage) + 50) / 100)
            guard alpha > 0 else { continue }
            rgba[index] = item.red
            rgba[index + 1] = item.green
            rgba[index + 2] = item.blue
            rgba[index + 3] = alpha
        }
        guard strokes >= 12 else { throw CocoaError(.fileReadCorruptFile) }
        return try bitmap.encode(rgba, gray: false)
    }
}
