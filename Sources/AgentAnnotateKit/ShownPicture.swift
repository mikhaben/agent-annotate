import AppKit

enum ShownPicture {
    @concurrent
    static func decode(_ png: Data?, for space: CGColorSpace?) async -> CGImage? {
        guard let png, !Task.isCancelled, let image = try? InkDrawing.image(png),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    static func shrink(_ source: CGImageSource, maxPixels: Int, budget: PixelBudget) async -> CGImage? {
        guard let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = size[kCGImagePropertyPixelWidth] as? Int, let height = size[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let lease = await budget.lease(width * height * 4)
        defer { withExtendedLifetime(lease) {} }
        guard !Task.isCancelled else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }

    @concurrent
    static func shrink(_ png: Data, maxPixels: Int, budget: PixelBudget) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return await shrink(source, maxPixels: maxPixels, budget: budget)
    }

    @concurrent
    static func shrink(_ url: URL, maxPixels: Int, budget: PixelBudget) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return await shrink(source, maxPixels: maxPixels, budget: budget)
    }
}
