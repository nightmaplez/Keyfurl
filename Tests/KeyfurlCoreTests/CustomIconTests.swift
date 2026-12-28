import Foundation
import ImageIO
import XCTest
@testable import KeyfurlCore

// 使用同一张测试图片检查复制、交换、配置往返和裁剪。
let testIcon = try! CustomIcon(png: Data(contentsOf: URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Assets/Brand/keyfurl-menubar.png")))

final class CustomIconTests: XCTestCase {
    private func image(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        return try XCTUnwrap(context.makeImage())
    }

    func testCropClampsToAllEdgesAndUsesTopLeftCoordinates() throws {
        let input = try image(width: 320, height: 840)
        var crop = IconCrop(image: input)
        XCTAssertEqual(crop.pixelRect, CGRect(x: 0, y: 260, width: 320, height: 320))
        crop.move(by: CGSize(width: 500, height: -1000))
        let top = try CustomIcon(image: input, crop: crop)
        XCTAssertEqual(crop.pixelRect.origin, .zero)
        crop.move(by: CGSize(width: -500, height: 1000))
        let bottom = try CustomIcon(image: input, crop: crop)
        XCTAssertEqual(crop.pixelRect.maxY, 840)
        XCTAssertNotEqual(top, bottom)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bottom.png as CFData, nil))
        let icon = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(icon.width, 128)
        XCTAssertEqual(icon.height, 128)
        crop.resize(to: 0.5)
        XCTAssertEqual(crop.pixelRect, CGRect(x: 80, y: 600, width: 160, height: 160))
        crop.move(by: CGSize(width: 9999, height: 9999))
        XCTAssertEqual(crop.pixelRect, CGRect(x: 160, y: 680, width: 160, height: 160))
        crop.resize(to: 2)
        XCTAssertEqual(crop.pixelRect, CGRect(x: 0, y: 520, width: 320, height: 320))
        let wide = try image(width: 601, height: 51)
        XCTAssertThrowsError(try CustomIcon(image: wide, crop: crop))
        crop = IconCrop(image: wide)
        crop.resize(to: -1)
        crop.move(by: CGSize(width: -1000, height: 1000))
        XCTAssertEqual(crop.pixelRect, CGRect(x: 0, y: 46, width: 5, height: 5))
    }

    func testDraggingBoxAndCornerResizingKeepsOppositeCornerFixed() throws {
        let crop = IconCrop(image: try image(width: 400, height: 240))
        let smaller = crop.dragged(from: CGPoint(x: 80, y: 0), by: CGSize(width: 80, height: 80), handleRadius: 6)
        XCTAssertEqual(smaller.pixelRect, CGRect(x: 160, y: 80, width: 160, height: 160))
        let moved = smaller.dragged(from: CGPoint(x: 200, y: 150), by: CGSize(width: 120, height: -20), handleRadius: 6)
        XCTAssertEqual(moved.pixelRect, CGRect(x: 240, y: 60, width: 160, height: 160))
        let outside = moved.dragged(from: CGPoint(x: 10, y: 20), by: .zero, handleRadius: 6)
        XCTAssertEqual(outside.pixelRect, CGRect(x: 0, y: 0, width: 160, height: 160))
    }

    func testIconRoundTripAndInvalidDataRejected() throws {
        let entry = Entry(name: "自定义", customIcon: testIcon, key: "i")
        let config = Config(menu: [entry])
        let data = try ConfigStore.encoded(config)
        XCTAssertEqual(try ConfigStore.decode(data), config)
        XCTAssertThrowsError(try CustomIcon(png: Data("file:///tmp/not-an-image".utf8)))
        XCTAssertThrowsError(try CustomIcon(png: testIcon.png.prefix(30)))
        XCTAssertThrowsError(try CustomIcon(png: Data(repeating: 0, count: CustomIcon.maximumBytes + 1)))
        let broken = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: testIcon.png.base64EncodedString(), with: "AA==")
        XCTAssertThrowsError(try ConfigStore.decode(Data(broken.utf8)))
    }

    func testMountedNetworkVolumeIsRejectedBeforeReadingImage() throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try testIcon.png.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let size = testIcon.png.count
        XCTAssertEqual(try CustomIcon.readSource(file, volumeIsLocal: true, size: size), testIcon.png)
        for local in [false, nil] {
            XCTAssertThrowsError(try CustomIcon.readSource(file, volumeIsLocal: local, size: size)) { error in
                guard case IconError.invalidFile = error else { return XCTFail("未拒绝非本地卷：\(error)") }
            }
        }
    }

    func testSourceRestrictionsAndPreview() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("image.png")
        try testIcon.png.write(to: file)
        let image = try CustomIcon.preview(from: file)
        XCTAssertNoThrow(try CustomIcon(image: image, crop: IconCrop(image: image)))
        let link = folder.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try CustomIcon.preview(from: link))
        XCTAssertThrowsError(try CustomIcon.preview(from: folder))
        try Data("无效图片".utf8).write(to: file)
        XCTAssertThrowsError(try CustomIcon.preview(from: file))
    }
}
