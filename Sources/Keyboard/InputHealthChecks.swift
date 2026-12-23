import AppKit
import Combine

enum InputHealthChecks {
    @MainActor
    static func live() -> AnyPublisher<Void, Never>? {
        guard !InputRuntimeSafety.isTestHost else { return nil }
        let workspace = NSWorkspace.shared.notificationCenter
        let resume = workspace.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.sessionDidBecomeActiveNotification))
            .receive(on: RunLoop.main)
            .map { _ in () }
        return Timer.publish(every: 5, tolerance: 1, on: .main, in: .common)
            .autoconnect()
            .map { _ in () }
            .merge(with: resume)
            .eraseToAnyPublisher()
    }
}
