import Foundation

public struct QueryFallback: Sendable {
    public enum Selection: Sendable {
        case denied, unavailable, text(String), prompt(QueryFallback)
    }

    public let host: String
    private let base: URL
    private let template: QueryTemplate

    public static func selection(for template: QueryTemplate, base: URL, trusted: Bool,
                                 secureInput: Bool, read: () -> String?) -> Selection {
        guard trusted, !secureInput else { return .denied }
        guard let text = read() else { return .unavailable }
        // 只有成功读到空字符串才确认没有选区。读取失败或选中了空白字符时保留原提示。
        if text.isEmpty, template.sources == [.selection], let host = base.host() {
            return .prompt(QueryFallback(host: host, base: base, template: template))
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unavailable }
        return .text(text)
    }

    public func resolve(_ submission: String?) throws -> URL {
        guard let submission, !submission.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw CancellationError() }
        return try template.resolve(base: base.absoluteString, values: [.selection: submission])
    }
}
