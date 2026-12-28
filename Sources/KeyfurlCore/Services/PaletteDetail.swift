public extension Entry {
    /// 共享选择面板只显示主机和已声明的选项，动态来源只取自独立的查询模板。
    var paletteDetail: String? {
        guard kind == .website, let host = URLNormalizer.normalize(value)?.host() else { return nil }
        var parts = [host]
        if let browser { parts.append(browser.name) }
        if let browserProfile { parts.append(browserProfile) }
        if privateBrowsing { parts.append(tr("隐私模式")) }
        if let query, let template = try? QueryTemplate(query) {
            let sources = QuerySource.allCases.filter(template.sources.contains).map { source in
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
