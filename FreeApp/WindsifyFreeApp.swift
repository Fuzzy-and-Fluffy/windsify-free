import AppKit
import SwiftUI
import Combine

private enum FreeWindowID {
    static let settings = "free-settings"
}

extension Notification.Name {
    static let windsifyFreeOpenSettingsRequested = Notification.Name(
        "app.windsify.mac.free-open-settings-requested"
    )
}

final class WindsifyFreeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        sender.activate(ignoringOtherApps: true)
        if !flag {
            NotificationCenter.default.post(
                name: .windsifyFreeOpenSettingsRequested,
                object: nil
            )
        }
        return true
    }
}

@main
struct WindsifyFreeApp: App {
    @NSApplicationDelegateAdaptor(WindsifyFreeAppDelegate.self)
    private var appDelegate
    @StateObject private var appState: FreeAppState
    @StateObject private var language: AppLanguageStore

    init() {
        let languageStore = AppLanguageStore(
            hasExistingInstallation: AppLanguageStore.hasExistingInstallation()
        )
        _language = StateObject(wrappedValue: languageStore)
        _appState = Self.launchState(FreeAppState(), checks: InputHealthChecks.live())
    }

    // A login or background launch may never materialize a settings view.
    static func launchState(
        _ state: FreeAppState, checks: AnyPublisher<Void, Never>?
    ) -> StateObject<FreeAppState> {
        if let checks { state.startMonitoring(checks) }
        return StateObject(wrappedValue: state)
    }

    var body: some Scene {
        Window("Windsify Free", id: FreeWindowID.settings) {
            FreeSettingsView(appState: appState)
                .environment(\.locale, language.locale)
                .id(language.selection)
                .environmentObject(language)
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: NSApplication.didBecomeActiveNotification
                    )
                ) { _ in
                    appState.refresh()
                }
        }
        .defaultSize(width: 680, height: 620)

        MenuBarExtra {
            FreeMenuBarView(appState: appState)
                .environment(\.locale, language.locale)
                .id(language.selection)
        } label: {
            Image(systemName: "keyboard.fill")
                .accessibilityLabel("Windsify Free")
        }
    }
}

private struct FreeMenuBarView: View {
    @ObservedObject var appState: FreeAppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Toggle(
            "Windows keyboard shortcuts",
            isOn: Binding(
                get: { appState.keyboardTranslationEnabled },
                set: { appState.setKeyboardTranslationEnabled($0) }
            )
        )

        if let status = appState.menuStatus {
            Text(L10n.text(status))
        }

        Divider()

        Button("Settings…") {
            openSettings()
        }

        Button("Refresh Status") {
            appState.refresh(userInitiated: true)
        }

        Divider()

        Button("Quit Windsify Free") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
        .onReceive(
            NotificationCenter.default.publisher(
                for: .windsifyFreeOpenSettingsRequested
            )
        ) { _ in
            openSettings()
        }

        Text(AppVersionPresentation(bundle: .main).freeAppText)
            .foregroundStyle(.secondary)
            .disabled(true)
    }

    private func openSettings() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        openWindow(id: FreeWindowID.settings)
    }
}
