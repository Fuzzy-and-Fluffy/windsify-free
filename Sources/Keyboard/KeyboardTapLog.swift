import os

/// Records when macOS disables the keyboard tap and whether it came back.
/// No key codes, characters, window titles or app contents are logged.
enum KeyboardTapLog {
    private static let logger = Logger(subsystem: "app.windsify.mac", category: "keyboard-tap")

    static func disabled(byTimeout: Bool) {
        logger.error("keyboard tap disabled by \(byTimeout ? "timeout" : "user input", privacy: .public)")
    }

    static func reenabled(_ enabled: Bool) {
        logger.error("keyboard tap re-enabled: \(enabled ? "yes" : "no", privacy: .public)")
    }
}
