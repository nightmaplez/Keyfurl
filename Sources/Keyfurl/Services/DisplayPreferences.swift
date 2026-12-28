import AppKit
import KeyfurlCore
import Observation

enum InterfaceAppearance: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: tr("跟随系统")
        case .light: tr("浅色")
        case .dark: tr("深色")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// 显示偏好只属于本机。临时配置默认不加载或写入用户的偏好。
@MainActor @Observable
final class DisplayPreferences {
    private enum Key {
        static let appearance = "Keyfurl.appearance"
        static let language = "Keyfurl.language"
    }

    private let defaults: UserDefaults?
    @ObservationIgnored var languageChanged: () -> Void = {}

    var appearance: InterfaceAppearance {
        didSet {
            guard appearance != oldValue else { return }
            defaults?.set(appearance.rawValue, forKey: Key.appearance)
            NSApp.appearance = appearance.appearance
        }
    }

    var language: InterfaceLanguage {
        didSet {
            guard language != oldValue else { return }
            defaults?.set(language.rawValue, forKey: Key.language)
            language.apply()
            languageChanged()
        }
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        appearance = defaults?.string(forKey: Key.appearance).flatMap(InterfaceAppearance.init) ?? .system
        language = defaults?.string(forKey: Key.language).flatMap(InterfaceLanguage.init) ?? .chinese
        if defaults != nil {
            language.apply()
            NSApp.appearance = appearance.appearance
        }
    }
}
