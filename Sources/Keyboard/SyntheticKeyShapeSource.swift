import CoreGraphics
import Foundation
import Synchronization
import os

/// Only for inspecting Quartz's natural key flags. Never post from this source.
final class SyntheticKeyShapeSource {
    static let shared = SyntheticKeyShapeSource()

    private let cached = AtomicLazyReference<CGEventSource>()
    private let creationLock: OSAllocatedUnfairLock<Void>
    private var retryAfter: TimeInterval? // Guarded by creationLock.
    private let makeSource: () -> CGEventSource?
    private let now: () -> TimeInterval

    init(makeSource: @escaping () -> CGEventSource? = { CGEventSource(stateID: .privateState) },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         creationLock: OSAllocatedUnfairLock<Void> = .init()) {
        self.creationLock = creationLock
        self.makeSource = makeSource
        self.now = now
    }

    func flags(for key: CGKeyCode, keyDown: Bool) -> CGEventFlags? {
        guard let source = source(),
              let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: keyDown)
        else { return nil }
        return event.flags.intersection([.maskSecondaryFn, .maskNumericPad, .maskHelp])
    }

    private func source() -> CGEventSource? {
        if let source = cached.load() { return source }

        // Another caller may publish the source between the first read and
        // the lock attempt. Recheck either way without waiting in the tap.
        guard creationLock.lockIfAvailable() else { return cached.load() }
        defer { creationLock.unlock() }
        if let source = cached.load() { return source }

        let time = now()
        if let deadline = retryAfter, time < deadline { return nil }
        guard let source = makeSource() else {
            // Retry on the next use, then at most once a second while unavailable.
            retryAfter = retryAfter == nil ? time : time + 1
            return nil
        }
        return cached.storeIfNil(source)
    }
}
