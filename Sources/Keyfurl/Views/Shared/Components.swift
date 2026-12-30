import AppKit
import ImageIO
import SwiftUI
import KeyfurlCore

extension Image {
    /// 复用 AppKit 的模板图像加载路径，保持 SF Symbols 与系统外观一致。
    init(symbol name: String, size: CGFloat = 13, weight: NSFont.Weight = .regular) {
        if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            let settings = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            self.init(nsImage: image.withSymbolConfiguration(settings) ?? image)
        } else {
            self.init(systemName: name)
        }
    }
}

@MainActor
enum WindowMemory {
    private static var cleanup: Task<Void, Never>?

    /// 等窗口动画和布局对象释放后，再把空闲页交还系统。连续开合只安排最后一次清理。
    static func releaseAfterClosing() {
        cleanup?.cancel()
        cleanup = Task.detached(priority: .background) {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            malloc_zone_pressure_relief(nil, 0)
        }
    }
}

enum Brand {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0"
    static let logo = image("keyfurl-logo") ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Keyfurl")!

    static func image(_ name: String) -> NSImage? {
        // 最大使用位置为欢迎页的 104 pt，解码到 2× 即可避免常驻整张 1024 px 位图。
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 208]
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let logo = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: logo, size: NSSize(width: 104, height: 104))
    }
}

extension EntryKind {
    var title: String {
        switch self {
        case .application: tr("切换应用")
        case .file: tr("打开文件或文件夹")
        case .website: tr("打开网站")
        case .group: tr("分组")
        case .workspace: tr("打开工作区")
        }
    }
    var symbol: String {
        switch self {
        case .application: "app.dashed"
        case .website: "globe"
        case .file: "folder"
        case .group: "square.stack.3d.up.fill"
        case .workspace: "square.grid.2x2"
        }
    }
}

struct Keycaps: View {
    var symbols: [String]
    var height: CGFloat = 22
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { _, text in
                Text(text)
                    .font(.system(size: height >= 26 ? 13 : 11, weight: .medium, design: .monospaced))
                    .fixedSize().padding(.horizontal, height >= 26 ? 8 : 5)
                    .frame(minWidth: height, minHeight: height)
                    .background {
                        RoundedRectangle(cornerRadius: height >= 26 ? 6 : 5, style: .continuous)
                            .fill(Color.white.opacity(scheme == .dark ? 0.10 : 0.68))
                            .shadow(color: .black.opacity(0.10), radius: 0.7, y: 1)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: height >= 26 ? 6 : 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.7)
                    }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// 串行读取系统图标，避免列表展开时为每一行同时创建后台任务和解码缓冲区。
private actor LocalIcons {
    static let shared = LocalIcons()

    func image(for path: String) -> NSImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            return NSWorkspace.shared.icon(forFile: resolved.path)
        }
    }
}

struct EntryIcon: View {
    let entry: Entry
    var size: CGFloat = 24
    var loadWebsite = true
    @State private var image: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct Source: Equatable {
        let kind: EntryKind
        let value: String
        let emoji: String?
        let icon: CustomIcon?
        let loadWebsite: Bool
    }
    private var token: Source {
        Source(kind: entry.kind, value: entry.value, emoji: entry.emoji, icon: entry.customIcon, loadWebsite: loadWebsite)
    }
    private var symbol: String {
        if entry.kind == .group, !entry.children.isEmpty {
            if entry.children.allSatisfy({ $0.kind == .application }) { return "square.grid.2x2.fill" }
            if entry.children.allSatisfy({ $0.kind == .website }) { return "globe" }
        }
        return entry.kind.symbol
    }

    var body: some View {
        ZStack {
            if let emoji = entry.emoji, entry.customIcon == nil {
                Text(emoji).font(.system(size: size * 0.8))
            } else if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .padding(entry.kind == .website && entry.customIcon == nil ? size * 0.08 : 0)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.19))
                    .transition(.opacity)
            } else {
                RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                    .fill(entry.kind == .group ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.1))
                Image(symbol: symbol, size: size * 0.55, weight: .medium)
                    .foregroundStyle(entry.kind == .group ? Color.accentColor : Color.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: token) {
            guard !Task.isCancelled else { return }
            image = nil
            if let custom = entry.customIcon {
                image = NSImage(data: custom.png)
                return
            }
            guard entry.emoji == nil, !entry.value.isEmpty else { return }
            switch entry.kind {
            case .website:
                guard loadWebsite, let bytes = await FaviconCache.shared.imageData(for: entry),
                      !Task.isCancelled, let icon = NSImage(data: bytes) else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { image = icon }
            case .file, .application:
                let icon = await LocalIcons.shared.image(for: entry.value)
                if !Task.isCancelled { image = icon }
            case .group, .workspace: break
            }
        }
    }
}

struct OverlayMaterial: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        if opaque { Color(nsColor: .windowBackgroundColor) } else { Glass(material: .popover) }
    }
}

struct Glass: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}

struct IconButton: View {
    var symbol: String
    var title: String
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(symbol: symbol, weight: .medium)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(hovered ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}
