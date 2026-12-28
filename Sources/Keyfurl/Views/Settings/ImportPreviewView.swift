import KeyfurlCore
import SwiftUI

struct ImportPreviewView: View {
    let preview: ImportPreview

    @MainActor
    static func accessory(for preview: ImportPreview) -> NSView {
        let view = NSHostingView(rootView: ImportPreviewView(preview: preview))
        view.setFrameSize(view.fittingSize)
        return view
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            globalSettings
            section(tr("导入的场景（\(preview.profiles.count)）")) {
                ForEach(preview.profiles, id: \.name) { profile in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(verbatim: profile.name)
                                .lineLimit(1).truncationMode(.middle).help(profile.name)
                            if profile.isActive {
                                Text(tr("导入后启用")).font(.callout).foregroundStyle(.secondary).fixedSize()
                            }
                        }
                        appList(tr("直达键限定应用"), profile.includedApps)
                        appList(tr("直达键排除应用"), profile.excludedApps)
                    }
                }
            }
            if !preview.destinations.isEmpty {
                section(tr("执行查询时的发送目标（\(preview.destinations.count)）")) {
                    ForEach(preview.destinations, id: \.host) { destination in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(verbatim: destination.host).frame(maxWidth: .infinity, alignment: .leading)
                            Text(destination.sources.map(\.title).joined(separator: tr("、")))
                                .font(.callout).foregroundStyle(.secondary).fixedSize()
                        }
                    }
                }
                Text(tr("预览也会列出停用项，不会读取剪贴板或所选文本。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 360, alignment: .leading)
    }

    private var globalSettings: some View {
        let ids = preview.doNotDisturbPreview
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(tr("引导键")).fontWeight(.semibold)
                Keycaps(symbols: preview.leader.symbols, height: 20).fixedSize()
                Spacer(minLength: 8)
                Text(tr("双击修饰键")).fontWeight(.semibold)
                Text(preview.doubleTap?.title ?? tr("关闭"))
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(tr("免打扰名单（\(preview.doNotDisturbCount)）")).fontWeight(.semibold)
                    if preview.doNotDisturbCount > ids.count {
                        Text(tr("仅列前 \(ids.count) 项")).font(.callout).foregroundStyle(.secondary)
                    }
                }
                ForEach(ids, id: \.self) { id in
                    Text(verbatim: id).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(id)
                }
            }
        }
    }

    @ViewBuilder
    private func appList(_ title: String, _ ids: [String]) -> some View {
        if !ids.isEmpty {
            let summary = ids.prefix(3).joined(separator: tr("、")) + (ids.count > 3 ? tr(" 等 \(ids.count) 个应用") : "")
            Text("\(title) · \(summary)").font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).help(summary)
        }
    }

    // 分别限制列表高度，避免场景过多时把发送目标和确认按钮挤出屏幕。
    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        let limit: CGFloat = preview.destinations.isEmpty ? 120 : 96
        let list = VStack(alignment: .leading, spacing: 8, content: rows)
            .frame(maxWidth: .infinity, alignment: .leading)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).fontWeight(.semibold)
            ViewThatFits(in: .vertical) {
                list.fixedSize(horizontal: false, vertical: true)
                ScrollView { list }.frame(height: limit)
            }.frame(maxHeight: limit).fixedSize(horizontal: false, vertical: true)
        }
    }
}
