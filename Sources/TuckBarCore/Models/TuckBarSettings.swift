import Foundation

public enum ToggleIconStyle: String, Codable, CaseIterable, Sendable {
    case infinity
    case chevron
    case dot
}

public struct TuckBarSettings: Codable, Equatable, Sendable {
    public var autoCollapseSeconds: Int
    public var collapseAtLaunch: Bool
    public var iconStyle: ToggleIconStyle
    public var showDividerWhenExpanded: Bool
    public var launchAtLogin: Bool
    public var language: AppLanguage
    public var hasCompletedOnboarding: Bool

    public static let allowedAutoCollapseSeconds = [0, 5, 10, 15, 30]

    public init(
        autoCollapseSeconds: Int = 10,
        collapseAtLaunch: Bool = true,
        iconStyle: ToggleIconStyle = .infinity,
        showDividerWhenExpanded: Bool = true,
        launchAtLogin: Bool = false,
        language: AppLanguage = .system,
        hasCompletedOnboarding: Bool = false
    ) {
        self.autoCollapseSeconds = Self.allowedAutoCollapseSeconds.contains(autoCollapseSeconds)
            ? autoCollapseSeconds : 10
        self.collapseAtLaunch = collapseAtLaunch
        self.iconStyle = iconStyle
        self.showDividerWhenExpanded = showDividerWhenExpanded
        self.launchAtLogin = launchAtLogin
        self.language = language
        self.hasCompletedOnboarding = hasCompletedOnboarding
    }
}

public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String

    public init(defaults: UserDefaults = .standard, storageKey: String = "com.infinition.TuckBar.settings.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func load() -> TuckBarSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(TuckBarSettings.self, from: data) else {
            return TuckBarSettings()
        }
        return decoded
    }

    public func save(_ settings: TuckBarSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
