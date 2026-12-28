import Foundation
import KeyfurlCore
import Security

enum CloudFailure: LocalizedError {
    case unsigned, noAccount, accountChanged, containerUnavailable, waiting, unreadable, uploadPending

    var errorDescription: String? {
        switch self {
        case .unsigned: tr("当前签名没有 iCloud Drive 权限。可继续使用本机配置和 JSON 导入导出。")
        case .noAccount: tr("请先在系统设置中登录 iCloud 并启用 iCloud Drive。")
        case .accountChanged: tr("iCloud 账号已更换。为保护本机数据，请确认账号后重新开启。")
        case .containerUnavailable: tr("iCloud Drive 暂不可用。更改保存在本机，恢复连接后重试。")
        case .waiting: tr("正在等待 iCloud Drive 下载最新版本。本机配置仍可使用。")
        case .unreadable: tr("无法读取完整云端版本，已保留原件。请检查 iCloud Drive。")
        case .uploadPending: tr("已写入本机 iCloud Drive，正在等待上传。")
        }
    }
}

/// 系统文件协调与下载工作在主线程之外串行处理，账号和传输由 iCloud Drive 管理。
actor CloudStorage {
    static let containerID = "iCloud.app.keyfurl.Keyfurl"
    static let fileName = "Keyfurl.json"

    static var signedForCloud: Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let containers = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.ubiquity-container-identifiers" as CFString, nil
              ) as? [String],
              let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil)
                as? [String] else { return false }
        return containers.contains(containerID) && services.contains("CloudDocuments")
    }

    static var account: String? {
        guard let token = FileManager.default.ubiquityIdentityToken,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
        else { return nil }
        return ConfigSync.digest(data)
    }

    func documentURL() throws -> URL {
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: Self.containerID)
        else { throw CloudFailure.containerUnavailable }
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        return documents.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    func reconcile(local: URL, expected: Config, remote: URL, common: String?,
                   initial: String?, account: String?) throws -> (SyncResult, Bool) {
        try Task.checkCancellation()
        let manager = FileManager.default
        if let account, Self.account != account { throw CloudFailure.accountChanged }
        // iCloud 占位文件和过期缓存不是空容器，下载完成前绝不能上传覆盖。
        let placeholder = remote.deletingLastPathComponent().appendingPathComponent(".\(remote.lastPathComponent).icloud")
        if manager.fileExists(atPath: placeholder.path) {
            try manager.startDownloadingUbiquitousItem(at: remote)
            throw CloudFailure.waiting
        }
        var fresh = remote
        fresh.removeAllCachedResourceValues()
        if manager.isUbiquitousItem(at: fresh) {
            let info = try fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey])
            if let problem = info.ubiquitousItemDownloadingError { throw problem }
            guard info.ubiquitousItemDownloadingStatus == .current else {
                try manager.startDownloadingUbiquitousItem(at: fresh)
                throw CloudFailure.waiting
            }
        }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var problem: NSError?
        var outcome: Result<SyncResult, Error>?
        coordinator.coordinate(writingItemAt: fresh, options: .forMerging, error: &problem) { url in
            outcome = Result {
                try Task.checkCancellation()
                if let account, Self.account != account { throw CloudFailure.accountChanged }
                let unresolved = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
                let versions = unresolved.map { version in
                    SyncFileVersion(url: version.url, date: version.modificationDate)
                }
                let result = try ConfigSync.reconcile(local: local, expected: expected, remote: url,
                                                      common: common, initial: initial, versions: versions)
                // 保存所有不同版本、写入胜出版本后，才标记系统冲突已解决。
                for version in unresolved { version.isResolved = true }
                return result
            }
        }
        if let problem { throw problem }
        guard let outcome else { throw CloudFailure.unreadable }
        let result = try outcome.get()
        fresh.removeAllCachedResourceValues()
        if manager.isUbiquitousItem(at: fresh) {
            let info = try fresh.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey])
            if let problem = info.ubiquitousItemUploadingError { throw problem }
            return (result, info.ubiquitousItemIsUploaded != true)
        }
        return (result, false)
    }
}
