import AppKit

// 在仓库根执行 swift Scripts/GenerateIcons.swift。源稿是 SVG，所有位图直接按目标尺寸绘制。
let files = FileManager.default
let assets = URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("Assets")
let brand = assets.appendingPathComponent("Brand")
let catalog = assets.appendingPathComponent("Assets.xcassets")
let appIcon = catalog.appendingPathComponent("AppIcon.appiconset")
let iconset = files.temporaryDirectory.appendingPathComponent("Keyfurl-\(UUID()).iconset")

func rasterize(_ source: String, pixels: Int, scale: Int = 1, shadow: Bool = false) throws -> Data {
    let svg = try Data(contentsOf: brand.appendingPathComponent(source + ".svg"))
    guard let image = NSImage(data: svg),
          let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                        bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("无法解析或绘制 \(source).svg")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let cg = context.cgContext
    let side = CGFloat(pixels)
    if shadow {
        // 阴影仅施加在整个图标外轮廓，不能单独投影每片羽片。
        cg.setShadow(offset: CGSize(width: 0, height: -side * 0.015), blur: side * 0.038,
                     color: CGColor(gray: 0, alpha: 0.26))
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
    }
    image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
    if shadow { cg.endTransparencyLayer() }
    NSGraphicsContext.restoreGraphicsState()
    bitmap.size = NSSize(width: side / CGFloat(scale), height: side / CGFloat(scale))
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("无法编码 \(source).png")
    }
    return png
}

func writeCatalog(_ dictionary: [String: Any], at folder: URL) throws {
    var json = try JSONSerialization.data(withJSONObject: dictionary, options: [.prettyPrinted, .sortedKeys])
    json.append(0x0A)
    try json.write(to: folder.appendingPathComponent("Contents.json"), options: .atomic)
}

try files.createDirectory(at: appIcon, withIntermediateDirectories: true)
try files.createDirectory(at: iconset, withIntermediateDirectories: false)
defer { try? files.removeItem(at: iconset) }

for template in ["keyfurl-menubar", "keyfurl-menubar-paused"] {
    for scale in [1, 2] {
        let filename = template + (scale == 2 ? "@2x" : "") + ".png"
        let png = try rasterize(template, pixels: 18 * scale, scale: scale)
        try png.write(to: brand.appendingPathComponent(filename), options: .atomic)
    }
}
try rasterize("keyfurl-logo", pixels: 1024, shadow: true)
    .write(to: brand.appendingPathComponent("keyfurl-logo.png"), options: .atomic)

var slots = [[String: String]]()
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = "\(points)x\(points)"
        let filename = "icon_\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        let pixels = points * scale
        // 小号图标加粗间隔，将键帽和空格符对齐至物理像素。
        let source = pixels <= 32 ? "keyfurl-logo-\(pixels)" : "keyfurl-logo"
        let png = try rasterize(source, pixels: pixels, scale: scale, shadow: true)
        try png.write(to: appIcon.appendingPathComponent(filename), options: .atomic)
        try png.write(to: iconset.appendingPathComponent(filename))
        slots.append(["idiom": "mac", "size": size, "scale": "\(scale)x", "filename": filename])
    }
}
let info: [String: Any] = ["version": 1, "author": "xcode"]
try writeCatalog(["info": info], at: catalog)
try writeCatalog(["info": info, "images": slots], at: appIcon)

// 仅开发期使用系统 iconutil，将同一组十个槽位打包为 Finder 可读的应用图标。
let packer = Process()
packer.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
packer.arguments = ["-c", "icns", iconset.path, "-o", assets.appendingPathComponent("Keyfurl.icns").path]
try packer.run()
packer.waitUntilExit()
guard packer.terminationStatus == 0 else { fatalError("生成 Keyfurl.icns 失败") }
print("完成 Keyfurl 图标生成，共 \(slots.count) 个应用图标槽位、2 个菜单栏状态。")
