import AppKit

func check(_ condition: Bool, _ message: String) {
    if !condition {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}

let resources = URL(fileURLWithPath: CommandLine.arguments[1])
let catalog = URL(fileURLWithPath: "Assets/Assets.xcassets/AppIcon.appiconset")
struct Catalog: Decodable {
    struct Slot: Decodable { var size, scale, filename, idiom: String }
    var images: [Slot]
}
let slots = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalog.appendingPathComponent("Contents.json"))).images
check(slots.count == 10, "AppIcon 缺少尺寸")
func verifyImage(_ url: URL, size: Int) {
    let bitmap = (try? Data(contentsOf: url)).flatMap(NSBitmapImageRep.init(data:))
    check(bitmap?.pixelsWide == size && bitmap?.pixelsHigh == size, "图片尺寸不符 \(url.lastPathComponent)")
}
for points in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let slot = slots.first { $0.idiom == "mac" && $0.scale == "\(scale)x" && $0.size == "\(points)x\(points)" }
        verifyImage(catalog.appendingPathComponent(slot?.filename ?? ""), size: points * scale)
    }
}
for name in ["keyfurl-menubar", "keyfurl-menubar-paused"] {
    verifyImage(resources.appendingPathComponent(name + ".png"), size: 18)
    verifyImage(resources.appendingPathComponent(name + "@2x.png"), size: 36)
}
verifyImage(resources.appendingPathComponent("keyfurl-logo.png"), size: 1024)
let icon = NSImage(contentsOf: resources.appendingPathComponent("Keyfurl.icns"))
let sizes = Set(icon?.representations.map(\.pixelsWide) ?? [])
check(sizes.isSuperset(of: [16, 32, 64, 128, 256, 512, 1024]), "icns 不完整 \(sizes)")
print("图标与菜单栏资源检查通过")
