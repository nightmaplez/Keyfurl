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
            entry.value = original
            let replacement = try entry.updateWebsiteAddress(text)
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
    var allQuerySources: Set<QuerySource> {
        guard kind == .website else { return [] }
        return (try? QueryTemplate.website(self).template.sources) ?? []
    }

    /// 模板冲突时只返回候选，确认前不改动原草稿。片段中的问号属于页面内路由。
    mutating func updateWebsiteAddress(_ text: String) throws -> WebsiteQueryReplacement? {
        let scalars = text.unicodeScalars
        let fragment = scalars.firstIndex(of: "#") ?? scalars.endIndex
        let parts = scalars[..<fragment].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let base = String(parts[0])
        let parameters = parts.count == 2 ? String(parts[1]) : ""
        if base.unicodeScalars.contains(where: { $0 == "{" || $0 == "}" }) {
            _ = try QueryTemplate.website(Entry(kind: .website, value: base))
        }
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
            guard (try? QueryTemplate(query)) != nil else { throw QueryError.invalidExistingTemplate }
            guard let host = URLNormalizer.fixedHost(candidate.value) else { throw QueryError.invalidURL }
            return WebsiteQueryReplacement(candidate: candidate, host: host,
                                           oldSources: allQuerySources, newSources: candidate.allQuerySources)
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
    case invalidExistingTemplate, multipleAddressSources, dotSegment

    public var errorDescription: String? {
        switch self {
        case .invalidTemplate: tr("路径和参数值只支持 {input}、{clipboard} 和 {selection}。参数格式如 q={input}，普通花括号请写成 %7B 和 %7D。")
        case .invalidExistingTemplate: tr("当前动态参数无效。请先修正或移除现有参数，再更改网址。")
        case .multipleAddressSources: tr("网址中的查询参数只能使用一种动态来源。如需多种来源，请在「动态参数」中编辑。")
        case .invalidURL: tr("请填写有效的 HTTP 或 HTTPS 网址。")
        case .dotSegment: tr("动态路径段不能是「.」或「..」，浏览器会改变目标路径。请更换内容。")
        case .tooLong: tr("查询内容过长，请缩短后再试。")
        case .missing(let source): tr("没有可用的\(source.title)内容。")
        }
    }
}

/// 先解析固定结构，再一次性替换值。替换结果永远不参与模板解析。
public struct QueryTemplate: Sendable {
    private enum Part: Sendable {
        case literal(String), source(QuerySource)

        var isSource: Bool {
            if case .source = self { return true }
            return false
        }
    }
    private var parts = [Part]()
    private var path = [[Part]]()
    public private(set) var sources = Set<QuerySource>()
    private static let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static let pathLiteral = CharacterSet.urlPathAllowed.union(CharacterSet(charactersIn: "%;"))
    private static let limit = 16 * 1024

    public init(_ text: String) throws {
        guard text.utf8.count <= 4096 else { throw QueryError.tooLong }
        guard !text.contains("#"), !text.contains("?"), text.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw QueryError.invalidTemplate }
        for field in text.split(separator: "&", omittingEmptySubsequences: false) {
            guard let equals = field.firstIndex(of: "=") else { throw QueryError.invalidTemplate }
            let name = field[..<equals]
            guard !name.isEmpty, !name.contains(where: { "{}".contains($0) || $0.isWhitespace })
            else { throw QueryError.invalidTemplate }
            let prefix = parts.isEmpty ? "" : "&"
            parts.append(.literal(prefix + Self.encodeLiteral(name) + "="))
            parts += try parse(field[field.index(after: equals)...], literal: Self.encodeLiteral)
        }
        guard !sources.isEmpty else { throw QueryError.invalidTemplate }
    }

    private init() {}

    private mutating func parse(_ text: Substring, literal encode: (Substring) throws -> String) throws -> [Part] {
        var result = [Part]()
        var value = text
        while let opening = value.firstIndex(of: "{") {
            let literal = value[..<opening]
            guard !literal.contains("}"), let closing = value[opening...].firstIndex(of: "}"),
                  let source = QuerySource(rawValue: String(value[value.index(after: opening)..<closing]))
            else { throw QueryError.invalidTemplate }
            if !literal.isEmpty { result.append(.literal(try encode(literal))) }
            sources.insert(source)
            result.append(.source(source))
            value = value[value.index(after: closing)...]
        }
        guard !value.contains("}") else { throw QueryError.invalidTemplate }
        if !value.isEmpty { result.append(.literal(try encode(value))) }
        return result
    }

    public static func website(_ entry: Entry) throws -> (base: URL, template: Self) {
        let template = try entry.query.map(Self.init) ?? Self()
        return try template.addingPath(from: entry.value)
    }

    private func addingPath(from raw: String) throws -> (base: URL, template: Self) {
        guard let address = URLNormalizer.address(raw) else { throw QueryError.invalidURL }
        var template = self
        let path = address.path
        if template.path.isEmpty && (path.contains("{") || path.contains("}")) {
            guard path.utf8.count <= Self.limit else { throw QueryError.tooLong }
            for segment in path.split(separator: "/", omittingEmptySubsequences: false) {
                let parts = try template.parse(segment) { literal in
                    // 保留已转义字节，禁止占位符拼出半个百分号转义。
                    guard !literal.unicodeScalars.contains("%") || literal.range(of: "%(?![0-9a-fA-F]{2})", options: .regularExpression) == nil,
                          let text = literal.addingPercentEncoding(withAllowedCharacters: Self.pathLiteral)
                    else { throw QueryError.invalidTemplate }
                    return text
                }
                template.path.append(parts)
            }
        }
        return (address.url, template)
    }

    public func resolve(base: String, values: [QuerySource: String]) throws -> URL {
        let site = try addingPath(from: base)
        return try site.template.resolve(base: site.base, values: values)
    }

    public func resolve(base url: URL, values: [QuerySource: String]) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw QueryError.invalidURL }
        var encoded = [QuerySource: String]()
        for source in sources {
            guard let value = values[source], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw QueryError.missing(source) }
            guard value.utf8.count <= Self.limit else { throw QueryError.tooLong }
            encoded[source] = Self.encode(value)
        }
        func render(_ parts: [Part]) throws -> String {
            var result = ""
            for part in parts {
                switch part {
                case .literal(let text): result += text
                case .source(let source): result += encoded[source] ?? ""
                }
                guard result.utf8.count <= Self.limit else { throw QueryError.tooLong }
            }
            return result
        }
        if !path.isEmpty {
            var rendered = ""
            for (index, segment) in path.enumerated() {
                if index > 0 { rendered += "/" }
                let text = try render(segment)
                if segment.contains(where: \.isSource), Self.isDotSegment(text) { throw QueryError.dotSegment }
                rendered += text
                guard rendered.utf8.count <= Self.limit else { throw QueryError.tooLong }
            }
            components.percentEncodedPath = rendered
        }
        if !parts.isEmpty {
            let fixed = components.percentEncodedQuery ?? ""
            components.percentEncodedQuery = (fixed.isEmpty ? "" : fixed + "&") + (try render(parts))
        }
        guard let result = components.url, let checked = URLNormalizer.normalize(result.absoluteString),
              checked.host == url.host, checked.scheme == url.scheme, checked.port == url.port
        else { throw QueryError.invalidURL }
        guard checked.absoluteString.utf8.count <= Self.limit else { throw QueryError.tooLong }
        return checked
    }

    // 浏览器按 WHATWG 规则折叠点段，包括已转义的点和混合形式。只检查最终编码一次的段。
    static func isDotSegment(_ encoded: String) -> Bool {
        switch encoded.lowercased() {
        case ".", "..", "%2e", ".%2e", "%2e.", "%2e%2e": true
        default: false
        }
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
