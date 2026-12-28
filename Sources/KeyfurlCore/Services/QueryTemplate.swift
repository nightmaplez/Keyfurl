import Foundation

public struct WebsiteQueryReplacement: Sendable {
    public let candidate: Entry
    public let host: String
    public let oldSources: Set<QuerySource>
    public let newSources: Set<QuerySource>
}

/// 一次网址编辑可能先改主机，再逐字输入占位符。保留编辑开始时的网址供还原。
public struct WebsiteAddressEdit {
    private var revision = 0
    private var originalValue: String?
    public private(set) var invalid: (text: String, message: String)?

    public init() {}

    public mutating func update(_ text: String, in entry: inout Entry,
                                draftRevision: Int = 0) -> WebsiteQueryReplacement? {
        // ⌘S 可保留焦点，只有草稿重新载入才使同次编辑的还原起点失效。
        if revision != draftRevision {
            revision = draftRevision
            originalValue = nil
        }
        let original = originalValue ?? entry.value
        do {
            let replacement = try entry.updateWebsiteAddress(text)
            if replacement != nil { entry.value = original }
            invalid = nil
            // 已拆出动态参数或等待确认时，下一次输入从新的草稿开始。
            originalValue = entry.value == text ? original : nil
            return replacement
        } catch {
            originalValue = original
            invalid = (text, error.localizedDescription)
            // 错误原文只留在输入框。清空目标，让保存和「立即测试」都无法使用此前的半截网址。
            entry.value = ""
            return nil
        }
    }

    public mutating func restore(in entry: inout Entry) {
        if let originalValue { entry.value = originalValue }
        self = WebsiteAddressEdit()
    }
}

public extension Entry {
    /// 模板冲突时只返回候选，确认前不改动原草稿。片段中的问号属于页面内路由。
    mutating func updateWebsiteAddress(_ text: String) throws -> WebsiteQueryReplacement? {
        let scalars = text.unicodeScalars
        let fragment = scalars.firstIndex(of: "#") ?? scalars.endIndex
        let parts = scalars[..<fragment].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let base = String(parts[0])
        let parameters = parts.count == 2 ? String(parts[1]) : ""
        guard !QuerySource.allCases.contains(where: { base.utf8.contains($0.token.utf8) })
        else { throw QueryError.invalidTemplate }
        // 仅在编辑时检查查询原文，拼错或未闭合的占位符也必须通过模板校验。
        guard parameters.unicodeScalars.contains(where: { $0 == "{" || $0 == "}" }) else {
            value = text
            return nil
        }

        let template = try QueryTemplate(parameters)
        guard template.sources.count == 1 else { throw QueryError.multipleAddressSources }
        var candidate = self
        candidate.value = base + String(scalars[fragment...])
        candidate.query = parameters
        if let query, query != parameters {
            guard let old = try? QueryTemplate(query) else { throw QueryError.invalidExistingTemplate }
            guard let host = URLNormalizer.normalize(candidate.value)?.host() else { throw QueryError.invalidURL }
            return WebsiteQueryReplacement(candidate: candidate, host: host,
                                           oldSources: old.sources, newSources: template.sources)
        }
        self = candidate
        return nil
    }
}

public enum QuerySource: String, CaseIterable, Sendable {
    case clipboard, selection, input

    public var token: String { "{" + rawValue + "}" }
    public var title: String {
        switch self {
        case .clipboard: tr("剪贴板")
        case .selection: tr("所选文本")
        case .input: tr("输入")
        }
    }
}

public enum QueryError: LocalizedError {
    case invalidTemplate, invalidURL, tooLong, missing(QuerySource)
    case invalidExistingTemplate, multipleAddressSources

    public var errorDescription: String? {
        switch self {
        case .invalidTemplate: tr("请按 q={input} 的格式填写参数。值中的占位符只支持 {input}、{clipboard} 和 {selection}。普通花括号请写成 %7B 和 %7D。")
        case .invalidExistingTemplate: tr("当前动态参数无效。请先修正或移除现有参数，再更改网址。")
        case .multipleAddressSources: tr("网址中只能使用一种动态来源。如需多种来源，请在「动态参数」中编辑。")
        case .invalidURL: tr("请填写有效的 HTTP 或 HTTPS 网址。")
        case .tooLong: tr("查询内容过长，请缩短后再试。")
        case .missing(let source): tr("没有可用的\(source.title)内容。")
        }
    }
}

/// 先解析固定结构，再一次性替换值。替换结果永远不参与模板解析。
public struct QueryTemplate: Sendable {
    private enum Part: Sendable {
        case literal(String), source(QuerySource)
    }
    private let parts: [Part]
    public let sources: Set<QuerySource>
    private static let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static let limit = 16 * 1024

    public init(_ text: String) throws {
        guard text.utf8.count <= 4096 else { throw QueryError.tooLong }
        guard !text.contains("#"), !text.contains("?"), text.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw QueryError.invalidTemplate }
        var parts = [Part]()
        var sources = Set<QuerySource>()
        for field in text.split(separator: "&", omittingEmptySubsequences: false) {
            guard let equals = field.firstIndex(of: "=") else { throw QueryError.invalidTemplate }
            let name = field[..<equals]
            guard !name.isEmpty, !name.contains(where: { "{}".contains($0) || $0.isWhitespace })
            else { throw QueryError.invalidTemplate }
            let prefix = parts.isEmpty ? "" : "&"
            parts.append(.literal(prefix + Self.encodeLiteral(name) + "="))
            var value = field[field.index(after: equals)...]
            while let opening = value.firstIndex(of: "{") {
                let literal = value[..<opening]
                guard !literal.contains("}"), let closing = value[opening...].firstIndex(of: "}"),
                      let source = QuerySource(rawValue: String(value[value.index(after: opening)..<closing]))
                else { throw QueryError.invalidTemplate }
                if !literal.isEmpty { parts.append(.literal(Self.encodeLiteral(literal))) }
                sources.insert(source)
                parts.append(.source(source))
                value = value[value.index(after: closing)...]
            }
            guard !value.contains("}") else { throw QueryError.invalidTemplate }
            if !value.isEmpty { parts.append(.literal(Self.encodeLiteral(value))) }
        }
        guard !sources.isEmpty else { throw QueryError.invalidTemplate }
        self.parts = parts
        self.sources = sources
    }

    public func resolve(base: String, values: [QuerySource: String]) throws -> URL {
        guard let url = URLNormalizer.normalize(base),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw QueryError.invalidURL }
        var query = components.percentEncodedQuery ?? ""
        if !query.isEmpty { query.append("&") }
        var encoded = [QuerySource: String]()
        for source in sources {
            guard let value = values[source], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw QueryError.missing(source) }
            guard value.utf8.count <= Self.limit else { throw QueryError.tooLong }
            encoded[source] = Self.encode(value)
        }
        for part in parts {
            switch part {
            case .literal(let text): query += text
            case .source(let source): query += encoded[source] ?? ""
            }
            guard query.utf8.count <= Self.limit else { throw QueryError.tooLong }
        }
        components.percentEncodedQuery = query
        guard let result = components.url, let checked = URLNormalizer.normalize(result.absoluteString),
              checked.host == url.host, checked.scheme == url.scheme, checked.port == url.port
        else { throw QueryError.invalidURL }
        guard checked.absoluteString.utf8.count <= Self.limit else { throw QueryError.tooLong }
        return checked
    }

    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func encodeLiteral(_ text: Substring) -> String {
        // 粘贴的网址可能已经编码。动态内容走 encode，始终按原始文本处理。
        let literal = String(text)
        return encode(literal.removingPercentEncoding ?? literal)
    }
}
