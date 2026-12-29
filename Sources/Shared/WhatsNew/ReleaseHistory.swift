import Foundation

struct ReleaseEntry<Control>: Identifiable {
    let version: String
    let title: String
    var detail: String? = nil
    var control: Control? = nil

    var id: String { version + "/" + title }

    // Both editions include these entries. Edition-specific controls live in
    // the target that owns them and never enter the shared source export.
    static func shared(locale: Locale) -> [Self] { [] }
}

@MainActor
struct ReleaseHistory {
    static let windowID = "whats-new"
    static let key = "lastLaunchedMarketingVersion"
    private let defaults: UserDefaults
    let current: String
    let previous: String?

    // Capture before language initialization and engine startup write defaults.
    init(defaults: UserDefaults = .standard,
         current: String = AppVersionPresentation().shortVersion) {
        self.defaults = defaults
        self.current = current
        let returning = [AppLanguageStore.initializedKey, AppLanguageStore.preferenceKey,
                         "runtimeAccessibilityGranted", "keyboardTranslationEnabled"]
            .contains { defaults.object(forKey: $0) != nil }
        previous = defaults.string(forKey: Self.key) ?? (returning ? "0" : nil)
    }

    func entries<C>(_ catalog: [ReleaseEntry<C>], automatic: Bool) -> [ReleaseEntry<C>] {
        catalog.filter { item in
            guard item.version.compare(current, options: .numeric) != .orderedDescending else { return false }
            guard automatic else { return true }
            guard let previous else { return false }
            return item.version.compare(previous, options: .numeric) == .orderedDescending
        }
    }

    func prepare<C>(_ catalog: [ReleaseEntry<C>]) -> Bool {
        guard !InputRuntimeSafety.isTestHost || defaults !== UserDefaults.standard else { return false }
        if !entries(catalog, automatic: true).isEmpty { return true }
        record()
        return false
    }

    var recorded: Bool { defaults.string(forKey: Self.key) == current }

    func record() {
        if let previous, previous.compare(current, options: .numeric) != .orderedAscending { return }
        defaults.set(current, forKey: Self.key)
    }
}

/// Both app targets must capture the old preferences before language setup
/// writes the marker that distinguishes an upgrade from a fresh installation.
@MainActor
struct LaunchPreferences {
    let history: ReleaseHistory
    let language: AppLanguageStore

    init(defaults: UserDefaults = .standard,
         current: String = AppVersionPresentation().shortVersion,
         existing: Bool? = nil) {
        history = ReleaseHistory(defaults: defaults, current: current)
        language = AppLanguageStore(
            defaults: defaults,
            hasExistingInstallation: existing ?? AppLanguageStore.hasExistingInstallation(defaults: defaults)
        )
    }
}
