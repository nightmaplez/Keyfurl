import AppKit
import KeyfurlCore
import SwiftUI

@MainActor
struct UpdateCheckSheet: View {
    let checker: UpdateChecker
    private var result: UpdateCheck? { checker.result }
    @State private var openFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: Brand.logo).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 17, weight: .semibold))
                    Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if openFailed {
                Label(tr("无法打开发布页，请检查默认浏览器。"), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack(spacing: 12) {
                switch result {
                case nil:
                    ProgressView().controlSize(.small).accessibilityLabel(title)
                    Spacer()
                    Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                case .current:
                    Spacer()
                    Button(tr("好")) { dismiss() }.keyboardShortcut(.defaultAction)
                case .available(_, let page):
                    Spacer()
                    Button(tr("稍后")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(tr("前往 GitHub 下载")) { open(page) }.keyboardShortcut(.defaultAction)
                case .failed:
                    Button(tr("查看发布页")) { open(UpdateCheck.releasesPage) }.buttonStyle(.link)
                    Spacer()
                    Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(tr("重试")) {
                        openFailed = false
                        checker.check()
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 416)
    }

    private func dismiss() { checker.isPresented = false }

    private var title: String {
        switch result {
        case nil: tr("正在检查更新…")
        case .current: tr("已是最新版本")
        case .available(let version, _): tr("发现新版本 Keyfurl \(version)")
        case .failed: tr("无法检查更新")
        }
    }

    private var message: String {
        switch result {
        case nil: tr("正在从 GitHub 获取 Keyfurl 的最新正式版信息。")
        case .current: tr("你正在使用 Keyfurl \(Brand.version)，目前没有可用的更新。")
        case .available: tr("当前版本为 \(Brand.version)。你可以在 GitHub 上查看更新说明并下载新版。")
        case .failed(.network): tr("无法连接到 GitHub。请检查网络连接后重试。")
        case .failed(.rateLimited): tr("GitHub 暂时限制了请求，请稍后重试。")
        case .failed(.noRelease): tr("在 GitHub 上找不到公开的正式版。")
        case .failed(.invalidRelease): tr("无法识别 GitHub 返回的版本信息。")
        case .failed(.unavailable): tr("GitHub 暂时无法提供更新信息，请稍后重试。")
        }
    }

    private func open(_ page: URL) {
        if NSWorkspace.shared.open(page) { dismiss() }
        else { openFailed = true }
    }
}
