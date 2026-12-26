import AppKit
import Combine
import Foundation

enum FreeAccessibilityStatus: Equatable {
    case granted
    case notGranted
}

protocol FreeInputEngine: AnyObject {
    var isRunning: Bool { get }
    func start() throws
    func stop()
}

extension CGEventTapController: FreeInputEngine {}

protocol FreeMenuEngine: AnyObject {
    func start(requestAccess: Bool) throws
    func stop()
}

extension ApplicationMenuKeyController: FreeMenuEngine {}

@MainActor
final class FreeAppState: ObservableObject {
    private enum PreferenceKey {
        static let keyboardTranslationEnabled =
            "keyboardTranslationEnabled"
    }

    @Published private(set) var keyboardTranslationEnabled: Bool
    @Published private(set) var keyboardEngineIsRunning = false
    @Published private(set) var accessibilityStatus: FreeAccessibilityStatus
    @Published private(set) var conflicts: [ConflictFinding] = []
    @Published private(set) var launchAtLoginEnabled: Bool
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var codeEditorMigrationMessage: String?
    let shortcutSupport = ShortcutSupportModel()

    private let keyboardController: any FreeInputEngine
    private let applicationMenuKeyController: any FreeMenuEngine
    private let accessibilityAuthorizer: any AccessibilityAuthorizing
    private let conflictDiagnostics: any ConflictDiagnosing
    private let launchAtLoginManager: any LaunchAtLoginManaging
    private let defaults: UserDefaults
    private let isActive: @MainActor () -> Bool
    private var menuAccessPending = false
    private var showingKeyboardError = false
    private var hasActivated = false
    private var healthSubscription: AnyCancellable?

    init(
        accessibilityAuthorizer: any AccessibilityAuthorizing =
            SystemAccessibilityAuthorizer(),
        conflictDiagnostics: any ConflictDiagnosing =
            ConflictDiagnostics(),
        launchAtLoginManager: any LaunchAtLoginManaging =
            SystemLaunchAtLoginManager(),
        defaults: UserDefaults = .standard,
        keyboard: any FreeInputEngine = CGEventTapController(),
        menu: any FreeMenuEngine = ApplicationMenuKeyController(),
        isActive: @escaping @MainActor () -> Bool = { NSApplication.shared.isActive }
    ) {
        self.accessibilityAuthorizer = accessibilityAuthorizer
        self.conflictDiagnostics = conflictDiagnostics
        self.launchAtLoginManager = launchAtLoginManager
        self.isActive = isActive
        self.defaults = defaults
        keyboardController = keyboard
        applicationMenuKeyController = menu

        keyboardTranslationEnabled = defaults.object(
            forKey: PreferenceKey.keyboardTranslationEnabled
        ) as? Bool ?? false
        accessibilityStatus = accessibilityAuthorizer.isTrusted
            ? .granted
            : .notGranted
        launchAtLoginEnabled = launchAtLoginManager.isEnabled
        if let keyboardController = keyboard as? CGEventTapController {
            keyboardController.windowActionsEnabled = false
            keyboardController.shortcutTestHandler = { [weak shortcutSupport] type, event in
                MainActor.assumeIsolated { shortcutSupport?.intercept(type: type, event: event) }
            }
            keyboardController.shortcutDecisionObserver = { [weak shortcutSupport] event, stroke, context, decision, milliseconds in
                MainActor.assumeIsolated {
                    shortcutSupport?.observeLive(event: event, stroke: stroke, context: context,
                                                 decision: decision, contextMilliseconds: milliseconds)
                }
            }
        }
        shortcutSupport.statusProvider = { [weak self] in
            guard let self else { return ShortcutSupportStatus() }
            return ShortcutSupportStatus(keyboardEnabled: self.keyboardTranslationEnabled,
                                         keyboardRunning: self.keyboardEngineIsRunning,
                                         accessibilityGranted: self.accessibilityStatus == .granted,
                                         conflictIDs: self.relevantConflicts.map(\.id),
                                         blockedByConflict: self.keyboardIsBlockedByConflicts)
        }
    }

    var relevantConflicts: [ConflictFinding] {
        conflicts.filter {
            $0.affectedCapabilities.contains(.keyboardTranslation)
        }
    }

    var keyboardIsBlockedByConflicts: Bool {
        relevantConflicts.contains { $0.blocksKeyboardTranslation }
    }

    var engineStatus: String {
        if keyboardEngineIsRunning {
            return "Running"
        }
        if keyboardIsBlockedByConflicts {
            return "Paused by conflict"
        }
        if accessibilityStatus == .notGranted {
            return "Waiting for permission"
        }
        return "Stopped"
    }

    // Automatic startup failures raise no alert, so the menu names the state.
    var menuStatus: String? {
        keyboardTranslationEnabled && !keyboardEngineIsRunning ? engineStatus : nil
    }

    func startMonitoring(_ checks: AnyPublisher<Void, Never>) {
        healthSubscription = checks.sink { [weak self] in
            guard let self, self.keyboardTranslationEnabled else { return }
            let trusted = self.accessibilityAuthorizer.isTrusted
            guard trusted != (self.accessibilityStatus == .granted)
                    || (trusted && !self.keyboardController.isRunning)
                    || (trusted && self.menuAccessPending && self.isActive())
                    || self.conflictDiagnostics.configurationChanged() else { return }
            self.refresh()
        }
        refresh()
    }

    func activate() {
        guard !InputRuntimeSafety.isTestHost else { return }
        guard !hasActivated else {
            settingsDidAppear()
            return
        }
        hasActivated = true
        if !InputRuntimeSafety.isTestHost {
            do {
                if try VSCodeLegacyCleanup.remove() {
                    codeEditorMigrationMessage = "Old VS Code shortcuts were removed. Reload the VS Code window to restore native behavior."
                }
            } catch { codeEditorMigrationMessage = error.localizedDescription }
        }
        settingsDidAppear()
    }

    func settingsDidAppear() {
        menuAccessPending = keyboardTranslationEnabled
        refresh()
    }

    func refresh(userInitiated: Bool = false) {
        accessibilityStatus = accessibilityAuthorizer.isTrusted
            ? .granted
            : .notGranted
        conflicts = conflictDiagnostics.scan()
        launchAtLoginEnabled = launchAtLoginManager.isEnabled
        reconcileKeyboardEngine(userInitiated: userInitiated)
    }

    func setKeyboardTranslationEnabled(_ isEnabled: Bool) {
        keyboardTranslationEnabled = isEnabled
        defaults.set(
            isEnabled,
            forKey: PreferenceKey.keyboardTranslationEnabled
        )
        reconcileKeyboardEngine(userInitiated: true)
    }

    func requestAccessibilityAccess() {
        accessibilityAuthorizer.requestAccess()
        refresh(userInitiated: true)
    }

    func setLaunchAtLoginEnabled(_ isEnabled: Bool) {
        showingKeyboardError = false
        do {
            try launchAtLoginManager.setEnabled(isEnabled)
            launchAtLoginEnabled = launchAtLoginManager.isEnabled
            lastErrorMessage = nil
        } catch {
            launchAtLoginEnabled = launchAtLoginManager.isEnabled
            lastErrorMessage = error.localizedDescription
        }
    }

    func clearError() {
        showingKeyboardError = false
        lastErrorMessage = nil
    }

    private func reconcileKeyboardEngine(userInitiated: Bool) {
        if userInitiated { menuAccessPending = keyboardTranslationEnabled }
        let shouldRun = keyboardTranslationEnabled
            && accessibilityStatus == .granted
            && !keyboardIsBlockedByConflicts

        guard shouldRun else {
            applicationMenuKeyController.stop()
            keyboardController.stop()
            keyboardEngineIsRunning = false
            return
        }

        do {
            if !keyboardController.isRunning {
                try keyboardController.start()
            }
            keyboardEngineIsRunning = keyboardController.isRunning
            guard keyboardEngineIsRunning else { return }
            if showingKeyboardError { clearError() }

            // Menu actions need not activate the app. Only deferred requests
            // wait for the foreground. Consume before calling HID to avoid re-entry.
            let requestAccess = menuAccessPending && (userInitiated || isActive())
            if requestAccess { menuAccessPending = false }
            try? applicationMenuKeyController.start(requestAccess: requestAccess)
        } catch {
            keyboardEngineIsRunning = false
            if userInitiated {
                showingKeyboardError = true
                lastErrorMessage = error.localizedDescription
            }
        }
    }
}
