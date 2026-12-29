import Foundation

/// Windows Ctrl+H opens History in browsers. A plain Control-to-Command
/// translation would send Command+H, which hides the browser on macOS, so
/// browsers whose own documentation or source names a Mac History shortcut get
/// that one. Other browsers are deliberately absent until a primary source
/// confirms their shortcut.
enum BrowserHistoryShortcut {
    /// Command+Y per the Chrome, Edge, Brave and Arc keyboard shortcut pages.
    /// Safari: the "Show History" item of the History menu in the installed
    /// Safari app's MainMenu.nib has key equivalent "y" with the Command mask
    /// (read statically; Safari's "Hide Safari" there is "h" with Command).
    private static let commandY: Set<String> = [
        "com.apple.safari",
        "com.brave.browser",
        "com.google.chrome",
        "com.google.chrome.beta",
        "com.google.chrome.canary",
        "com.microsoft.edgemac",
        "company.thebrowser.browser",
    ]

    /// Command+Shift+H per the Opera keyboard shortcut page and Opera GX's
    /// History FAQ (https://www.opera.com/gx/features/fake-my-history). Firefox: its
    /// source, browser/base/content/browser-sets.inc.xhtml, defines the
    /// history sidebar key key_gotoHistory (the Windows Ctrl+H action) as
    /// "H" with accel+shift on macOS, from browser/locales/en-US/browser/
    /// browserSets.ftl history-sidebar-shortcut. The same source builds
    /// Developer Edition.
    private static let commandShiftH: Set<String> = [
        "com.operasoftware.opera",
        "com.operasoftware.operagx",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
    ]

    static func replacement(
        for bundleIdentifier: String
    ) -> (modifiers: Set<KeyModifier>, keyCode: UInt16)? {
        let identifier = bundleIdentifier.lowercased()
        if commandY.contains(identifier) {
            return ([.command], MacKeyCode.y)
        }
        if commandShiftH.contains(identifier) {
            return ([.command, .shift], MacKeyCode.h)
        }
        return nil
    }
}
