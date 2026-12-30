import AppKit
import ApplicationServices
import Carbon
import Foundation

enum CGEventTapControllerError: Error, Equatable, LocalizedError {
    case accessibilityPermissionMissing
    case alreadyRunning
    case anotherControllerIsActive
    case eventTapCreationFailed
    case mustStartOnMainThread

    var errorDescription: String? {
        switch self {
        case .accessibilityPermissionMissing:
            return "Accessibility permission is required for keyboard translation."
        case .alreadyRunning:
            return "The keyboard translation engine is already running."
        case .anotherControllerIsActive:
            return "Another Windsify keyboard event tap is already active."
        case .eventTapCreationFailed:
            return "macOS could not create the keyboard event tap."
        case .mustStartOnMainThread:
            return "The keyboard engine must start on the main thread."
        }
    }
}

/// Builds replacement sequences from the original event's state table. Every
/// event in one sequence shares a source, so its down/up pair is coherent. If
/// the originating source cannot be reopened, the current login-session state
/// is the documented fallback for an app posting inside that session.
struct SyntheticKeyboardEventFactory {
    typealias SourceProvider = (_ originalEvent: CGEvent) -> CGEventSource?

    private let sourceProvider: SourceProvider
    var shapeSource = SyntheticKeyShapeSource.shared
    var makeEvent: (CGEventSource, CGKeyCode, Bool) -> CGEvent? = {
        CGEvent(keyboardEventSource: $0, virtualKey: $1, keyDown: $2)
    }

    init(
        sourceProvider: @escaping SourceProvider =
            SyntheticKeyboardEventFactory.sourceForOriginalEvent
    ) {
        self.sourceProvider = sourceProvider
    }

    func replacementEvent(
        for stroke: KeyboardStroke, source: CGEventSource, ambient: CGEventFlags
    ) -> CGEvent? {
        let down = stroke.phase == .down
        guard let event = makeEvent(source, stroke.keyCode, down),
              let keyFlags = shapeSource.flags(for: stroke.keyCode, keyDown: down)
        else { return nil }

        let sides = CGEventFlags(rawValue: 0x207f)
        // The posting state table can contain stale Caps Lock and unknown bits.
        let shape = keyFlags.union(ambient.intersection(sides))
        event.flags = CGEventTapController.composedFlags(
            targetShape: shape, ambient: ambient, modifiers: stroke.modifiers
        )
        event.setIntegerValueField(.eventSourceUserData, value: CGEventTapController.syntheticEventMarker)
        return event
    }

    func events(
        for strokes: [KeyboardStroke],
        preservingAutoRepeatFrom originalEvent: CGEvent
    ) -> [CGEvent]? {
        guard let source = sourceProvider(originalEvent) else {
            return nil
        }

        var events: [CGEvent] = []
        events.reserveCapacity(strokes.count)

        for stroke in strokes {
            guard stroke.phase != .flagsChanged,
                  let event = replacementEvent(for: stroke, source: source, ambient: originalEvent.flags) else {
                return nil
            }

            event.setIntegerValueField(
                .keyboardEventAutorepeat,
                value: originalEvent.getIntegerValueField(
                    .keyboardEventAutorepeat
                )
            )
            events.append(event)
        }

        return events
    }

    var testHostPost: (([CGEvent]) -> Void)?

    func post(_ events: [CGEvent], proxy: CGEventTapProxy, physicalFlags: CGEventFlags) {
        CGEventTapController.restoreModifiers(on: events.last, from: physicalFlags)
        guard !InputRuntimeSafety.isTestHost else {
            testHostPost?(events)
            return
        }
        for event in events {
            event.tapPostEvent(proxy)
        }
    }

    private static func sourceForOriginalEvent(
        _ originalEvent: CGEvent
    ) -> CGEventSource? {
        if let source = CGEventSource(event: originalEvent) {
            return source
        }
        return CGEventSource(stateID: .combinedSessionState)
    }
}

/// Owns the application's single active keyboard event tap.
///
/// Shortcut policy lives behind `KeyboardMappingEvaluating`; this class only adapts
/// Core Graphics events to policy inputs and dispatches the resulting actions.
/// It never observes or stores the characters represented by a key event.
final class CGEventTapController {
    typealias ContextProvider = () -> MappingContext
    /// What the tap knows without asking the front app: its bundle
    /// identifier and whether secure input is on.
    typealias FrontAppProvider = () -> (bundleIdentifier: String?, isSecureInput: Bool)
    typealias ApplicationOpener = (_ bundleIdentifier: String) -> Void
    typealias InputSourceCycler = () -> Void
    typealias ExtendedActionHandler = (
        _ action: EngineAction,
        _ originalEvent: CGEvent,
        _ proxy: CGEventTapProxy
    ) -> ExtendedKeyboardActionDisposition?

    private enum ReplacementDispatchResult {
        case failed
        case posted
        case rewroteOriginal
    }

    // "WIND" encoded as an integer. Synthetic events are tagged with this
    // marker and immediately passed through if they ever re-enter our tap.
    static let syntheticEventMarker: Int64 = 0x5749_4E44
    private static let systemDefinedEventType = CGEventType(rawValue: 14)!

    private static let ownershipLock = NSLock()
    private static weak var activeController: CGEventTapController?

    private let engine: any KeyboardMappingEvaluating
    private let contextProvider: ContextProvider
    private let frontAppProvider: FrontAppProvider
    private let applicationOpener: ApplicationOpener
    private let inputSourceCycler: InputSourceCycler
    private let extendedActionHandler: ExtendedActionHandler
    private let syntheticEventFactory: SyntheticKeyboardEventFactory

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var focusWarmupObserver: NSObjectProtocol?
    private var windowsKeyTapTracker = WindowsKeyTapTracker()
    private var replacementTransactions =
        KeyboardReplacementTransactionStore()
    private var nativeTransactions = NativeKeyboardTransactionStore()

    /// The event tap remains useful for keyboard translation when window
    /// management is disabled. In that state, physical Win window shortcuts
    /// pass through instead of invoking the window controller.
    var windowActionsEnabled = true

    /// Optional multi-event command owner. Only sees physical strokes after
    /// support capture and existing native/replacement transactions.
    var commandHandler: ((KeyboardStroke, Bool, DispatchTime) -> Bool)?
    var commandInterrupted: (() -> Void)?

    /// Explicit, short-lived support preview. nil leaves normal processing
    /// untouched; false bypasses mapping; true consumes the test event.
    var shortcutTestHandler: ((CGEventType, CGEvent) -> Bool?)?
    /// Passive observer for an explicitly armed, single-shortcut support check.
    var windowsKeySearchEnabled = true
    var shortcutDecisionObserver: ((CGEvent, KeyboardStroke, MappingContext, RuleDecision, Double) -> Void)?

    var isRunning: Bool {
        guard let eventTap, let runLoopSource else { return false }
        return CFMachPortIsValid(eventTap)
            && CFRunLoopSourceIsValid(runLoopSource)
            && CGEvent.tapIsEnabled(tap: eventTap)
    }

    init(
        engine: any KeyboardMappingEvaluating = KeyboardMappingEngine(),
        contextProvider: ContextProvider? = nil,
        frontAppProvider: FrontAppProvider? = nil,
        applicationOpener: @escaping ApplicationOpener = CGEventTapController.openApplication,
        inputSourceCycler: @escaping InputSourceCycler = SystemInputSourceCycler.selectNext,
        syntheticEventFactory: SyntheticKeyboardEventFactory =
            SyntheticKeyboardEventFactory(),
        extendedActionHandler: @escaping ExtendedActionHandler = {
            _, _, _ in nil
        }
    ) {
        self.engine = engine
        self.contextProvider = contextProvider ?? { Self.frontmostContext(engine: engine) }
        // A test's injected context also stands for the front app.
        self.frontAppProvider = frontAppProvider ?? contextProvider.map { provider in
            { let context = provider(); return (context.bundleIdentifier, context.isSecureInput) }
        } ?? {
            (NSWorkspace.shared.frontmostApplication?.bundleIdentifier, IsSecureEventInputEnabled())
        }
        self.applicationOpener = applicationOpener
        self.inputSourceCycler = inputSourceCycler
        self.syntheticEventFactory = syntheticEventFactory
        self.extendedActionHandler = extendedActionHandler

        #if !DEBUG
        Self.removeLegacyKeyboardFocusDiagnosticState()
        #endif
    }

    deinit {
        stop()
    }

    func start() throws {
        try InputRuntimeSafety.requireInteractiveInput()
        guard Thread.isMainThread else {
            throw CGEventTapControllerError.mustStartOnMainThread
        }
        guard AXIsProcessTrusted() else {
            throw CGEventTapControllerError.accessibilityPermissionMissing
        }
        if isRunning {
            return
        }
        if let eventTap, CFMachPortIsValid(eventTap),
           let runLoopSource, CFRunLoopSourceIsValid(runLoopSource) {
            CGEvent.tapEnable(tap: eventTap, enable: true)
            if isRunning { return }
        }
        // Dispose our stale resources before reserving a new owner. Never
        // install a second tap alongside a disabled or invalid predecessor.
        stop()

        Self.ownershipLock.lock()
        defer { Self.ownershipLock.unlock() }

        if let activeController = Self.activeController,
           activeController !== self,
           activeController.eventTap != nil {
            throw CGEventTapControllerError.anotherControllerIsActive
        }

        let eventMask = Self.eventMask(for: [
            .keyDown,
            .keyUp,
            .flagsChanged,
            Self.systemDefinedEventType,
        ])

        guard let newEventTap = CGEvent.tapCreate(
            // Observe Quartz keyboard events before WindowServer handles
            // dedicated Apple action keys. This remains our single event tap.
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: Self.eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            throw CGEventTapControllerError.eventTapCreationFailed
        }

        guard let newRunLoopSource = CFMachPortCreateRunLoopSource(
            kCFAllocatorDefault,
            newEventTap,
            0
        ) else {
            CFMachPortInvalidate(newEventTap)
            throw CGEventTapControllerError.eventTapCreationFailed
        }

        eventTap = newEventTap
        runLoopSource = newRunLoopSource
        Self.activeController = self

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            newRunLoopSource,
            .commonModes
        )
        // Key events keep flowing while window placement waits on the main thread.
        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            newRunLoopSource,
            KeyHandlingRunLoop.mode
        )
        CGEvent.tapEnable(tap: newEventTap, enable: true)
        // Warm Electron's AX connection on app activation, outside key handling.
        // This stores no focus result: every mapped press still checks fresh focus.
        focusWarmupObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [engine] notification in
            guard !IsSecureEventInputEnabled(),
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            _ = engine.codeEditorContext(bundleIdentifier: app.bundleIdentifier, processIdentifier: app.processIdentifier)
        }
    }

    func stop() {
        if let focusWarmupObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(focusWarmupObserver)
            self.focusWarmupObserver = nil
        }
        nativeTransactions = NativeKeyboardTransactionStore()
        let releases = replacementTransactions.releaseAll()
        if !releases.isEmpty, !InputRuntimeSafety.isTestHost,
           let events = Self.emergencyReleaseEvents(for: releases, physicalFlags: Self.heldModifiers()) {
            for event in events {
                event.post(tap: .cgSessionEventTap)
            }
        }

        if let runLoopSource {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                runLoopSource,
                .commonModes
            )
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                runLoopSource,
                KeyHandlingRunLoop.mode
            )
            self.runLoopSource = nil
        }

        if let eventTap {
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }

        Self.ownershipLock.lock()
        if Self.activeController === self {
            Self.activeController = nil
        }
        Self.ownershipLock.unlock()
    }

    private static let eventTapCallback: CGEventTapCallBack = {
        proxy,
        type,
        event,
        userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }

        let controller = Unmanaged<CGEventTapController>
            .fromOpaque(userInfo)
            .takeUnretainedValue()

        return controller.handleEvent(
            proxy: proxy,
            type: type,
            event: event
        )
    }

    func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        let receivedAt = DispatchTime.now()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            commandInterrupted?()
            KeyboardTapLog.disabled(byTimeout: type == .tapDisabledByTimeout)
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
                KeyboardTapLog.reenabled(CGEvent.tapIsEnabled(tap: eventTap))
            }
            return Unmanaged.passUnretained(event)
        }

        guard event.getIntegerValueField(.eventSourceUserData)
            != Self.syntheticEventMarker else {
            return Unmanaged.passUnretained(event)
        }

        if let suppress = shortcutTestHandler?(type, event) {
            commandInterrupted?()
            windowsKeyTapTracker = WindowsKeyTapTracker()
            return suppress ? nil : Unmanaged.passUnretained(event)
        }

        guard let (stroke, physicalKey, isRepeat) = Self.decodedKeyEvent(from: event, type: type) else {
            return Unmanaged.passUnretained(event)
        }

        if nativeTransactions.continues(physicalKey, phase: stroke.phase, isRepeat: isRepeat) {
            return Unmanaged.passUnretained(event)
        }

        if isRepeat, stroke.phase == .down,
           let replacements = replacementTransactions
               .autoRepeatReplacements(for: physicalKey) {
            guard !replacements.isEmpty else { return nil }
            switch dispatchReplacements(
                replacements,
                originalEvent: event,
                type: type,
                proxy: proxy
            ) {
            case .failed:
                return Unmanaged.passUnretained(event)
            case .posted:
                return nil
            case .rewroteOriginal:
                return Unmanaged.passUnretained(event)
            }
        }

        if stroke.phase == .up,
           let replacements = replacementTransactions.keyUpReplacements(for: physicalKey) {
            switch dispatchReplacements(
                replacements,
                originalEvent: event,
                type: type,
                proxy: proxy
            ) {
            case .failed:
                if recoverCommittedReplacement(
                    physicalKey: physicalKey,
                    releases: replacements, physicalFlags: event.flags, proxy: proxy
                ) {
                    return nil
                }
                return Unmanaged.passUnretained(event)
            case .posted:
                replacementTransactions.complete(physicalKey: physicalKey)
                return nil
            case .rewroteOriginal:
                replacementTransactions.complete(physicalKey: physicalKey)
                return Unmanaged.passUnretained(event)
            }
        }

        if stroke.phase == .down,
           !isRepeat,
           let staleReleases = replacementTransactions.keyUpReplacements(for: physicalKey),
           !recoverCommittedReplacement(
               physicalKey: physicalKey,
               releases: staleReleases, physicalFlags: event.flags, proxy: proxy
           ) {
            // Do not overwrite an unreleased target or pass through a new
            // physical key-down whose later key-up belongs to that target.
            return nil
        }

        let rawKeyCode: UInt16?
        if case let .keyCode(keyCode) = physicalKey, stroke.phase != .flagsChanged {
            rawKeyCode = keyCode
        } else {
            rawKeyCode = nil
        }
        let commandStroke = KeyboardStroke(
            keyCode: rawKeyCode ?? stroke.keyCode, phase: stroke.phase, modifiers: stroke.modifiers
        )
        if commandHandler?(commandStroke, isRepeat, receivedAt) == true {
            _ = windowsKeyTapTracker.observe(stroke)
            return nil
        }

        // Media keys keep their macOS action. Only Alt+F4 and Ctrl+F4 on the
        // media-mode F4 key are translated; real F1-F12 key events keep their
        // Windsify rules (Finder F2, browser F5 and the rest).
        if type == Self.systemDefinedEventType,
           !Self.isMediaRowCloseChord(stroke) {
            _ = windowsKeyTapTracker.observe(stroke)
            if stroke.phase == .down {
                nativeTransactions.begin(physicalKey)
            }
            return Unmanaged.passUnretained(event)
        }

        if passesThroughBeforeContext(stroke, originalKeyCode: rawKeyCode) {
            if UnmappedTypingFastPath.passesThrough(stroke) {
                // Same bookkeeping as an evaluated pass-through below: a held
                // letter stays native if Control is added before key-up.
                if stroke.phase == .down {
                    nativeTransactions.begin(physicalKey)
                }
                return Unmanaged.passUnretained(event)
            }
            if !engine.preservesCodeEditorKeyboard(bundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) {
                Self.normalizeNativeShiftSelectionEvent(event, stroke: stroke)
            }
            return Unmanaged.passUnretained(event)
        }

        let contextStarted = ProcessInfo.processInfo.systemUptime
        // Window commands never wait for the front app's focused element.
        let frontApp = frontAppProvider()
        let context: MappingContext
        let decision: RuleDecision
        if let quick = engine.decisionWithoutFocus(
            for: stroke,
            bundleIdentifier: frontApp.bundleIdentifier,
            isSecureInput: frontApp.isSecureInput
        ) {
            context = quick.context
            decision = quick.decision
        } else {
            context = contextProvider()
            decision = engine.evaluate(stroke, context: context)
        }
        shortcutDecisionObserver?(event, stroke, context, decision,
                                  (ProcessInfo.processInfo.systemUptime - contextStarted) * 1_000)
        let accessibilityTextNavigationHandled =
            moveNativeSingleLineCaretIfSupported(
                for: decision,
                stroke: stroke
            )
        #if DEBUG
        KeyboardFocusDiagnostics.recordIfEnabled(
            stroke: stroke,
            decision: decision
        )
        #endif
        if accessibilityTextNavigationHandled {
            return nil
        }

        switch decision.action {
        case .passThrough:
            // A native press keeps a native release even if a modifier is
            // added before the key is let go.
            if stroke.phase == .down {
                nativeTransactions.begin(physicalKey)
            }
            return Unmanaged.passUnretained(event)

        case .suppress:
            return nil

        case let .replace(replacements):
            if isRepeat, stroke.phase == .down, !decision.allowsAutoRepeat {
                return nil
            }
            let result = dispatchReplacements(
                replacements,
                originalEvent: event,
                type: type,
                proxy: proxy
            )
            switch result {
            case .failed:
                return Unmanaged.passUnretained(event)
            case .posted:
                replacementTransactions.commit(
                    physicalKey: physicalKey,
                    phase: stroke.phase,
                    replacements: replacements,
                    allowsAutoRepeat: decision.allowsAutoRepeat
                )
                return nil
            case .rewroteOriginal:
                replacementTransactions.commit(
                    physicalKey: physicalKey,
                    phase: stroke.phase,
                    replacements: replacements,
                    allowsAutoRepeat: decision.allowsAutoRepeat
                )
                return Unmanaged.passUnretained(event)
            }

        case .window:
            guard windowActionsEnabled else {
                return Unmanaged.passUnretained(event)
            }
            return dispatchExtendedAction(
                decision.action,
                event: event,
                proxy: proxy
            )

        case .cycleInputSource:
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else {
                return nil
            }
            DispatchQueue.main.async { [inputSourceCycler] in
                inputSourceCycler()
            }
            return nil

        case .openApplication, .finderClipboard, .closeFrontWindow,
             .captureWindow, .captureSelection, .recordSelection:
            return dispatchExtendedAction(
                decision.action,
                event: event,
                proxy: proxy
            )
        }
    }

    private func dispatchExtendedAction(
        _ action: EngineAction,
        event: CGEvent,
        proxy: CGEventTapProxy
    ) -> Unmanaged<CGEvent>? {
        switch extendedActionHandler(action, event, proxy) {
        case .suppress:
            return nil
        case .passThrough, nil:
            return Unmanaged.passUnretained(event)
        }
    }

    /// Updates modifier-only Windows-key tracking before any potentially slow
    /// Accessibility query. Non-Command modifier changes, plain Shift+Arrow
    /// and bare or Shift-only letters leave through the tap immediately.
    func passesThroughBeforeContext(_ stroke: KeyboardStroke) -> Bool {
        passesThroughBeforeContext(stroke, originalKeyCode: nil)
    }

    func passesThroughBeforeContext(_ stroke: KeyboardStroke, originalKeyCode: UInt16?) -> Bool {
        let shouldOpenSpotlight = windowsKeyTapTracker.observe(stroke)

        if let originalKeyCode, AppleActionKey.functionKeys[originalKeyCode] != nil,
           stroke.modifiers.isEmpty {
            // Preserve bare Dictation even in browsers where plain F5 refreshes.
            return true
        }

        if stroke.phase == .flagsChanged {
            if shouldOpenSpotlight && windowsKeySearchEnabled {
                let context = contextProvider()
                if engine.permitsHostShortcut(in: context) {
                    DispatchQueue.main.async { [applicationOpener] in
                        applicationOpener("com.apple.Spotlight")
                    }
                }
            }
            return true
        }

        if UnmappedTypingFastPath.passesThrough(stroke) {
            return true
        }

        guard let decision = engine.contextFreeDecision(for: stroke) else {
            return false
        }
        return decision.action == .passThrough
    }

    private func dispatchReplacements(
        _ replacements: [KeyboardStroke],
        originalEvent: CGEvent,
        type: CGEventType,
        proxy: CGEventTapProxy
    ) -> ReplacementDispatchResult {
        if replacements.count == 1,
           let replacement = replacements.first,
           Self.rewrite(
               originalEvent,
               ofType: type,
               with: replacement
           ) {
            return .rewroteOriginal
        }

        guard let events = syntheticEventFactory.events(
            for: replacements,
            preservingAutoRepeatFrom: originalEvent
        ) else {
            return .failed
        }
        syntheticEventFactory.post(events, proxy: proxy, physicalFlags: originalEvent.flags)
        return .posted
    }

    private func recoverCommittedReplacement(
        physicalKey: PhysicalKeyboardKey,
        releases: [KeyboardStroke], physicalFlags: CGEventFlags, proxy: CGEventTapProxy
    ) -> Bool {
        KeyboardEmergencyRelease.perform(
            strokes: releases,
            makeEvents: { Self.emergencyReleaseEvents(for: $0, physicalFlags: physicalFlags) },
            publish: { [self] events in
                syntheticEventFactory.post(events, proxy: proxy, physicalFlags: physicalFlags)
            },
            complete: { [self] in
                replacementTransactions.complete(physicalKey: physicalKey)
            }
        )
    }

    /// Rewrites a same-key modifier mapping on the event already owned by the
    /// tap. This avoids suppress-then-post gaps and preserves the originating
    /// event source, timestamp, keyboard type, and key-shape flags.
    static func rewrite(
        _ event: CGEvent,
        ofType type: CGEventType,
        with stroke: KeyboardStroke
    ) -> Bool {
        let expectedType: CGEventType
        switch stroke.phase {
        case .down:
            expectedType = .keyDown
        case .up:
            expectedType = .keyUp
        case .flagsChanged:
            return false
        }
        guard type == expectedType else {
            return false
        }
        guard event.getIntegerValueField(.keyboardEventKeycode)
            == Int64(stroke.keyCode) else {
            return false
        }

        event.setIntegerValueField(
            .keyboardEventKeycode,
            value: Int64(stroke.keyCode)
        )
        // Keep Command across Tab presses until Option's flagsChanged event.
        // If modifiers came up first, don't reintroduce them on the key-up.
        if type == .keyDown || !event.flags.intersection(shortcutModifierFlags).isEmpty {
            event.flags = composedFlags(
                targetShape: event.flags,
                ambient: event.flags,
                modifiers: stroke.modifiers
            )
        }
        event.setIntegerValueField(
            .eventSourceUserData,
            value: syntheticEventMarker
        )
        return true
    }

    /// The only media-key chords Windsify translates: Alt+F4 and Ctrl+F4 on
    /// the media-mode F4 key. The decoder has already removed Fn.
    static func isMediaRowCloseChord(_ stroke: KeyboardStroke) -> Bool {
        stroke.keyCode == MacKeyCode.f4
            && (stroke.modifiers == [.option] || stroke.modifiers == [.control])
    }

    static func keyboardStroke(
        from event: CGEvent,
        type: CGEventType
    ) -> KeyboardStroke? {
        decodedKeyEvent(from: event, type: type)?.stroke
    }

    private static func decodedKeyEvent(
        from event: CGEvent,
        type: CGEventType
    ) -> (stroke: KeyboardStroke, physicalKey: PhysicalKeyboardKey, isRepeat: Bool)? {
        if type == Self.systemDefinedEventType,
           let appKitEvent = NSEvent(cgEvent: event),
           appKitEvent.subtype.rawValue == 8 {
            let data = appKitEvent.data1
            guard let decoded = SystemDefinedKeyDecoder.decode(
                data1: data,
                modifiers: keyModifiers(from: event.flags)
            ) else { return nil }
            // NX auxiliary events carry their repeat bit in data1.
            return (decoded.stroke, .auxiliaryKeyType(decoded.keyType), data & 1 != 0)
        }

        let phase: KeyPhase
        switch type {
        case .keyDown:
            phase = .down
        case .keyUp:
            phase = .up
        case .flagsChanged:
            phase = .flagsChanged
        default:
            return nil
        }

        let rawKeyCode = UInt16(
            event.getIntegerValueField(.keyboardEventKeycode)
        )
        let actionFunctionKey = (type == .keyDown || type == .keyUp)
            ? AppleActionKey.functionKeys[rawKeyCode] : nil
        let keyCode = actionFunctionKey ?? rawKeyCode
        var modifiers = keyModifiers(from: event.flags)
        if actionFunctionKey != nil {
            // SecondaryFn marks the action-key layer; it does not mean that
            // the user deliberately added Fn to this shortcut.
            modifiers.remove(.function)
        }
        // A forward-delete key can also carry SecondaryFn (including when
        // macOS resolves Fn+Backspace to key code 117). Its key code already
        // identifies the Delete action, so Fn is not a shortcut modifier.
        if [
            MacKeyCode.home,
            MacKeyCode.end,
            MacKeyCode.forwardDelete,
            MacKeyCode.leftArrow,
            MacKeyCode.rightArrow,
            MacKeyCode.downArrow,
            MacKeyCode.upArrow,
        ].contains(keyCode) {
            modifiers.remove(.function)
        }

        let stroke = KeyboardStroke(
            keyCode: keyCode,
            phase: phase,
            modifiers: modifiers
        )
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        return (stroke, .keyCode(rawKeyCode), isRepeat)
    }

    /// External navigation keys can arrive with SecondaryFn as a key-shape
    /// flag. Leaving it on a native Shift+Arrow event lets macOS interpret the
    /// event as an enabled Fn+Shift symbolic shortcut before the text control
    /// sees it. Remove only that shape flag while preserving Shift, NumericPad,
    /// the originating source, and left/right device-specific state.
    @discardableResult
    static func normalizeNativeShiftSelectionEvent(
        _ event: CGEvent,
        stroke: KeyboardStroke
    ) -> Bool {
        guard stroke.phase == .down || stroke.phase == .up,
              [
                  MacKeyCode.leftArrow,
                  MacKeyCode.rightArrow,
                  MacKeyCode.downArrow,
                  MacKeyCode.upArrow,
              ].contains(stroke.keyCode),
              stroke.modifiers == [.shift],
              event.flags.contains(.maskSecondaryFn) else {
            return false
        }

        event.flags.remove(.maskSecondaryFn)
        return true
    }

    static func keyModifiers(
        from flags: CGEventFlags
    ) -> Set<KeyModifier> {
        var modifiers: Set<KeyModifier> = []
        if flags.contains(.maskCommand) {
            modifiers.insert(.command)
        }
        if flags.contains(.maskControl) {
            modifiers.insert(.control)
        }
        if flags.contains(.maskAlternate) {
            modifiers.insert(.option)
        }
        if flags.contains(.maskShift) {
            modifiers.insert(.shift)
        }
        if flags.contains(.maskSecondaryFn) {
            modifiers.insert(.function)
        }
        return modifiers
    }

    static func cgEventFlags(
        from modifiers: Set<KeyModifier>
    ) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) {
            flags.insert(.maskCommand)
        }
        if modifiers.contains(.control) {
            flags.insert(.maskControl)
        }
        if modifiers.contains(.option) {
            flags.insert(.maskAlternate)
        }
        if modifiers.contains(.shift) {
            flags.insert(.maskShift)
        }
        if modifiers.contains(.function) {
            flags.insert(.maskSecondaryFn)
        }
        return flags
    }

    private static let shortcutModifierFlags: CGEventFlags = [
        .maskCommand, .maskControl, .maskAlternate, .maskShift,
    ]

    static func composedFlags(
        targetShape: CGEventFlags,
        ambient: CGEventFlags,
        modifiers: Set<KeyModifier>
    ) -> CGEventFlags {
        let ambientFlags: CGEventFlags = [
            .maskAlphaShift,
            .maskNonCoalesced,
        ]
        var flags = targetShape.subtracting(shortcutModifierFlags)
        // Physical events also carry left/right device bits (IOLLEvent.h).
        // Clearing only maskControl left NX_DEVICELCTLKEYMASK set on the
        // captured Claude Ctrl+C event: 0x40101 became contradictory 0x100101.
        // Retain side information only for modifier families still requested.
        let deviceModifierBits: [(KeyModifier, UInt64)] = [
            (.control, 0x00002001), (.shift, 0x00000006),
            (.command, 0x00000018), (.option, 0x00000060),
        ]
        for (modifier, bits) in deviceModifierBits where !modifiers.contains(modifier) {
            flags.remove(CGEventFlags(rawValue: bits))
        }
        flags.formUnion(ambient.intersection(ambientFlags))
        flags.formUnion(
            cgEventFlags(from: modifiers)
                .intersection(shortcutModifierFlags)
        )
        if modifiers.contains(.function) {
            flags.insert(.maskSecondaryFn)
        }
        return flags
    }

    // Quartz can keep the last event’s flags after the chord. Restore on
    // the target key-up itself, never on a repeat or between steps of a batch.
    // Preserve target key shape (Fn, keypad) and ambient Caps Lock.
    static func restoreModifiers(on event: CGEvent?, from physicalFlags: CGEventFlags) {
        guard let event, event.type == .keyUp else { return }
        let mask = shortcutModifierFlags.union(CGEventFlags(rawValue: 0x207f)) // IOLLEvent.h left/right bits
        event.flags = event.flags.subtracting(mask).union(physicalFlags.intersection(mask))
    }

    // In the tap we trust the incoming event's flags as the device state at
    // that instant. Stop and asynchronous Spotlight have no triggering event.
    // Read individual modifier keys there because the aggregate state can
    // include our mapped down, while we never post modifier keys themselves.
    static func heldModifiers() -> CGEventFlags {
        guard !InputRuntimeSafety.isTestHost else { return [] }
        var flags: CGEventFlags = []
        let keys: [(CGKeyCode, CGEventFlags, UInt64)] = [
            (59, .maskControl, 1), (62, .maskControl, 0x2000),
            (56, .maskShift, 2), (60, .maskShift, 4),
            (55, .maskCommand, 8), (54, .maskCommand, 0x10),
            (58, .maskAlternate, 0x20), (61, .maskAlternate, 0x40),
        ]
        for (key, family, side) in keys where CGEventSource.keyState(.hidSystemState, key: key) {
            flags.formUnion([family, CGEventFlags(rawValue: side)])
        }
        return flags
    }

    static func emergencyReleaseEvents(
        for strokes: [KeyboardStroke], physicalFlags: CGEventFlags,
        factory: SyntheticKeyboardEventFactory = SyntheticKeyboardEventFactory()
    ) -> [CGEvent]? {
        guard let source = CGEventSource(
            stateID: .combinedSessionState
        ) else {
            return nil
        }

        var events: [CGEvent] = []
        events.reserveCapacity(strokes.count)
        for stroke in strokes {
            guard stroke.phase == .up,
                  let event = factory.replacementEvent(for: stroke, source: source, ambient: physicalFlags) else {
                return nil
            }
            restoreModifiers(on: event, from: physicalFlags)
            events.append(event)
        }
        return events
    }

    private static func eventMask(
        for types: [CGEventType]
    ) -> CGEventMask {
        types.reduce(CGEventMask(0)) { mask, type in
            mask | (CGEventMask(1) << type.rawValue)
        }
    }

    private static func openApplication(_ bundleIdentifier: String) {
        guard !InputRuntimeSafety.isTestHost else { return }
        if bundleIdentifier == "com.apple.Spotlight" {
            SystemSearchActivation.activate()
            return
        }
        guard let applicationURL = NSWorkspace.shared
            .urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(
            at: applicationURL,
            configuration: configuration,
            completionHandler: { _, _ in }
        )
    }

    private static func frontmostContext(engine: any KeyboardMappingEvaluating) -> MappingContext {
        let app = NSWorkspace.shared.frontmostApplication
        let secure = IsSecureEventInputEnabled()
        guard !secure else { return MappingContext(bundleIdentifier: app?.bundleIdentifier, isSecureInput: true) }
        if let app, let context = engine.codeEditorContext(bundleIdentifier: app.bundleIdentifier,
                                                           processIdentifier: app.processIdentifier) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                return MappingContext(keyboardMappingExcluded: true)
            }
            return context
        }
        return MappingContext(bundleIdentifier: app?.bundleIdentifier, isTextInput: focusedElementIsTextInput())
    }

    private static func focusedElementIsTextInput() -> Bool {
        var seenElements: Set<AXUIElement> = []
        let candidates = focusedUIElementResolutions()
            .map(\.element)
            .filter { seenElements.insert($0).inserted }

        return AccessibilityTextInputCandidateResolver.isTextInput(
            candidates: candidates,
            classifiesAsTextInput: elementIsTextInput,
            parent: { element in
                elementAttribute(
                    kAXParentAttribute as CFString,
                    of: element
                )
            }
        )
    }

    private static func elementIsTextInput(_ element: AXUIElement) -> Bool {
        return TextInputAccessibilityClassifier.isTextInput(
            role: stringAttribute(
                kAXRoleAttribute as CFString,
                of: element
            ),
            subrole: stringAttribute(
                kAXSubroleAttribute as CFString,
                of: element
            ),
            isEditable: boolAttribute(
                kAXIsEditableAttribute as CFString,
                of: element
            ),
            valueIsSettable: attributeIsSettable(
                kAXValueAttribute as CFString,
                of: element
            ),
            selectedTextRangeIsSettable: attributeIsSettable(
                kAXSelectedTextRangeAttribute as CFString,
                of: element
            )
        )
    }

    private static func focusedUIElementResolution()
        -> AccessibilityFocusResolver.Resolution<AXUIElement>? {
        focusedUIElementResolutions().first
    }

    private static func focusedUIElementResolutions()
        -> [AccessibilityFocusResolver.Resolution<AXUIElement>] {
        let systemWideElement = AXUIElementCreateSystemWide()
        return AccessibilityFocusResolver.resolutions(
            systemWideElement: systemWideElement,
            focusedElement: { element in
                elementAttribute(
                    kAXFocusedUIElementAttribute as CFString,
                    of: element
                )
            },
            focusedApplication: { element in
                elementAttribute(
                    kAXFocusedApplicationAttribute as CFString,
                    of: element
                )
            },
            frontmostApplication: {
                guard let processIdentifier = NSWorkspace.shared
                    .frontmostApplication?
                    .processIdentifier else {
                    return nil
                }
                return AXUIElementCreateApplication(processIdentifier)
            }
        )
    }

    /// Native single-line fields hosted by system sheets can ignore synthetic
    /// Command+Arrow events even though they accept Accessibility selection
    /// changes. Move the insertion caret directly when the required metadata
    /// is available, then let the ordinary replacement remain the fallback
    /// for web editors, text areas, and controls with incomplete AX support.
    private func moveNativeSingleLineCaretIfSupported(
        for decision: RuleDecision,
        stroke: KeyboardStroke
    ) -> Bool {
        guard !InputRuntimeSafety.isTestHost else { return false }
        let directRuleIDs: Set<String> = [
            "editing.home",
            "editing.end",
            "editing.control-home",
            "editing.control-end",
        ]
        guard directRuleIDs.contains(decision.ruleID),
              stroke.phase != .flagsChanged,
              let resolution = Self.focusedUIElementResolution(),
              let element = Self.singleLineTextElement(
                  startingAt: resolution.element
              ),
              let characterCount = Self.integerAttribute(
                  kAXNumberOfCharactersAttribute as CFString,
                  of: element
              ),
              let location = AccessibilityTextCaretResolver.location(
                  forRuleID: decision.ruleID,
                  characterCount: characterCount
              ) else {
            return false
        }

        var range = CFRange(location: location, length: 0)
        guard let rangeValue = AXValueCreate(.cfRange, &range) else {
            return false
        }
        return AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            rangeValue
        ) == .success
    }

    private static func singleLineTextElement(
        startingAt element: AXUIElement,
        maximumAncestorDepth: Int = 4
    ) -> AXUIElement? {
        let supportedRoles: Set<String> = [
            "AXTextField",
            "AXSearchField",
            "AXComboBox",
        ]
        var current: AXUIElement? = element

        for _ in 0...maximumAncestorDepth {
            guard let candidate = current else {
                break
            }
            if let role = stringAttribute(
                kAXRoleAttribute as CFString,
                of: candidate
            ),
               supportedRoles.contains(role),
               attributeIsSettable(
                   kAXSelectedTextRangeAttribute as CFString,
                   of: candidate
               ) {
                return candidate
            }
            current = elementAttribute(
                kAXParentAttribute as CFString,
                of: candidate
            )
        }
        return nil
    }

    #if !DEBUG
    /// Removes snapshots written by pre-release developer builds that used the
    /// production bundle identifier. Release builds contain no recorder.
    private static func removeLegacyKeyboardFocusDiagnosticState(
        defaults: UserDefaults = .standard
    ) {
        defaults.removeObject(
            forKey: "keyboardFocusDiagnosticsEnabled"
        )
        defaults.removeObject(
            forKey: "keyboardFocusDiagnosticSnapshot"
        )
    }
    #endif

    private static func elementAttribute(
        _ attribute: CFString,
        of element: AXUIElement
    ) -> AXUIElement? {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &rawValue
        ) == .success,
              let rawValue,
              CFGetTypeID(rawValue) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeBitCast(rawValue, to: AXUIElement.self)
    }

    private static func stringAttribute(
        _ attribute: CFString,
        of element: AXUIElement
    ) -> String? {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &rawValue
        ) == .success else {
            return nil
        }
        return rawValue as? String
    }

    private static func boolAttribute(
        _ attribute: CFString,
        of element: AXUIElement
    ) -> Bool {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &rawValue
        ) == .success,
              let rawValue,
              CFGetTypeID(rawValue) == CFBooleanGetTypeID() else {
            return false
        }
        return CFBooleanGetValue((rawValue as! CFBoolean))
    }

    private static func integerAttribute(
        _ attribute: CFString,
        of element: AXUIElement
    ) -> Int? {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &rawValue
        ) == .success,
              let number = rawValue as? NSNumber else {
            return nil
        }
        return number.intValue
    }

    private static func attributeIsSettable(
        _ attribute: CFString,
        of element: AXUIElement
    ) -> Bool {
        var isSettable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(
            element,
            attribute,
            &isSettable
        ) == .success else {
            return false
        }
        return isSettable.boolValue
    }
}

#if DEBUG
/// Opt-in developer diagnostics for Home/End rule selection. Keep this type
/// behind the DEBUG compilation condition so production builds cannot write
/// keyboard event metadata. Even in Debug, persist only the minimum values
/// permitted by the repository privacy policy.
enum KeyboardFocusDiagnostics {
    static let enabledDefaultsKey = "keyboardFocusDiagnosticsEnabled"
    static let snapshotDefaultsKey = "keyboardFocusDiagnosticSnapshot"

    static func recordIfEnabled(
        stroke: KeyboardStroke,
        decision: RuleDecision,
        defaults: UserDefaults = .standard
    ) {
        guard defaults.bool(forKey: enabledDefaultsKey),
              stroke.keyCode == MacKeyCode.home
                || stroke.keyCode == MacKeyCode.end else {
            return
        }

        defaults.set(
            [
                "keyCode": Int(stroke.keyCode),
                "ruleID": decision.ruleID,
            ],
            forKey: snapshotDefaultsKey
        )
    }
}
#endif
