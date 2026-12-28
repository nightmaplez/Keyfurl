import KeyfurlCore
import SwiftUI

struct IconField: View {
    @Bindable var editor: SettingsState

    var body: some View {
        DetailRow(title: tr("图标")) {
            if editor.draft.customIcon != nil || editor.draft.emoji != nil {
                EntryIcon(entry: editor.draft, size: 28, loadWebsite: false)
                if editor.draft.customIcon != nil {
                    Button(editor.draft.emoji == nil ? tr("恢复默认") : tr("恢复表情")) {
                        editor.draft.customIcon = nil
                    }.buttonStyle(.link)
                } else {
                    Button(tr("恢复默认")) { editor.draft.emoji = nil }.buttonStyle(.link)
                }
            } else {
                Text(tr("自动")).foregroundStyle(.secondary)
            }
            Button(editor.draft.customIcon == nil ? tr("选择图片…") : tr("更换图片…"), action: editor.chooseIcon)
        }
        .sheet(item: $editor.iconRequest, onDismiss: editor.model.cloud.resumeIfDeferred) { request in
            IconCropSheet(url: request.url) { editor.applyIcon($0, for: request) }
        }
    }
}

private struct IconCropSheet: View {
    let url: URL
    let apply: (CustomIcon) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    @State private var failure: String?

    var body: some View {
        Group {
            if let image {
                IconCropEditor(image: image, apply: apply)
            } else {
                VStack(spacing: 20) {
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ProgressView(tr("正在载入图片…"))
                    }
                    Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .frame(width: 340).padding(24)
            }
        }
        .task {
            // 原文件只在后台解码一次，关闭窗口后不再交付结果。
            do {
                let preview = try await Task.detached(priority: .userInitiated) { [url] in
                    try CustomIcon.preview(from: url)
                }.value
                if !Task.isCancelled { image = preview }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

struct IconCropEditor: View {
    let image: CGImage
    let apply: (CustomIcon) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var crop: IconCrop
    @State private var start: IconCrop?
    @State private var failure: String?

    init(image: CGImage, apply: @escaping (CustomIcon) -> Void) {
        self.image = image
        self.apply = apply
        var initial = IconCrop(image: image)
        // 大图首次留出拖动空间；重置可随时恢复最大方框。
        if initial.limit > CGFloat(CustomIcon.maximumSide) { initial.resize(to: 0.8) }
        _crop = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("裁剪图标")).font(.system(size: 18, weight: .semibold))
                Text(tr("拖动选框调整位置，拖动边角或滑块调整大小。")).foregroundStyle(.secondary)
            }
            canvas
            HStack(spacing: 12) {
                if let preview = image.cropping(to: crop.pixelRect) {
                    Image(decorative: preview, scale: 1).resizable().interpolation(.high)
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)))
                        .accessibilityLabel(tr("图标预览"))
                }
                Text(tr("选框大小")).font(.callout)
                Slider(value: Binding(get: { crop.fraction }, set: { crop.resize(to: $0) }), in: 0.1...1)
                    .accessibilityLabel(tr("选框大小"))
                Button(tr("重置")) { crop = IconCrop(image: image) }
            }
            if let failure { Text(failure).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("使用图标")) {
                    do {
                        apply(try CustomIcon(image: image, crop: crop))
                        dismiss()
                    } catch { failure = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .frame(width: 480).padding(24)
    }

    private var canvas: some View {
        let scale = min(456 / crop.imageSize.width, 288 / crop.imageSize.height)
        let margin: CGFloat = 10
        let frame = crop.pixelRect.applying(CGAffineTransform(scaleX: scale, y: scale))
            .offsetBy(dx: margin, dy: margin)
        return Image(decorative: image, scale: 1).resizable().interpolation(.high)
            .frame(width: crop.imageSize.width * scale, height: crop.imageSize.height * scale)
            .padding(margin)
            .overlay {
                Canvas { context, size in
                    var mask = Path(CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin))
                    mask.addRect(frame)
                    context.fill(mask, with: .color(.black.opacity(0.48)), style: FillStyle(eoFill: true))
                    context.stroke(Path(frame), with: .color(.black.opacity(0.45)), lineWidth: 3)
                    context.stroke(Path(frame), with: .color(.white), lineWidth: 1.5)
                    for x in [frame.minX, frame.maxX] {
                        for y in [frame.minY, frame.maxY] {
                            let handle = Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10))
                            context.fill(handle, with: .color(.white))
                            context.stroke(handle, with: .color(.black.opacity(0.45)))
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let initial = start ?? crop
                    start = initial
                    let point = CGPoint(x: (value.startLocation.x - margin) / scale, y: (value.startLocation.y - margin) / scale)
                    let delta = CGSize(width: value.translation.width / scale, height: value.translation.height / scale)
                    crop = initial.dragged(from: point, by: delta, handleRadius: margin / scale)
                }
                .onEnded { _ in start = nil })
            .frame(width: 480, height: 312)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
    }
}
