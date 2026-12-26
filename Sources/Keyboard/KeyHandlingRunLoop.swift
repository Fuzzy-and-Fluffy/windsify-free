import CoreFoundation
import Foundation

/// A private main run loop mode that runs only keyboard handling.
///
/// The keyboard event tap is scheduled in this mode as well as the common
/// modes. Code on the main thread that has to wait (window placement waits
/// for the window server to apply a frame) runs this mode instead of
/// sleeping, so key events keep flowing. Main-queue blocks, timers and other
/// sources do not run here, so a window command dispatched while a placement
/// waits starts only after that placement has finished.
enum KeyHandlingRunLoop {
    static let mode = CFRunLoopMode("app.windsify.key-handling-only" as CFString)

    /// Waits for `seconds`, servicing only keyboard handling on the main
    /// thread. Off the main thread, or when no source is scheduled in the
    /// mode, it sleeps.
    static func wait(_ seconds: TimeInterval) {
        guard seconds > 0 else { return }
        let deadline = Date(timeIntervalSinceNow: seconds)
        guard Thread.isMainThread else {
            Thread.sleep(until: deadline)
            return
        }
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return }
            let result = CFRunLoopRunInMode(mode, remaining, true)
            if result == .finished {
                // No source in the mode: nothing else can run, so sleep.
                Thread.sleep(until: deadline)
                return
            }
        }
    }
}
