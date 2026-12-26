import SwiftUI

/// Titles of the settings rows. Small text only where the title is not enough.
/// Values are localization keys; tests require them in every language.
enum SettingCopy: String, CaseIterable {
    case windowsShortcuts, searchKey, windowManagement, maximizedWindow
    case vscodeNative, vscodeTerminal, launchAtLogin, launchAtLoginFree

    var title: String {
        switch self {
        case .windowsShortcuts: return "Use Windows shortcuts"
        case .searchKey: return "Win key alone opens"
        case .windowManagement: return "Arrange windows with Win+Arrow keys or by dragging to a screen edge"
        case .maximizedWindow: return "When a window is maximized"
        case .vscodeNative: return "Let VS Code use its own shortcuts"
        case .vscodeTerminal: return "Copy and paste with Ctrl+C and Ctrl+V in the VS Code terminal"
        case .launchAtLogin: return "Launch Windsify Mac at login"
        case .launchAtLoginFree: return "Launch Windsify at login"
        }
    }

    var detail: String? {
        switch self {
        case .vscodeTerminal: return "Adds shortcut settings to VS Code and removes them when turned off."
        default: return nil
        }
    }
}

/// A settings switch; its small text, if any, is read by VoiceOver with it.
struct SettingToggle: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    init(title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    init(_ copy: SettingCopy, locale: Locale, isOn: Binding<Bool>) {
        self.init(title: L10n.text(copy.title, locale: locale),
                  detail: copy.detail.map { L10n.text($0, locale: locale) }, isOn: isOn)
    }

    var body: some View {
        if let detail {
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.trailing, 12)
            }
            .toggleStyle(.switch)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityHint(Text(verbatim: detail))
        } else {
            Toggle(isOn: $isOn) { Text(verbatim: title) }
                .toggleStyle(.switch)
        }
    }
}

/// Internal engine rows are shown only while shortcuts cannot run.
enum SettingStatusVisibility {
    static func showsEngineStatus(enabled: Bool, running: Bool,
                                  permissionMissing: Bool, blockedByConflict: Bool) -> Bool {
        permissionMissing || blockedByConflict || (enabled && !running)
    }
}
