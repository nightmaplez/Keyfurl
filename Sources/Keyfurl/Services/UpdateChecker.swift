import KeyfurlCore
import Observation

@MainActor @Observable
final class UpdateChecker {
    @ObservationIgnored var fetch: @MainActor () async -> UpdateCheck = {
        await UpdateCheck.check(currentVersion: Brand.version)
    }
    @ObservationIgnored private var task: Task<Void, Never>?
    private(set) var result: UpdateCheck?

    // 表单关闭后 SwiftUI 仍可能持有视图，直接按展示状态取消请求。
    var isPresented = false {
        didSet {
            guard isPresented != oldValue else { return }
            if isPresented {
                check()
            } else {
                task?.cancel()
                task = nil
            }
        }
    }

    func check() {
        guard isPresented, task == nil else { return }
        result = nil
        task = Task { [weak self, fetch] in
            guard !Task.isCancelled else { return }
            let response = await fetch()
            guard !Task.isCancelled else { return }
            self?.result = response
            self?.task = nil
        }
    }
}
