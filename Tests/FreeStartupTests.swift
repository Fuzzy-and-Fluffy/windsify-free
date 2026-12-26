import Combine
import XCTest
@testable import WindsifyMac

@MainActor
final class FreeStartupTests: XCTestCase {
    private final class Engine: FreeInputEngine {
        var fails = false
        var starts = 0
        var enabledOnStart = true
        var isRunning = false
        func start() throws {
            starts += 1
            if fails { throw CGEventTapControllerError.eventTapCreationFailed }
            isRunning = enabledOnStart
        }
        func stop() { isRunning = false }
    }

    private final class Access: AccessibilityAuthorizing {
        var isTrusted = true
        var requests = 0
        var expectingRequest = false
        func requestAccess() {
            XCTAssertTrue(expectingRequest)
            expectingRequest = false
            requests += 1
        }
    }

    private final class Diagnostics: ConflictDiagnosing {
        var scans = 0
        var findings: [ConflictFinding] = []
        var changed = false
        func configurationChanged() -> Bool { changed }
        func scan() -> [ConflictFinding] {
            scans += 1
            return findings
        }
    }

    private struct Login: LaunchAtLoginManaging {
        let isEnabled: Bool
        func setEnabled(_ isEnabled: Bool) throws {
            throw NSError(domain: "login", code: 1, userInfo: [NSLocalizedDescriptionKey: "Login failed"])
        }
    }

    private final class Menu: FreeMenuEngine {
        var requests = 0
        var isRunning = false
        func start(requestAccess: Bool) throws {
            if requestAccess { requests += 1 }
            isRunning = true
        }
        func stop() { isRunning = false }
    }

    private var active = true
    private let menu = Menu()
    private let tap = Engine()
    private let access = Access()
    private let diagnostics = Diagnostics()
    private let checks = PassthroughSubject<Void, Never>()

    private func launch(enabled: Bool? = true, login: Bool = false) -> FreeAppState {
        XCTAssertTrue(InputRuntimeSafety.isTestHost)
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        if let enabled { defaults.set(enabled, forKey: "keyboardTranslationEnabled") }
        let state = FreeAppState(
            accessibilityAuthorizer: access, conflictDiagnostics: diagnostics,
            launchAtLoginManager: Login(isEnabled: login), defaults: defaults,
            keyboard: tap, menu: menu, isActive: { [weak self] in self?.active == true }
        )
        _ = WindsifyFreeApp.launchState(state, checks: checks.eraseToAnyPublisher())
        return state
    }

    func testHealthCheckRescansARunningEngineOnlyWhenConfigurationChanged() {
        let state = launch()
        XCTAssertTrue(state.keyboardEngineIsRunning)
        diagnostics.findings = [ConflictFinding(
            id: "system.test", title: "Test", message: "Test", recommendation: "Test",
            severity: .blocking, affectedCapabilities: [.keyboardTranslation]
        )]
        let scans = diagnostics.scans
        checks.send(())
        XCTAssertEqual(diagnostics.scans, scans)
        XCTAssertTrue(state.keyboardEngineIsRunning)

        diagnostics.changed = true
        checks.send(())
        XCTAssertFalse(state.keyboardEngineIsRunning)
    }

    func testEnableBeforeTrustRequestsOnceOnReturn() {
        access.isTrusted = false
        let state = launch(enabled: false)
        state.setKeyboardTranslationEnabled(true)
        XCTAssertEqual(access.requests, 0)
        access.expectingRequest = true
        state.requestAccessibilityAccess()
        XCTAssertEqual(access.requests, 1)
        XCTAssertEqual(menu.requests, 0)
        active = false
        access.isTrusted = true
        active = true
        state.refresh()
        XCTAssertEqual(menu.requests, 1)
        state.refresh()
        tap.stop()
        checks.send(())
        XCTAssertEqual(menu.requests, 1)
    }

    func testInactiveTimerRecoveryKeepsRequestUntilForeground() {
        access.isTrusted = false
        let state = launch(enabled: false)
        state.setKeyboardTranslationEnabled(true)
        active = false
        access.isTrusted = true
        checks.send(())
        XCTAssertTrue(tap.isRunning)
        XCTAssertEqual(menu.requests, 0)
        active = true
        checks.send(())
        XCTAssertEqual(menu.requests, 1)
        state.refresh()
        XCTAssertEqual(menu.requests, 1)
    }

    func testOpeningSettingsWithEnabledShortcutsRequestsOnce() {
        let state = launch()
        XCTAssertEqual(menu.requests, 0)
        state.settingsDidAppear()
        XCTAssertEqual(menu.requests, 1)
        state.refresh()
        checks.send(())
        XCTAssertEqual(menu.requests, 1)
    }

    func testInactiveLoginSettingsCannotRequestUntilActive() {
        active = false
        let state = launch(login: true)
        state.settingsDidAppear()
        XCTAssertEqual(access.requests, 0)
        tap.stop()
        checks.send(())
        state.refresh()
        XCTAssertEqual(menu.requests, 0)
        active = true
        state.refresh()
        XCTAssertEqual(menu.requests, 1)
    }

    func testRecoveryClearsOnlyStaleKeyboardFailure() {
        tap.fails = true
        let state = launch()
        state.refresh(userInitiated: true)
        XCTAssertNotNil(state.lastErrorMessage)
        tap.fails = false
        tap.enabledOnStart = false
        checks.send(())
        XCTAssertNotNil(state.lastErrorMessage)
        tap.enabledOnStart = true
        checks.send(())
        XCTAssertTrue(state.keyboardEngineIsRunning)
        XCTAssertNil(state.lastErrorMessage)
    }

    func testInactiveMenuActionsRequestImmediatelyWithoutSettings() {
        active = false
        let state = launch(enabled: false)
        state.setKeyboardTranslationEnabled(true)
        XCTAssertEqual(menu.requests, 1)
        state.refresh(userInitiated: true)
        XCTAssertEqual(menu.requests, 2)
        active = true
        state.refresh()
        checks.send(())
        XCTAssertEqual(menu.requests, 2)
    }

    func testMenuToggleAndRefreshRequestAccessWithoutSettings() {
        let state = launch(enabled: false)
        state.setKeyboardTranslationEnabled(true)
        XCTAssertEqual(menu.requests, 1)
        state.refresh(userInitiated: true)
        XCTAssertEqual(menu.requests, 2)
    }

    func testAutomaticLaunchAndRetryDoNotRequestMenuAccess() {
        let state = launch()
        XCTAssertEqual(menu.requests, 0)
        state.refresh(userInitiated: true)
        state.refresh()
        XCTAssertEqual(menu.requests, 1)
        let requests = menu.requests
        tap.stop()
        checks.send(())
        XCTAssertEqual(tap.starts, 2)
        XCTAssertEqual(menu.requests, requests)
    }

    func testDismissedFailureStaysDismissedUntilUserRetries() {
        tap.fails = true
        let state = launch()
        state.refresh(userInitiated: true)
        XCTAssertNotNil(state.lastErrorMessage)
        state.clearError()
        checks.send(())
        checks.send(())
        XCTAssertEqual(tap.starts, 4)
        XCTAssertNil(state.lastErrorMessage)
        state.refresh(userInitiated: true)
        XCTAssertNotNil(state.lastErrorMessage)
    }

    func testAutomaticRecoveryPreservesLoginError() {
        tap.enabledOnStart = false
        let state = launch()
        state.setLaunchAtLoginEnabled(true)
        XCTAssertEqual(state.lastErrorMessage, "Login failed")
        tap.fails = true
        checks.send(())
        XCTAssertEqual(state.lastErrorMessage, "Login failed")
        tap.fails = false
        tap.enabledOnStart = true
        checks.send(())
        XCTAssertTrue(tap.isRunning)
        XCTAssertEqual(state.lastErrorMessage, "Login failed")
    }

    func testToggleOffThenTickLeavesBothEnginesStopped() {
        let state = launch()
        XCTAssertTrue(menu.isRunning)
        state.setKeyboardTranslationEnabled(false)
        let scans = diagnostics.scans
        checks.send(())
        XCTAssertFalse(tap.isRunning)
        XCTAssertFalse(menu.isRunning)
        XCTAssertEqual(tap.starts, 1)
        XCTAssertEqual(diagnostics.scans, scans)
    }

    func testLaunchWithoutWindowStartsEnabledKeyboard() {
        let state = launch()
        XCTAssertEqual(tap.starts, 1)
        XCTAssertTrue(state.keyboardEngineIsRunning)
        checks.send(())
        XCTAssertEqual(diagnostics.scans, 1)
        XCTAssertEqual(tap.starts, 1)
    }

    func testLoginWithDelayedTrustRechecksConflictsAndRecovers() {
        access.isTrusted = false
        let state = launch(login: true)
        XCTAssertEqual(tap.starts, 0)
        access.isTrusted = true
        diagnostics.findings = [
            ConflictFinding(id: "test", title: "", message: "", recommendation: "",
                            severity: .blocking, affectedCapabilities: [.keyboardTranslation])
        ]
        checks.send(())
        XCTAssertTrue(state.keyboardIsBlockedByConflicts)
        XCTAssertEqual(tap.starts, 0)
        diagnostics.findings = []
        checks.send(())
        XCTAssertEqual(tap.starts, 1)
        XCTAssertTrue(state.keyboardEngineIsRunning)
        access.isTrusted = false
        checks.send(())
        XCTAssertFalse(tap.isRunning)
        XCTAssertFalse(state.keyboardEngineIsRunning)
    }

    func testDisabledTapIsRetriedEvenAfterSuccessfulStart() {
        tap.enabledOnStart = false
        let state = launch()
        XCTAssertFalse(state.keyboardEngineIsRunning)
        tap.enabledOnStart = true
        checks.send(())
        XCTAssertTrue(state.keyboardEngineIsRunning)
        tap.stop()
        checks.send(())
        XCTAssertEqual(tap.starts, 3)
        XCTAssertTrue(tap.isRunning)
    }

    func testMissingPreferenceStaysOffAtLogin() {
        let state = launch(enabled: nil, login: true)
        checks.send(())
        XCTAssertFalse(state.keyboardTranslationEnabled)
        XCTAssertEqual(tap.starts, 0)
    }

    func testMenuNamesAutomaticStartupFailureUntilItRecovers() {
        tap.fails = true
        let state = launch()
        XCTAssertNil(state.lastErrorMessage)
        XCTAssertEqual(state.menuStatus, "Stopped")
        tap.fails = false
        checks.send(())
        XCTAssertNil(state.menuStatus)
    }

    func testMenuNamesWhatBlocksEnabledShortcuts() {
        access.isTrusted = false
        let state = launch()
        XCTAssertEqual(state.menuStatus, "Waiting for permission")
        access.isTrusted = true
        diagnostics.findings = [
            ConflictFinding(id: "test", title: "", message: "", recommendation: "",
                            severity: .blocking, affectedCapabilities: [.keyboardTranslation])
        ]
        checks.send(())
        XCTAssertEqual(state.menuStatus, "Paused by conflict")
        state.setKeyboardTranslationEnabled(false)
        XCTAssertNil(state.menuStatus)
    }

    func testHostedLaunchHasNoLiveChecks() {
        XCTAssertNil(InputHealthChecks.live())
    }
}
