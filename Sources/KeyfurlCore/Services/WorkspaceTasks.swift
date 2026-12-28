import Foundation

/// 同一工作区可以连续触发，每次启动分别登记，挂起时一起取消。
@MainActor
public final class WorkspaceTasks {
    private var tasks = [UUID: Task<Void, Never>]()
    public var isEmpty: Bool { tasks.isEmpty }

    public init() {}

    @discardableResult
    public func start(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task { [weak self] in
            defer { self?.tasks[id] = nil }
            guard !Task.isCancelled else { return }
            await operation()
        }
        tasks[id] = task
        return task
    }

    public func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    public static func run(_ targets: [WorkspaceTarget],
                           open: @MainActor (Entry) async throws -> Void) async throws -> WorkspaceReport {
        var report = WorkspaceReport()
        for (index, target) in targets.enumerated() {
            try Task.checkCancellation()
            do { try await open(target.entry) }
            catch is CancellationError { throw CancellationError() }
            catch { report.failed(target, at: index) }
        }
        // 系统已接收的请求仍可能在唤醒后才返回，取消后不再展示旧的失败汇总。
        try Task.checkCancellation()
        return report
    }
}
