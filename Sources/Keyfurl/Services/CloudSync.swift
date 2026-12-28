import AppKit
import KeyfurlCore
import Network
import Observation

@MainActor @Observable
final class CloudSync {
    private enum Key {
        static let enabled = "Keyfurl.iCloud.enabled"
        static let account = "Keyfurl.iCloud.account"
        static let common = "Keyfurl.iCloud.common"
        static let initial = "Keyfurl.iCloud.initial"
    }

    private(set) var enabled = false
    // 状态可以跨语言切换保留，展示时再生成当前语言的文案。
    private var messageText: (() -> String)?
    var message: String? { messageText?() }
    private(set) var needsAttention = false
    private(set) var conflict: URL?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let local: URL
    @ObservationIgnored private let preferences: UserDefaults?
    @ObservationIgnored private let storage = CloudStorage()
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var watchers = [NSObjectProtocol]()
    @ObservationIgnored private var documentWatchers = [NSObjectProtocol]()
    @ObservationIgnored private var queryID = UUID()
    @ObservationIgnored private var connection: NWPathMonitor?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var remote: URL?
    @ObservationIgnored private var gathered = false
    @ObservationIgnored private var deferred = false

    init(local: URL) {
        self.local = local
        // 独立测试和临时配置绝不能读写实际同步偏好，也不能接入真实云容器。
        preferences = local == ConfigStore.defaultURL ? .standard : nil
    }

    func attach(_ model: AppModel) {
        self.model = model
        if model.needsWelcome, let bytes = try? ConfigStore.encoded(model.config) {
            preferences?.set(ConfigSync.digest(bytes), forKey: Key.initial)
            preferences?.removeObject(forKey: Key.common)
        }
        guard preferences?.bool(forKey: Key.enabled) == true else { return }
        enable(restoring: true)
    }

    func setEnabled(_ newValue: Bool) {
        if newValue { enable(restoring: false) }
        else {
            stop()
            preferences?.set(false, forKey: Key.enabled)
            messageText = nil
            needsAttention = false
        }
    }

    private func enable(restoring: Bool) {
        guard !enabled else { return }
        guard let preferences, CloudStorage.signedForCloud else {
            show(CloudFailure.unsigned)
            return
        }
        if !restoring {
            guard let account = CloudStorage.account else { show(CloudFailure.noAccount); return }
            if preferences.string(forKey: Key.account) != account { preferences.removeObject(forKey: Key.common) }
            preferences.set(account, forKey: Key.account)
            preferences.set(true, forKey: Key.enabled)
        }
        enabled = true
        observe()
        request()
    }

    private func observe() {
        let center = NotificationCenter.default
        watchers.append(center.addObserver(forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.disconnectDocument()
                self?.request()
            }
        })
        watchers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                           queue: .main) { [weak self] _ in
            Task { @MainActor in self?.request() }
        })
        watchers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                                           queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resumeIfDeferred() }
        })
        let path = NWPathMonitor()
        path.pathUpdateHandler = { [weak self] status in
            if status.status == .satisfied { Task { @MainActor in self?.request() } }
        }
        path.start(queue: DispatchQueue.global(qos: .utility))
        connection = path
    }

    private func watchDocument(at url: URL) throws {
        let query = NSMetadataQuery()
        query.operationQueue = .main
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, CloudStorage.fileName)
        query.notificationBatchingInterval = 0.6
        let center = NotificationCenter.default
        let token = UUID()
        queryID = token
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            documentWatchers.append(center.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.queryID == token else { return }
                    if name == .NSMetadataQueryDidFinishGathering { self.gathered = true }
                    self.request()
                }
            })
        }
        self.query = query
        remote = url
        gathered = false
        guard query.start() else {
            disconnectDocument()
            throw CloudFailure.containerUnavailable
        }
    }

    func localDidChange() {
        preferences?.removeObject(forKey: Key.initial)
        request()
    }

    func resumeIfDeferred() {
        if deferred { request() }
    }

    /// 仅由保存、文件变动、联网、登录和用户操作驱动，短时间内的通知合并成一次。
    func request() {
        guard enabled else { return }
        task?.cancel()
        task = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(300))
                try await self?.synchronize()
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.enabled, !Task.isCancelled else { return }
                if case CloudFailure.accountChanged = error {
                    self.setEnabled(false)
                }
                self.show(error)
            }
        }
    }

    private func synchronize() async throws {
        guard let model, let preferences, enabled else { return }
        guard let account = CloudStorage.account else { throw CloudFailure.noAccount }
        guard preferences.string(forKey: Key.account) == account else { throw CloudFailure.accountChanged }
        if remote == nil {
            messageText = { tr("正在连接 iCloud Drive…") }
            let url = try await storage.documentURL()
            try Task.checkCancellation()
            try watchDocument(at: url)
            return
        }
        guard let remote, gathered else { return }
        guard model.canApplySync else { waitForEditing(); return }
        deferred = false
        let expected = model.config
        let (result, uploading) = try await storage.reconcile(
            local: local, expected: expected, remote: remote, common: preferences.string(forKey: Key.common),
            initial: preferences.string(forKey: Key.initial), account: account
        )
        try Task.checkCancellation()
        guard enabled, CloudStorage.account == account else { throw CloudFailure.accountChanged }
        guard model.canApplySync, model.config == expected else { waitForEditing(); return }
        if let file = result.conflicts.last { conflict = file }
        if let incoming = result.incoming {
            guard model.installFromCloud(incoming) else { throw CloudFailure.unreadable }
            preferences.removeObject(forKey: Key.initial)
        }
        preferences.set(result.common, forKey: Key.common)
        needsAttention = false
        messageText = { uploading ? CloudFailure.uploadPending.localizedDescription : tr("配置已同步到 iCloud Drive。") }
    }

    private func waitForEditing() {
        deferred = true
        messageText = { tr("当前操作结束或草稿处理后，将自动继续同步。") }
    }

    private func show(_ error: Error) {
        needsAttention = true
        messageText = { error.localizedDescription }
    }

    private func disconnectDocument() {
        query?.stop()
        query = nil
        remote = nil
        gathered = false
        queryID = UUID()
        documentWatchers.forEach(NotificationCenter.default.removeObserver)
        documentWatchers.removeAll()
    }

    func stop() {
        enabled = false
        deferred = false
        task?.cancel()
        task = nil
        disconnectDocument()
        watchers.forEach(NotificationCenter.default.removeObserver)
        watchers.removeAll()
        connection?.cancel()
        connection = nil
    }
}
