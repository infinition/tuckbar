import Foundation

public enum ToggleIconStyle: String, Codable, CaseIterable, Sendable {
    case infinity
    case chevron
    case dot
}

public enum RevealStyle: String, Codable, CaseIterable, Sendable {
    case inline
    case popupBar
    case popupList
}

public struct TuckBarSettings: Codable, Equatable, Sendable {
    public var autoCollapseSeconds: Int
    public var collapseAtLaunch: Bool
    public var iconStyle: ToggleIconStyle
    public var revealStyle: RevealStyle
    public var popupIconSize: Int
    public var useGlassEffect: Bool
    public var showNotificationBadge: Bool
    public var showDividerWhenExpanded: Bool
    public var launchAtLogin: Bool
    public var language: AppLanguage
    public var hasCompletedOnboarding: Bool
    public var pinnedHiddenBundleIDs: [String]
    public var excludedBundleIDs: [String]

    public static let allowedAutoCollapseSeconds = [0, 5, 10, 15, 30]
    public static let minPopupIconSize = 14
    public static let maxPopupIconSize = 36
    public static let defaultPopupIconSize = 20

    public static func clampedPopupIconSize(_ value: Int) -> Int {
        min(max(value, minPopupIconSize), maxPopupIconSize)
    }

    public init(
        autoCollapseSeconds: Int = 10,
        collapseAtLaunch: Bool = true,
        iconStyle: ToggleIconStyle = .infinity,
        revealStyle: RevealStyle = .inline,
        popupIconSize: Int = defaultPopupIconSize,
        useGlassEffect: Bool = true,
        showNotificationBadge: Bool = false,
        showDividerWhenExpanded: Bool = true,
        launchAtLogin: Bool = false,
        language: AppLanguage = .system,
        hasCompletedOnboarding: Bool = false,
        pinnedHiddenBundleIDs: [String] = [],
        excludedBundleIDs: [String] = []
    ) {
        self.autoCollapseSeconds = Self.allowedAutoCollapseSeconds.contains(autoCollapseSeconds)
            ? autoCollapseSeconds : 10
        self.collapseAtLaunch = collapseAtLaunch
        self.iconStyle = iconStyle
        self.revealStyle = revealStyle
        self.popupIconSize = Self.clampedPopupIconSize(popupIconSize)
        self.useGlassEffect = useGlassEffect
        self.showNotificationBadge = showNotificationBadge
        self.showDividerWhenExpanded = showDividerWhenExpanded
        self.launchAtLogin = launchAtLogin
        self.language = language
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.pinnedHiddenBundleIDs = Array(Set(pinnedHiddenBundleIDs)).sorted()
        self.excludedBundleIDs = Array(Set(excludedBundleIDs)).sorted()
    }

    private enum CodingKeys: String, CodingKey {
        case autoCollapseSeconds
        case collapseAtLaunch
        case iconStyle
        case revealStyle
        case popupIconSize
        case useGlassEffect
        case showNotificationBadge
        case showDividerWhenExpanded
        case launchAtLogin
        case language
        case hasCompletedOnboarding
        case pinnedHiddenBundleIDs
        case excludedBundleIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawAuto = try c.decodeIfPresent(Int.self, forKey: .autoCollapseSeconds) ?? 10
        self.autoCollapseSeconds = Self.allowedAutoCollapseSeconds.contains(rawAuto) ? rawAuto : 10
        self.collapseAtLaunch = try c.decodeIfPresent(Bool.self, forKey: .collapseAtLaunch) ?? true
        self.iconStyle = try c.decodeIfPresent(ToggleIconStyle.self, forKey: .iconStyle) ?? .infinity
        self.revealStyle = try c.decodeIfPresent(RevealStyle.self, forKey: .revealStyle) ?? .inline
        let rawIconSize = try c.decodeIfPresent(Int.self, forKey: .popupIconSize) ?? Self.defaultPopupIconSize
        self.popupIconSize = Self.clampedPopupIconSize(rawIconSize)
        self.useGlassEffect = try c.decodeIfPresent(Bool.self, forKey: .useGlassEffect) ?? true
        self.showNotificationBadge = try c.decodeIfPresent(Bool.self, forKey: .showNotificationBadge) ?? false
        self.showDividerWhenExpanded = try c.decodeIfPresent(Bool.self, forKey: .showDividerWhenExpanded) ?? true
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        self.language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        self.hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        let decodedExcluded = Array(Set(try c.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? [])).sorted()
        let excludedSet = Set(decodedExcluded)
        let decodedPinned = Array(Set(try c.decodeIfPresent([String].self, forKey: .pinnedHiddenBundleIDs) ?? []))
            .filter { !excludedSet.contains($0) }
            .sorted()
        self.pinnedHiddenBundleIDs = decodedPinned
        self.excludedBundleIDs = decodedExcluded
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
