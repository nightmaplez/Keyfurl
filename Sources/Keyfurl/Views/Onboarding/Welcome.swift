import KeyfurlCore
import SwiftUI

struct AccessCard: View {
    let permissions: PermissionManager
    @State private var showingHelp = false

    private var permissionName: String {
        if #available(macOS 27, *) { return tr("设备控制和数据访问") }
        return tr("辅助功能")
    }

    var body: some View {
        Card {
            HStack(spacing: 12) {
                Image(symbol: permissions.trusted ? "checkmark.circle.fill" : "accessibility", size: 24)
                    .foregroundStyle(permissions.trusted ? Color.green : Color.accentColor)
                VStack(alignment: .leading, spacing: 6) {
                    Text(permissions.trusted ? tr("辅助功能已授权") : tr("允许键盘导航"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(permissions.trusted ? tr("支持菜单单键选择、读取选区、窗口轮换和可选的修饰键双击。") : tr("授权后可用单键选择、读取选区、轮换窗口和双击修饰键。未授权仍可用组合键和鼠标。"))
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if !permissions.trusted {
                        Button(tr("已开启仍未生效？")) {
                            permissions.refresh()
                            showingHelp = !permissions.trusted
                        }
                        .buttonStyle(.link).font(.callout)
                        .popover(isPresented: $showingHelp) { recoveryHelp }
                    }
                }
                Spacer(minLength: 4)
                if !permissions.trusted {
                    Button(tr("打开系统设置")) { permissions.openAccessibility() }
                        .controlSize(.large)
                }
            }
            .padding(.vertical, 16)
        }
        .onChange(of: permissions.trusted) { _, _ in showingHelp = false }
    }

    private var recoveryHelp: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("当前 Keyfurl 仍未获得权限")).font(.headline)
            Text(tr("移动或重新签名后，系统可能仍保留旧的授权记录。"))
            Text(tr("在系统设置的「\(permissionName)」中选中 Keyfurl，点减号移除。再点加号添加当前应用，开启开关后返回这里。"))
            Button(tr("在访达中显示当前应用")) {
                showingHelp = false
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 280, alignment: .leading).padding(16)
    }
}

struct Welcome: View {
    let model: AppModel
    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Image(nsImage: Brand.logo).resizable().frame(width: 104, height: 104)
                Text(tr("欢迎使用 Keyfurl")).font(.system(size: 28, weight: .semibold))
                Text(tr("版本 ") + Brand.version).font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Keycaps(symbols: model.config.leader.symbols, height: 28)
                Image(symbol: "chevron.right").foregroundStyle(.tertiary)
                Keycaps(symbols: ["A"], height: 28)
                Image(symbol: "chevron.right").foregroundStyle(.tertiary)
                Keycaps(symbols: ["S"], height: 28)
            }
            Text(tr("按引导键展开菜单，再依次按 A、S 切换到 Safari。"))
                .foregroundStyle(.secondary)
            AccessCard(permissions: model.permissions)
            Button {
                model.needsWelcome = false
            } label: { Text(tr("开始使用")).frame(minWidth: 144) }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large).buttonStyle(.borderedProminent)
            Text(tr("关闭窗口后，Keyfurl 会留在菜单栏。"))
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 464).padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            let language: InterfaceLanguage = model.display.language == .chinese ? .english : .chinese
            Button { model.display.language = language } label: {
                Label(language.title, systemImage: "globe")
            }
            .buttonStyle(.link).padding(.top, 8).padding(.trailing, 24)
        }
    }
}
