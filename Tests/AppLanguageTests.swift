import AppKit
import SwiftUI
import XCTest
@testable import WindsifyMac

final class AppLanguageTests: XCTestCase {
    func testSharedPickerIncludesEveryLanguageWithDistinctNativeNames() {
        XCTAssertEqual(Set(AppLanguage.pickerOptions), Set(AppLanguage.allCases))
        XCTAssertEqual(AppLanguage.pickerOptions.count, AppLanguage.allCases.count)
        XCTAssertEqual(AppLanguage.traditionalChineseTaiwan.nativeName, "繁體中文（台灣）")
        XCTAssertEqual(AppLanguage.traditionalChineseHongKong.nativeName, "繁體中文（香港）")
    }

    @MainActor
    func testFreshInstallPickerChoicesPersistWithoutChangingOtherSettings() throws {
        for choice in AppLanguage.allCases {
            let suite = "WindsifyFirstLaunchTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set("owned-fixture", forKey: "unrelatedTestPreference")
            let store = AppLanguageStore(defaults: defaults, hasExistingInstallation: false)
            XCTAssertTrue(store.showsFirstLaunchChoice)
            XCTAssertEqual(store.selection, .system)
            store.select(choice)
            store.dismissFirstLaunchChoice()
            XCTAssertFalse(store.showsFirstLaunchChoice)
            XCTAssertEqual(defaults.string(forKey: AppLanguageStore.preferenceKey), choice.rawValue)
            let reopened = AppLanguageStore(defaults: defaults, hasExistingInstallation: false)
            XCTAssertEqual(reopened.selection, choice)
            XCTAssertFalse(reopened.showsFirstLaunchChoice)
            XCTAssertEqual(defaults.string(forKey: "unrelatedTestPreference"), "owned-fixture")
            if choice == .system {
                XCTAssertEqual(reopened.selection.resolvedIdentifier(preferredLanguages: ["zh-TW"]), "zh-Hant-TW")
                XCTAssertEqual(reopened.selection.resolvedIdentifier(preferredLanguages: ["zh-HK"]), "zh-Hant-HK")
            }
        }
    }

    func testPickerPreservesSettingsOrder() {
        XCTAssertEqual(AppLanguage.pickerOptions, [
            .system, .simplifiedChinese, .traditionalChineseTaiwan,
            .traditionalChineseHongKong, .japanese, .german, .korean,
            .french, .spanish, .brazilianPortuguese, .italian, .english
        ])
        XCTAssertEqual(Set(AppLanguage.pickerOptions.map(\.nativeName)).count, AppLanguage.allCases.count)
    }

    func testFirstLaunchLabelsResolveInEveryShippedLocalization() throws {
        for identifier in AppLanguage.supportedLocalizations {
            let path = try XCTUnwrap(Bundle.main.path(forResource: identifier, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in ["Language / 语言 / 語言", "Continue / 继续 / 繼續"] {
                XCTAssertEqual(bundle.localizedString(forKey: key, value: "MISSING", table: nil), key, identifier)
            }
        }
    }

    func testDynamicServiceMessagesTranslateWithoutChangingDiagnostics() {
        let locale = Locale(identifier: "zh-Hans")
        let raw = "Polar is temporarily busy. Try again in 12 seconds."
        XCTAssertEqual(L10n.message(raw, locale: locale), "Polar 暂时繁忙，请在 12 秒后重试。")
        XCTAssertEqual(L10n.message(raw, locale: Locale(identifier: "en")), raw)
        XCTAssertEqual(L10n.message("Window engine: Keychain operation failed with status -50.", locale: locale), "窗口引擎：钥匙串操作失败，状态码：-50。")
        XCTAssertEqual(L10n.message("Window action: fill", locale: locale), "窗口操作：填满可用区域")
        let invalid = "Polar no longer permits this license activation."
        let suffix = " Windsify could not save this status; keep the app open and try again while online."
        XCTAssertEqual(L10n.message(invalid + suffix, locale: locale), L10n.text(invalid, locale: locale) + L10n.text(suffix, locale: locale))
        XCTAssertEqual(L10n.message("Unknown OS error 123", locale: locale), "Unknown OS error 123")
    }

    func testSystemLanguageAndExplicitOverrides() {
        let preferences: [([String], String)] = [
            (["zh-CN", "en"], "zh-Hans"), (["zh-TW"], "zh-Hant-TW"),
            (["zh-HK"], "zh-Hant-HK"), (["zh-MO"], "zh-Hant-HK"),
            (["zh-Hant"], "zh-Hant"), (["zh-SG"], "zh-Hans"), (["zh"], "zh-Hans"),
            (["zh-Hant-TW"], "zh-Hant-TW"), (["zh-Hant-HK"], "zh-Hant-HK"),
            (["zh-Hans-TW"], "zh-Hans"), (["zh-Hant-CN"], "zh-Hant"),
            (["ru-RU", "zh-HK"], "zh-Hant-HK"), (["ru-RU", "en", "zh-TW"], "en"),
            (["ru-RU", "zh"], "zh-Hans"), ([], "en"),
            (["ja-JP"], "ja"), (["ja"], "ja"), (["de-DE"], "de"), (["de-AT", "en"], "de"),
            (["de-CH"], "de"), (["ko-KR"], "ko"), (["ko"], "ko"),
            (["ru-RU", "ko-KR", "en"], "ko"), (["en", "ja-JP"], "en"),
            (["fr-FR"], "fr"), (["fr-CA"], "fr"), (["es-ES"], "es"), (["es-MX"], "es"),
            (["pt-BR"], "pt-BR"), (["it-IT"], "it"), (["ru-RU", "it-CH", "en"], "it")
        ]
        for (languages, expected) in preferences {
            XCTAssertEqual(AppLanguage.system.resolvedIdentifier(preferredLanguages: languages), expected, "\(languages)")
        }
        for language in AppLanguage.allCases where language != .system {
            XCTAssertEqual(language.resolvedIdentifier(preferredLanguages: ["de-DE", "zh-HK"]), language.rawValue)
        }
    }

    func testGuidesUseTheResolvedLanguageWithoutChangingNeutralScriptIdentity() {
        for (language, path) in [(AppLanguage.english, "/guides"), (.simplifiedChinese, "/zh/guides"),
                                 (.traditionalChineseTaiwan, "/zh-tw/guides"), (.traditionalChineseHongKong, "/zh-hk/guides"),
                                 (.japanese, "/ja/guides"), (.german, "/de/guides"), (.korean, "/ko/guides"),
                                 (.french, "/fr/guides"), (.spanish, "/es/guides"), (.brazilianPortuguese, "/pt-br/guides"), (.italian, "/it/guides")] {
            XCTAssertEqual(language.userGuideURL(preferredLanguages: ["en"]).path, path)
        }
        XCTAssertEqual(AppLanguage.system.userGuideURL(preferredLanguages: ["zh-HK"]).path, "/zh-hk/guides")
        XCTAssertEqual(AppLanguage.system.resolvedIdentifier(preferredLanguages: ["zh-Hant"]), "zh-Hant")
        XCTAssertEqual(AppLanguage.system.userGuideURL(preferredLanguages: ["zh-Hant"]).path, "/zh-tw/guides")
    }

    @MainActor
    func testLanguagePersistsWithoutChangingExistingPreferences() throws {
        let suite = "WindsifyLanguageTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let existing: [String: Any] = ["windowManagementEnabled": true, "keyboardTranslationEnabled": false,
                                       "windowFillArea": "keepDockVisible", "licenseFixture": "untouched",
                                       "trialFirstLaunchAt": 12345, "interfaceLanguageInitialized": true]
        existing.forEach { defaults.set($0.value, forKey: $0.key) }
        let store = AppLanguageStore(defaults: defaults)
        XCTAssertEqual(store.selection, .english)
        XCTAssertFalse(store.showsFirstLaunchChoice)
        store.select(.simplifiedChinese)
        XCTAssertEqual(AppLanguageStore(defaults: defaults).selection, .simplifiedChinese)
        for language in [AppLanguage.traditionalChineseTaiwan, .traditionalChineseHongKong, .english] {
            store.select(language)
            let restarted = AppLanguageStore(defaults: defaults, hasExistingInstallation: false)
            XCTAssertEqual(restarted.selection, language)
            XCTAssertFalse(restarted.showsFirstLaunchChoice)
        }
        store.select(.system)
        for (key, value) in existing {
            XCTAssertEqual(defaults.object(forKey: key) as? NSObject, value as? NSObject)
        }
        defaults.set("unknown-future-language", forKey: AppLanguageStore.preferenceKey)
        XCTAssertEqual(AppLanguageStore(defaults: defaults).selection, .english)
        XCTAssertEqual(defaults.string(forKey: AppLanguageStore.preferenceKey), "unknown-future-language")
    }

    @MainActor
    func testLegacyFreeTrialAndPaidInstallationsStayEnglish() throws {
        for key in ["keyboardTranslationEnabled", "trialFirstLaunchAt", "runtimeWindowEngineRunning"] {
            let suite = "WindsifyLanguageTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(false, forKey: key) // Presence, not truthiness, identifies past use.
            let existing = AppLanguageStore.hasExistingInstallation(
                defaults: defaults, accessibilityGranted: false, fileExists: { _ in false }
            )
            XCTAssertTrue(existing, key)
            let store = AppLanguageStore(defaults: defaults, hasExistingInstallation: existing)
            XCTAssertEqual(store.selection.resolvedIdentifier(preferredLanguages: ["zh-CN"]), "en")
            XCTAssertFalse(store.showsFirstLaunchChoice)
            XCTAssertEqual(defaults.object(forKey: key) as? Bool, false)
        }
    }

    @MainActor
    func testFreshInstallOffersChoiceOnlyOnFirstLaunchEvenIfDismissedOrQuit() throws {
        for makeChoice in [false, true] {
            let suite = "WindsifyLanguageTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AppLanguageStore(defaults: defaults, hasExistingInstallation: false)
            XCTAssertTrue(store.showsFirstLaunchChoice)
            XCTAssertEqual(store.selection, .system)
            if makeChoice {
                store.select(.traditionalChineseHongKong)
                store.dismissFirstLaunchChoice()
                XCTAssertFalse(store.showsFirstLaunchChoice)
            }
            // No version parameter: restart and future language releases use the same marker.
            let next = AppLanguageStore(defaults: defaults, hasExistingInstallation: false)
            XCTAssertFalse(next.showsFirstLaunchChoice)
            XCTAssertEqual(next.selection, makeChoice ? .traditionalChineseHongKong : .system)
            defaults.removeObject(forKey: AppLanguageStore.preferenceKey)
            XCTAssertFalse(AppLanguageStore(defaults: defaults, hasExistingInstallation: false).showsFirstLaunchChoice)
        }
    }

    @MainActor
    func testFreshInstallFollowsSystemAndShowsPageInResolvedLanguage() throws {
        let cases: [([String], String)] = [
            (["zh-Hans-CN"], "zh-Hans"), (["zh-TW"], "zh-Hant-TW"), (["zh-HK"], "zh-Hant-HK"),
            (["pt-BR"], "pt-BR"), (["pt-PT"], "pt-BR"), (["ru-RU"], "en"), ([], "en")
        ]
        for (languages, expected) in cases {
            let suite = "WindsifyLanguageTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AppLanguageStore(defaults: defaults, hasExistingInstallation: false, preferredLanguages: { languages })
            XCTAssertTrue(store.showsFirstLaunchChoice, "\(languages)")
            XCTAssertEqual(store.selection, .system, "\(languages)")
            XCTAssertEqual(store.locale.identifier, expected, "\(languages)")
            XCTAssertEqual(defaults.string(forKey: AppLanguageStore.preferenceKey), "system")
            // The first-launch labels render from the same bundle lookup the page uses.
            let bundle = Bundle(for: AppLanguageStore.self)
            XCTAssertEqual(
                L10n.text("Follow System", locale: store.locale, bundle: bundle),
                L10n.text("Follow System", locale: Locale(identifier: expected), bundle: bundle)
            )
        }
    }

    @MainActor
    func testFollowSystemTracksSystemLanguageChangesWhileRunning() throws {
        let suite = "WindsifyLanguageTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var system = ["zh-TW"]
        let store = AppLanguageStore(defaults: defaults, hasExistingInstallation: false, preferredLanguages: { system })
        XCTAssertEqual(store.selection, .system)
        XCTAssertEqual(store.locale.identifier, "zh-Hant-TW")
        system = ["ja-JP"]
        XCTAssertEqual(store.locale.identifier, "ja")
        system = ["ru-RU"]
        XCTAssertEqual(store.locale.identifier, "en")
    }

    @MainActor
    func testExistingInstallationsAndStoredChoicesAreNotChangedByFollowSystemDefault() throws {
        // Upgrade from a version that never stored a choice, with a non-English system.
        let legacySuite = "WindsifyLanguageTests.\(UUID().uuidString)"
        let legacy = try XCTUnwrap(UserDefaults(suiteName: legacySuite))
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        legacy.set(true, forKey: "keyboardTranslationEnabled")
        let upgraded = AppLanguageStore(defaults: legacy, hasExistingInstallation: true, preferredLanguages: { ["zh-TW"] })
        XCTAssertEqual(upgraded.selection, .english)
        XCTAssertEqual(upgraded.locale.identifier, "en")
        XCTAssertFalse(upgraded.showsFirstLaunchChoice)
        XCTAssertEqual(legacy.string(forKey: AppLanguageStore.preferenceKey), "en")
        XCTAssertEqual(AppLanguageStore(defaults: legacy, hasExistingInstallation: true, preferredLanguages: { ["zh-TW"] }).selection, .english)
        // Stored choices, including an explicit English, survive on any system language.
        for stored in AppLanguage.allCases {
            let suite = "WindsifyLanguageTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(stored.rawValue, forKey: AppLanguageStore.preferenceKey)
            for existing in [true, false] {
                let store = AppLanguageStore(defaults: defaults, hasExistingInstallation: existing, preferredLanguages: { ["ja-JP"] })
                XCTAssertEqual(store.selection, stored)
                XCTAssertEqual(defaults.string(forKey: AppLanguageStore.preferenceKey), stored.rawValue)
            }
        }
    }

    @MainActor
    func testEveryExplicitChoiceSurvivesMigrationAndNeverPrompts() throws {
        for language in AppLanguage.allCases {
            let suite = "WindsifyLanguageTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(language.rawValue, forKey: AppLanguageStore.preferenceKey)
            let store = AppLanguageStore(defaults: defaults, hasExistingInstallation: false)
            XCTAssertEqual(store.selection, language)
            XCTAssertFalse(store.showsFirstLaunchChoice)
        }
    }

    @MainActor
    func testInstallEvidenceUsesPermissionAndDurableFilesWithoutReadingCredentials() throws {
        let suite = "WindsifyLanguageTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertFalse(AppLanguageStore.hasExistingInstallation(defaults: defaults, accessibilityGranted: false, home: home))
        let mirror = home.appendingPathComponent("Library/Application Support/Windsify Mac")
        try FileManager.default.createDirectory(at: mirror, withIntermediateDirectories: true)
        XCTAssertTrue(AppLanguageStore.hasExistingInstallation(defaults: defaults, accessibilityGranted: false, home: home))
        XCTAssertTrue(AppLanguageStore.hasExistingInstallation(defaults: defaults, accessibilityGranted: true, fileExists: { _ in false }))
        XCTAssertTrue(AppLanguageStore.hasExistingInstallation(defaults: defaults, accessibilityGranted: false, fileExists: { _ in throw CocoaError(.fileReadNoPermission) }))
    }

    func testBundledChineseAndEnglishWithSafeFallback() throws {
        let bundle = Bundle.main
        XCTAssertEqual(L10n.text("Language", locale: Locale(identifier: "zh-Hans"), bundle: bundle), "语言")
        XCTAssertEqual(L10n.text("Language", locale: Locale(identifier: "en"), bundle: bundle), "Language")
        for identifier in ["ja", "de", "ko", "fr", "es", "pt-BR", "it"] {
            XCTAssertNotEqual(L10n.text("Language", locale: Locale(identifier: identifier), bundle: bundle), "Language", identifier)
            XCTAssertEqual(L10n.text("Untranslated future message", locale: Locale(identifier: identifier), bundle: bundle), "Untranslated future message")
        }
        XCTAssertEqual(L10n.text("Untranslated future message", locale: Locale(identifier: "zh-Hans"), bundle: bundle), "Untranslated future message")
        let englishURL = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "en"))
        let english = try XCTUnwrap(NSDictionary(contentsOf: englishURL) as? [String: String])
        let pattern = try NSRegularExpression(pattern: "%[0-9$]*[a-z@]+")
        let tokens: (String) -> [String] = { value in
            pattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).map { (value as NSString).substring(with: $0.range) }.sorted()
        }
        for identifier in AppLanguage.supportedLocalizations {
            let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: identifier))
            // Require the actual resource, rather than a development-language fallback.
            XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, identifier + ".lproj")
            let translations = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
            XCTAssertEqual(Set(english.keys), Set(translations.keys), identifier)
            let localizedBundle = try XCTUnwrap(Bundle(path: url.deletingLastPathComponent().path))
            for key in english.keys {
                let value = try XCTUnwrap(translations[key])
                XCTAssertEqual(tokens(english[key]!), tokens(value), "Format mismatch: \(identifier): \(key)")
                XCTAssertFalse(value.isEmpty, "Empty translation: \(identifier): \(key)")
                XCTAssertEqual(L10n.text(key, locale: Locale(identifier: identifier), bundle: bundle), value)
                XCTAssertEqual(localizedBundle.localizedString(forKey: key, value: key, table: nil), value)
            }
        }
        for (identifier, shortcut, copy) in [("zh-Hant", "快捷鍵說明", "複製報告"),
                                            ("zh-Hant-TW", "快速鍵說明", "拷貝報告"),
                                            ("zh-Hant-HK", "快捷鍵說明", "複製報告")] {
            let locale = Locale(identifier: identifier)
            XCTAssertEqual(L10n.text("Shortcut Help", locale: locale, bundle: bundle), shortcut)
            XCTAssertEqual(L10n.text("Copy report", locale: locale, bundle: bundle), copy)
            XCTAssertEqual(L10n.text("Accessibility", locale: locale, bundle: bundle), "輔助使用")
            XCTAssertEqual(L10n.text("Copy and paste with Ctrl+C and Ctrl+V in the VS Code terminal", locale: locale, bundle: bundle),
                           "在 VS Code 終端機裡用 Ctrl+C、Ctrl+V \(copy == "拷貝報告" ? "拷貝" : "複製")貼上")
            XCTAssertEqual(L10n.message("Polar is temporarily busy. Try again in 12 seconds.", locale: locale), "Polar 暫時繁忙，請在 12 秒後重試。")
            XCTAssertEqual(L10n.text("Untranslated future message", locale: locale, bundle: bundle), "Untranslated future message")
        }
    }
}

final class SettingCopyTests: XCTestCase {
    /// Every visible settings row and group has a title in all shipped languages.
    func testEverySettingTitleExistsInEveryLanguage() throws {
        let bundle = Bundle.main
        let englishURL = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "en"))
        let english = try XCTUnwrap(NSDictionary(contentsOf: englishURL) as? [String: String])
        let groups = ["Keyboard", "Window Management", "VS Code", "Accessibility", "Windsify never records what you type."]
        let keys = SettingCopy.allCases.flatMap { [$0.title] + [$0.detail].compactMap { $0 } } + groups
        XCTAssertEqual(AppLanguage.supportedLocalizations.count, 12)
        for identifier in AppLanguage.supportedLocalizations {
            let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: identifier))
            let table = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
            for key in keys {
                let value = try XCTUnwrap(table[key], "Missing \(identifier): \(key)")
                XCTAssertFalse(value.isEmpty, "\(identifier): \(key)")
                if identifier != "en", key != "VS Code" {
                    XCTAssertNotEqual(value, english[key], "Untranslated \(identifier): \(key)")
                }
            }
        }
    }

    /// Titles explain themselves; only the VS Code terminal row needs small text.
    func testOnlyTheTerminalRowHasSmallText() {
        XCTAssertEqual(SettingCopy.allCases.filter { $0.detail != nil }, [.vscodeTerminal])
    }

    func testEngineStatusRowsAppearOnlyWhenShortcutsCannotRun() {
        typealias V = SettingStatusVisibility
        XCTAssertFalse(V.showsEngineStatus(enabled: true, running: true, permissionMissing: false, blockedByConflict: false))
        XCTAssertFalse(V.showsEngineStatus(enabled: false, running: false, permissionMissing: false, blockedByConflict: false))
        XCTAssertTrue(V.showsEngineStatus(enabled: true, running: false, permissionMissing: false, blockedByConflict: false))
        XCTAssertTrue(V.showsEngineStatus(enabled: false, running: false, permissionMissing: true, blockedByConflict: false))
        XCTAssertTrue(V.showsEngineStatus(enabled: true, running: true, permissionMissing: true, blockedByConflict: false))
        XCTAssertTrue(V.showsEngineStatus(enabled: false, running: false, permissionMissing: false, blockedByConflict: true))
        XCTAssertTrue(V.showsEngineStatus(enabled: true, running: false, permissionMissing: false, blockedByConflict: true))
    }
}

#if canImport(Sparkle)
extension AppLanguageTests {
    /// Opt-in evidence only; normal gates never create screenshots or show windows.
    @MainActor
    func testFirstLaunchLanguageScreenshots() throws {
        guard let directory = ProcessInfo.processInfo.environment["WINDSIFY_LANGUAGE_SCREENSHOTS"] else { return }
        XCTAssertTrue(InputRuntimeSafety.isTestHost)
        guard CGSessionCopyCurrentDictionary() != nil else {
            XCTFail("Onboarding screenshots require a macOS GUI session. Rerun this test in the desktop session.")
            return
        }
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for identifier in ["en", "zh-Hant"] {
            let suite = "WindsifyLanguageScreenshots.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            // Pin the system language so the evidence does not depend on the test machine.
            let language = AppLanguageStore(defaults: defaults, hasExistingInstallation: false, preferredLanguages: { ["en"] })
            XCTAssertTrue(language.showsFirstLaunchChoice)
            // A fresh install preselects Follow System; show zh-Hant only after an explicit choice.
            if identifier == "zh-Hant" { language.select(.traditionalChineseTaiwan) }
            let fixture = LanguageScreenshotFixture()
            let state = AppState(
                windowEngine: fixture, keyboardEngine: fixture,
                windowCommandHandler: fixture, windowPlacementConfigurer: fixture,
                accessibilityAuthorizer: fixture, conflictDiagnostics: fixture,
                launchAtLoginManager: fixture, productAccessService: fixture,
                defaults: defaults
            )
            // Match WindsifyMacApp's onboarding scene: 520 pt wide, content-sized height.
            let view = AccessibilityOnboardingView(appState: state)
                .environmentObject(language)
                .environment(\.locale, language.locale)
                .frame(width: 520)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            defer { window.close() }
            try saveLanguageScreenshot(host, to: output.appendingPathComponent("\(identifier)-closed.png"))
            print("Onboarding \(identifier): \(host.bounds.size)")
            XCTAssertFalse(fixture.isRunning)
        }
    }

    @MainActor
    private func saveLanguageScreenshot(_ view: NSView, to url: URL) throws {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}

@MainActor
private final class LanguageScreenshotFixture: AppEngineControlling, WindowCommandHandling,
    WindowPlacementConfiguring, AccessibilityAuthorizing, ConflictDiagnosing,
    LaunchAtLoginManaging, ProductAccessServicing {
    var isRunning = false
    nonisolated var isTrusted: Bool { false }
    nonisolated var isEnabled: Bool { false }
    var windowFillArea: WindowFillArea = .keepDockVisible
    func start() throws { XCTFail("Screenshot must not start input engines") }
    func stop() {}
    func perform(_ command: WindowCommand) throws { XCTFail("Screenshot must not move windows") }
    nonisolated func requestAccess() { XCTFail("Screenshot must not request permissions") }
    nonisolated func scan() -> [ConflictFinding] { [] }
    nonisolated func setEnabled(_ enabled: Bool) throws { XCTFail("Screenshot must not change login settings") }
    func currentSnapshot() -> ProductAccessSnapshot {
        ProductAccessSnapshot(state: .expired(.trialEnded), hasStoredLicense: false, message: nil)
    }
    func validateStoredLicense() async -> ProductAccessSnapshot { currentSnapshot() }
    func activateLicense(key: String, label: String) async -> ProductAccessSnapshot { currentSnapshot() }
    func deactivateLicense() async -> ProductAccessSnapshot { currentSnapshot() }
    func removeStoredLicense() -> ProductAccessSnapshot { currentSnapshot() }
}
#endif

extension AppLanguageTests {
    @MainActor
    func testEachLegacyInstallationMarkerAlone() throws {
        let suite = "LegacyReleaseHistory.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for key in [AppLanguageStore.initializedKey, AppLanguageStore.preferenceKey,
                    "runtimeAccessibilityGranted", "keyboardTranslationEnabled"] {
            defaults.removePersistentDomain(forName: suite)
            let value: Any = key == AppLanguageStore.preferenceKey ? "en" : false
            defaults.set(value, forKey: key)
            let launch = LaunchPreferences(defaults: defaults, current: "1.4.32", existing: true)
            XCTAssertTrue(launch.history.prepare([ReleaseEntry<Never>(version: "1.4.32", title: "Feature")]), key)
            XCTAssertNil(defaults.object(forKey: ReleaseHistory.key))
        }
    }

    @MainActor
    func testUpdateHistoryBeforeLanguageInitialization() throws {
        let suite = "ReleaseHistory.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = ["1.4.9", "1.4.32", "1.5.0"].map { ReleaseEntry<Never>(version: $0, title: $0) }
        func launch(_ version: String) -> [String] {
            let history = LaunchPreferences(defaults: defaults, current: version, existing: false).history
            let entries = history.entries(catalog, automatic: true)
            XCTAssertEqual(history.prepare(catalog), !entries.isEmpty)
            if !entries.isEmpty {
                XCTAssertEqual(ReleaseHistory(defaults: defaults, current: version)
                    .entries(catalog, automatic: true).count, entries.count)
                history.record()
            }
            return entries.map(\.version)
        }
        XCTAssertEqual(launch("1.4.10"), [])
        XCTAssertEqual(launch("1.4.31"), [])
        XCTAssertEqual(launch("1.5.1"), ["1.4.32", "1.5.0"])
        XCTAssertEqual(launch("1.5.1"), [])
        XCTAssertEqual(launch("1.4.9"), [])
        XCTAssertEqual(launch("1.5.1"), [])
        defaults.removeObject(forKey: ReleaseHistory.key)
        XCTAssertEqual(launch("1.4.32"), ["1.4.9", "1.4.32"])
        XCTAssertEqual(launch("1.4.32"), [])
    }
}
