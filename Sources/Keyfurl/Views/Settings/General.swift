import SwiftUI
import KeyfurlCore
import ServiceManagement

struct General: View {
    let editor: SettingsState
    private var model: AppModel { editor.model }
    private var permissions: PermissionManager { model.permissions }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(tr("通用设置")).font(.system(size: 24, weight: .semibold))
                DisplaySettings(display: model.display)
                ProfileManager(editor: editor)
                Card {
                    DetailRow(title: tr("全局引导键"), subtitle: tr("点按右侧按键即可更改")) {
                        Button { editor.navigate(to: .leader) } label: {
                            HStack {
                                Keycaps(symbols: model.config.leader.symbols, height: 24)
                                Image(symbol: "chevron.right").foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                    Divider()
                    ModifierPreferences(model: model)
                    Divider()
                    DetailRow(title: tr("登录时启动"), subtitle: permissions.loginStatus == .requiresApproval ? tr("需要在系统设置中允许登录项。") : nil) {
                        if permissions.loginStatus == .requiresApproval {
                            Button(tr("前往确认")) { SMAppService.openSystemSettingsLoginItems() }
                        }
                        Toggle(tr("登录时启动"), isOn: Binding(get: {
                            permissions.loginStatus == .enabled || permissions.loginStatus == .requiresApproval
                        }, set: { value in
                            do { try permissions.setLogin(value) }
                            catch { model.errorMessage = tr("无法更改登录项。\(error.localizedDescription)") }
                        })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
                QuietApplications(editor: editor)
                AccessCard(permissions: permissions)
                if CloudStorage.signedForCloud {
                    CloudPreferences(cloud: model.cloud)
                }
                Card {
                    DetailRow(title: tr("快捷键配置"), subtitle: tr("以 JSON 文件备份或迁移")) {
                        Button(tr("导入…")) { editor.importConfig() }
                        Button(tr("导出…")) { editor.exportConfig() }
                    }
                    Divider()
                    DetailRow(title: tr("重置")) {
                        Button(tr("恢复示例")) { editor.replace(with: .sample, action: tr("恢复示例")) }
                        Button(tr("清空"), role: .destructive) { editor.replace(with: .empty, action: tr("清空所有项目")) }
                    }
                }
                HStack(spacing: 12) {
                    Image(nsImage: Brand.logo).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tr("关于 Keyfurl")).font(.system(size: 15, weight: .semibold))
                        Text(tr("版本 ") + Brand.version).foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer(minLength: 8)
                    Button(tr("检查更新…")) { editor.updates.isPresented = true }
                        .disabled(model.recording)
                }
            }
            .frame(maxWidth: 672, alignment: .leading)
            .padding(32).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct DisplaySettings: View {
    @Bindable var display: DisplayPreferences

    var body: some View {
        Card {
            DetailRow(title: tr("外观")) {
                Picker(tr("外观"), selection: $display.appearance) {
                    ForEach(InterfaceAppearance.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 220)
            }
            Divider()
            DetailRow(title: tr("语言")) {
                OptionPicker(tr("语言"), selection: $display.language,
                             options: InterfaceLanguage.allCases.map { ($0.title, $0) })
                    .frame(width: 160)
            }
        }
    }
}

private struct CloudPreferences: View {
    let cloud: CloudSync

    var body: some View {
        Card {
            DetailRow(title: tr("iCloud 同步"), subtitle: tr("同步全部场景与全局配置，包含网址和本机路径。登录项和权限留在本机。")) {
                Toggle(tr("iCloud 同步"), isOn: Binding(get: { cloud.enabled }, set: cloud.setEnabled))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if let message = cloud.message {
                HStack(spacing: 12) {
                    Label(message, systemImage: cloud.needsAttention ? "icloud.slash" : "icloud")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if cloud.enabled {
                        Button(cloud.needsAttention ? tr("重试") : tr("立即同步")) { cloud.request() }.buttonStyle(.link)
                    }
                }.padding(.bottom, 12)
            }
            if let file = cloud.conflict {
                HStack {
                    Label(tr("检测到并发更改，已保留冲突副本。"), systemImage: "doc.on.doc")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }.padding(.bottom, 12)
            }
        }
    }
}
