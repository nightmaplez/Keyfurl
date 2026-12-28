import Foundation
import Observation
import os

/// 仅切换界面文案。配置中的名称、路径和网址不参与查表。
public enum InterfaceLanguage: String, CaseIterable, Sendable {
    case chinese = "zh-Hans"
    case english = "en"

    public var title: String {
        switch self {
        case .chinese: "简体中文"
        case .english: "English"
        }
    }

    // SwiftUI 跟踪读取，配置校验与同步也可在后台安全读取当前语言。
    @Observable fileprivate final class Selection: Sendable {
        private let storage = OSAllocatedUnfairLock(initialState: InterfaceLanguage.chinese)

        var value: InterfaceLanguage {
            get {
                access(keyPath: \.value)
                return storage.withLock { $0 }
            }
            set {
                withMutation(keyPath: \.value) { storage.withLock { $0 = newValue } }
            }
        }
    }

    private static let selection = Selection()
    public static var current: Self { selection.value }

    @MainActor public func apply() {
        if Self.current != self { Self.selection.value = self }
    }

    // 打包版随主应用分发，SwiftPM 构建和测试使用独立资源包。
    private static let englishBundle: Bundle = {
        if Bundle.main.bundleIdentifier == "app.keyfurl.Keyfurl" { return .main }
        return .module
    }()

    public func text(_ source: String.LocalizationValue) -> String {
        switch self {
        case .chinese: String(localized: source, locale: Locale(identifier: rawValue))
        case .english: String(localized: source, table: "English", bundle: Self.englishBundle,
                              locale: Locale(identifier: rawValue))
        }
    }
}

/// 中文原文作为本地化键，插值由 Foundation 格式化，保留动态内容。
public func tr(_ source: String.LocalizationValue) -> String {
    InterfaceLanguage.current.text(source)
}
