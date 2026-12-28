import Foundation
import ImageIO

public enum IconError: LocalizedError {
    case invalidFile, tooLarge, invalidImage, invalidIcon

    public var errorDescription: String? {
        switch self {
        case .invalidFile: tr("请选择本机的普通图片文件。")
        case .tooLarge: tr("图片过大，请选择不超过 32 MiB、1 亿像素的图片。")
        case .invalidImage: tr("无法读取图片，请选择有效的 PNG、JPEG、HEIC、WebP、GIF 或 TIFF 图片。")
        case .invalidIcon: tr("自定义图标无效，请重新选择图片。")
        }
    }
}

/// 配置只保存有界的静态 PNG。先校验尺寸，再解码，不从配置读取任何图片路径。
public struct CustomIcon: Equatable, Codable, Sendable {
    public static let maximumSide = 128
    public static let maximumBytes = 96 * 1024
    public let png: Data

    public init(png: Data) throws {
        guard png.count <= Self.maximumBytes,
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              CGImageSourceGetCount(source) == 1,
              let size = Self.dimensions(source), size.width == size.height,
              size.width <= CGFloat(Self.maximumSide),
              CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw IconError.invalidIcon }
        self.png = png
    }

    public init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        try self.init(png: field.decode(Data.self))
    }

    public func encode(to encoder: Encoder) throws {
        var field = encoder.singleValueContainer()
        try field.encode(png)
    }

    private static func dimensions(_ source: CGImageSource) -> CGSize? {
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = info[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    // 文件 URL 也可能指向挂载的网络卷。卷属性缺失时同样不打开文件。
    static func readSource(_ url: URL, volumeIsLocal: Bool?, size: Int?) throws -> Data {
        let limit = 32 * 1024 * 1024
        guard volumeIsLocal == true else { throw IconError.invalidFile }
        guard let size, size <= limit else { throw IconError.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw IconError.tooLarge }
        return data
    }

    /// 文件只在用户选图时读取。按方向生成预览，限制压缩文件和解码后的像素数。
    public static func preview(from url: URL) throws -> CGImage {
        guard url.isFileURL else { throw IconError.invalidFile }
        let values = try url.resourceValues(forKeys: [.volumeIsLocalKey, .isRegularFileKey, .isSymbolicLinkKey,
                                                       .isAliasFileKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              values.isAliasFile != true else { throw IconError.invalidFile }
        let data = try readSource(url, volumeIsLocal: values.volumeIsLocal, size: values.fileSize)
        let types = ["public.png", "public.jpeg", "public.heic", "public.heif", "org.webmproject.webp",
                     "com.compuserve.gif", "public.tiff"]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, types.contains(type),
              let pixels = dimensions(source) else { throw IconError.invalidImage }
        guard pixels.width * pixels.height <= 100_000_000 else { throw IconError.tooLarge }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw IconError.invalidImage }
        return image
    }

    /// 重新绘制为 sRGB，保留透明度，原图的拍摄信息、路径和其他帧不写入配置。
    public init(image: CGImage, crop: IconCrop) throws {
        guard crop.imageSize == CGSize(width: image.width, height: image.height),
              let selected = image.cropping(to: crop.pixelRect),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw IconError.invalidIcon }
        let side = min(Self.maximumSide, selected.width)
        let buffer = NSMutableData()
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let output = CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil)
        else { throw IconError.invalidIcon }
        context.interpolationQuality = .high
        context.draw(selected, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let icon = context.makeImage() else { throw IconError.invalidIcon }
        CGImageDestinationAddImage(output, icon, nil)
        guard CGImageDestinationFinalize(output) else { throw IconError.invalidIcon }
        try self.init(png: buffer as Data)
    }
}

/// 使用已校正方向的图片坐标，原点在左上。预览和最终裁剪共用同一个整数像素框。
public struct IconCrop: Equatable, Sendable {
    public let imageSize: CGSize
    public private(set) var rect: CGRect
    public var limit: CGFloat { min(imageSize.width, imageSize.height) }
    public var fraction: CGFloat { rect.width / limit }

    public init(image: CGImage) {
        let size = CGSize(width: image.width, height: image.height)
        imageSize = size
        let side = min(size.width, size.height)
        rect = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    public var pixelRect: CGRect {
        let side = max(1, rect.width.rounded())
        return CGRect(x: min(rect.minX.rounded(), imageSize.width - side),
                      y: min(rect.minY.rounded(), imageSize.height - side), width: side, height: side)
    }

    public mutating func move(by delta: CGSize) {
        guard delta.width.isFinite, delta.height.isFinite else { return }
        rect.origin.x = max(0, min(imageSize.width - rect.width, rect.minX + delta.width))
        rect.origin.y = max(0, min(imageSize.height - rect.height, rect.minY + delta.height))
    }

    public mutating func resize(to fraction: CGFloat) {
        guard fraction.isFinite else { return }
        let side = max(1, limit * max(0.1, min(fraction, 1)))
        let center = CGPoint(x: rect.midX, y: rect.midY)
        rect = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        move(by: .zero)
    }
}

public extension IconCrop {
    /// 从同一次手势的起始矩形计算。拖角时固定对角，点击框外可直接把选区移到该处。
    func dragged(from point: CGPoint, by delta: CGSize, handleRadius: CGFloat) -> Self {
        var result = self
        let dx: CGFloat = point.x < rect.midX ? -1 : 1
        let dy: CGFloat = point.y < rect.midY ? -1 : 1
        let corner = CGPoint(x: dx < 0 ? rect.minX : rect.maxX, y: dy < 0 ? rect.minY : rect.maxY)
        let radius = min(rect.width / 3, handleRadius)
        if abs(corner.x - point.x) <= radius && abs(corner.y - point.y) <= radius {
            let anchorX = dx < 0 ? rect.maxX : rect.minX
            let anchorY = dy < 0 ? rect.maxY : rect.minY
            let maximum = min(dx < 0 ? anchorX : imageSize.width - anchorX,
                              dy < 0 ? anchorY : imageSize.height - anchorY)
            let length = rect.width + (dx * delta.width + dy * delta.height) / 2
            let side = min(maximum, max(max(1, limit * 0.1), length))
            result.rect = CGRect(x: dx < 0 ? anchorX - side : anchorX, y: dy < 0 ? anchorY - side : anchorY,
                                 width: side, height: side)
        } else if rect.contains(point) {
            result.move(by: delta)
        } else {
            result.move(by: CGSize(width: point.x - rect.midX + delta.width, height: point.y - rect.midY + delta.height))
        }
        return result
    }
}
