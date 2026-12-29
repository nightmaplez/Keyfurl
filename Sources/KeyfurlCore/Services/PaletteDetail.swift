public extension Entry {
    /// 共享选择面板只显示主机和已声明的选项，动态来源合并路径和查询参数。
    var paletteDetail: String? {
        guard kind == .website, let site = try? QueryTemplate.website(self), let host = site.base.host() else { return nil }
        var parts = [host]
        if let browser { parts.append(browser.name) }
        if let browserProfile { parts.append(browserProfile) }
        if privateBrowsing { parts.append(tr("隐私模式")) }
        if !site.template.sources.isEmpty {
            let sources = QuerySource.allCases.filter(site.template.sources.contains).map { source in
                switch source {
                case .clipboard: tr("剪贴板")
                case .selection: tr("选区")
                case .input: tr("手输")
                }
            }
            parts.append(sources.joined(separator: tr("、")))
        }
        return parts.joined(separator: " · ")
    }
}
