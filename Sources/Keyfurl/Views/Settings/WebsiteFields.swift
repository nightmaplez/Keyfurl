import KeyfurlCore
import SwiftUI

struct WebsiteFields: View {
    private struct AddressPrompt {
        let original: Entry
        let message: String
        let candidate: Entry?
    }

    @Binding var entry: Entry
    let draftRevision: Int
    @State private var address = WebsiteAddressEdit()
    @FocusState private var addressFocused: Bool
    @State private var prompt: AddressPrompt?

    private var issue: String? {
        if let invalid = address.invalid { return invalid.message }
        if entry.value.isEmpty && entry.query == nil { return nil }
        return ConfigStore.targetIssue(for: entry)
    }

    var body: some View {
        DetailRow(title: tr("网址")) {
            TextField("example.com", text: Binding(get: { address.invalid?.text ?? entry.value }, set: updateAddress))
                .multilineTextAlignment(.trailing).textFieldStyle(.plain)
                .frame(minWidth: 172, maxWidth: .infinity)
                .focused($addressFocused)
                .onSubmit {
                    if let invalid = address.invalid {
                        prompt = AddressPrompt(original: entry, message: invalid.message, candidate: nil)
                    } else { address = WebsiteAddressEdit() }
                }
                // 丢弃输入框中尚未确认的网址，取消后仍显示原草稿。
                .id(prompt != nil)
        }
        .onChange(of: addressFocused) {
            if !addressFocused && address.invalid == nil { address = WebsiteAddressEdit() }
        }
        .onChange(of: entry) {
            if let prompt, prompt.original != entry { self.prompt = nil }
            // 外部取消整个草稿后，不再显示旧的错误输入。
            if !entry.value.isEmpty && address.invalid != nil { address = WebsiteAddressEdit() }
        }
        .alert(prompt?.candidate == nil ? tr("请修正网址") : tr("替换网址和动态参数？"), isPresented: Binding(
            get: { prompt != nil }, set: { if !$0 { prompt = nil } }
        ), presenting: prompt) { notice in
            if let candidate = notice.candidate {
                Button(tr("替换"), role: .destructive) {
                    if entry == notice.original { entry = candidate }
                }
                Button(tr("取消"), role: .cancel) {}
            } else {
                Button(tr("好"), role: .cancel) {}
            }
        } message: { notice in
            Text(verbatim: notice.message)
        }
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(tr("动态参数")).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
                ForEach(QuerySource.allCases, id: \.self) { source in
                    Button { insert(source) } label: {
                        HStack(spacing: 4) {
                            Image(symbol: "plus", size: 9, weight: .medium)
                            Text(source.title).font(.system(size: 12))
                        }
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(tr("插入 \(source.token)"))
                    .accessibilityLabel(tr("插入\(source.title)"))
                }
            }.frame(minHeight: 28)
            if entry.query != nil {
                HStack(spacing: 8) {
                    TextField("q={input}", text: Binding(get: { entry.query ?? "" }, set: { entry.query = $0 }))
                        .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    IconButton(symbol: "xmark.circle", title: tr("移除动态参数")) { entry.query = nil }
                }
                Text(tr("触发时将参数内容发送给该网站。用 & 分隔多个参数。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(tr("网址路径也可使用 {input}、{clipboard} 和 {selection}。触发时会将内容发送给该网站。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
                if address.invalid != nil {
                    Button(tr("还原网址")) { address.restore(in: &entry) }.buttonStyle(.link)
                }
            }
        }.padding(.vertical, 12)
        Divider()
        BrowserPicker(browser: $entry.browser, profile: $entry.browserProfile, privateBrowsing: $entry.privateBrowsing)
    }

    private func insert(_ source: QuerySource) {
        var query = entry.query ?? ""
        if query.isEmpty { query = "q=" }
        else if query.hasSuffix("&") { query += source.rawValue + "=" }
        query += source.token
        entry.query = query
    }

    private func updateAddress(_ text: String) {
        prompt = address.update(text, in: &entry, draftRevision: draftRevision).map { change in
            AddressPrompt(original: entry, message: tr("替换后，触发时会向 \(change.host) 发送新参数。\n\n原参数来源　\(sourceNames(change.oldSources))\n新参数来源　\(sourceNames(change.newSources))"), candidate: change.candidate)
        }
    }

    private func sourceNames(_ sources: Set<QuerySource>) -> String {
        QuerySource.allCases.filter(sources.contains)
            .map { $0 == .input ? tr("手动输入") : $0.title }.joined(separator: tr("、"))
    }
}

struct BrowserPicker: View {
    @Binding var browser: WebBrowser?
    @Binding var profile: String?
    @Binding var privateBrowsing: Bool
    var loadProfiles: (WebBrowser) async throws -> [BrowserProfile] = { try await BrowserService.availableProfiles(for: $0) }
    @State private var installed: [WebBrowser] = []
    @State private var profiles: [BrowserProfile] = []
    @State private var loaded = false
    @State private var problem: BrowserError?
    @State private var retry = UUID()

    private var browserOptions: [(String, WebBrowser?)] {
        var choices: [(String, WebBrowser?)] = [(tr("系统默认浏览器"), nil)]
        choices += installed.map { ($0.name, Optional($0)) }
        if let browser, !installed.contains(browser) {
            choices.append((browser.name + tr("（未安装）"), browser))
        }
        return choices
    }

    private var profileOptions: [(String, String?)] {
        var choices: [(String, String?)] = [(tr("浏览器默认"), nil)]
        for item in profiles {
            let title = item.name == item.directory ? item.name : "\(item.name) · \(item.directory)"
            choices.append((title, item.directory))
        }
        if let profile, !profiles.contains(where: { $0.directory == profile }) {
            choices.append((profile + (loaded ? tr("（不可用）") : ""), profile))
        }
        return choices
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DetailRow(title: tr("浏览器")) {
                OptionPicker(tr("浏览器"), selection: Binding(get: { browser }, set: { selection in
                    guard selection != browser else { return }
                    browser = selection
                    profile = nil
                    privateBrowsing = false
                }), options: browserOptions).fixedSize()
            }
            if browser?.dataDirectory != nil {
                Divider()
                DetailRow(title: tr("浏览器资料"), subtitle: loaded && profiles.isEmpty && problem == nil ? tr("本机未找到可用资料") : nil) {
                    OptionPicker(tr("浏览器资料"), selection: $profile, options: profileOptions).frame(maxWidth: 240)
                }
                if let problem, let browser {
                    HStack(spacing: 12) {
                        Text(problem.localizedDescription).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if problem == .permissionDenied || problem == .wrongFile {
                            Button(tr("允许读取…")) {
                                do {
                                    if try BrowserService.requestAccess(to: browser) { retry = UUID() }
                                } catch { self.problem = .wrongFile }
                            }
                        } else { Button(tr("重试")) { retry = UUID() } }
                    }.padding(.bottom, 12)
                }
                Divider()
                DetailRow(title: tr("隐私模式"), subtitle: tr("由浏览器决定是否允许无痕窗口")) {
                    Toggle(tr("隐私模式"), isOn: $privateBrowsing)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(profiles.isEmpty && !privateBrowsing)
                }
            }
        }
        .task {
            let items = await Task.detached {
                WebBrowser.allCases.filter { BrowserService.application(for: $0) != nil }
            }.value
            if !Task.isCancelled { installed = items }
        }
        .task(id: (browser?.rawValue ?? "") + retry.uuidString) {
            profiles = []
            problem = nil
            loaded = false
            guard let browser, browser.dataDirectory != nil else { return }
            do {
                let result = try await loadProfiles(browser)
                guard !Task.isCancelled else { return }
                profiles = result
            } catch {
                guard !Task.isCancelled else { return }
                problem = error as? BrowserError ?? .unavailable
            }
            loaded = true
        }
    }
}
