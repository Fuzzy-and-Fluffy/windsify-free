import AppKit
import Carbon
import Foundation

/// The event's original key, independent of aliases used by shortcut policy.
enum PhysicalKeyboardKey: Hashable {
    case keyCode(UInt16)
    case auxiliaryKeyType(Int)
}

/// A native key-down must not acquire a different mapping on repeat/key-up
/// after the user moves focus into another pane or changes a preference.
struct NativeKeyboardTransactionStore {
    private var pressed: Set<PhysicalKeyboardKey> = []

    mutating func begin(_ key: PhysicalKeyboardKey) { pressed.insert(key) }

    mutating func continues(_ key: PhysicalKeyboardKey, phase: KeyPhase, isRepeat: Bool) -> Bool {
        if phase == .down && !isRepeat {
            pressed.remove(key)
            return false
        }
        guard phase != .flagsChanged, pressed.contains(key) else { return false }
        if phase == .up { pressed.remove(key) }
        return true
    }
}

/// Ordinary typing that no Free or Pro rule maps in any application, focus,
/// secure-input or remote-desktop context: a bare or Shift-only letter key.
/// The event adapter passes these before any Accessibility focus query, so
/// typing never waits on a slow AX tree. Tests lock that every engine still
/// passes these strokes through in every context.
enum UnmappedTypingFastPath {
    static let letterKeyCodes: Set<UInt16> = [
        MacKeyCode.a, MacKeyCode.b, MacKeyCode.c, MacKeyCode.d, MacKeyCode.e,
        MacKeyCode.f, MacKeyCode.g, MacKeyCode.h, MacKeyCode.i, MacKeyCode.j,
        MacKeyCode.k, MacKeyCode.l, MacKeyCode.m, MacKeyCode.n, MacKeyCode.o,
        MacKeyCode.p, MacKeyCode.q, MacKeyCode.r, MacKeyCode.s, MacKeyCode.t,
        MacKeyCode.u, MacKeyCode.v, MacKeyCode.w, MacKeyCode.x, MacKeyCode.y,
        MacKeyCode.z,
    ]

    static func passesThrough(_ stroke: KeyboardStroke) -> Bool {
        (stroke.phase == .down || stroke.phase == .up)
            && letterKeyCodes.contains(stroke.keyCode)
            && (stroke.modifiers.isEmpty || stroke.modifiers == [.shift])
    }
}

/// Classifies Accessibility metadata without reading an element's text value.
/// Web editors frequently expose a generic role plus editable/settable
/// metadata instead of a native AXTextField or AXTextArea role.
enum TextInputAccessibilityClassifier {
    private static let nativeTextRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField",
    ]

    private static let webContainerRoles: Set<String> = [
        "AXGroup",
        "AXWebArea",
        "AXGenericContainer",
        "AXUnknown",
    ]

    static func isTextInput(
        role: String?,
        subrole: String?,
        isEditable: Bool,
        valueIsSettable: Bool,
        selectedTextRangeIsSettable: Bool
    ) -> Bool {
        if let role, nativeTextRoles.contains(role) {
            return true
        }
        if subrole == "AXSearchField" {
            return true
        }
        if isEditable || selectedTextRangeIsSettable {
            return true
        }
        guard let role, webContainerRoles.contains(role) else {
            return false
        }
        return valueIsSettable
    }
}

/// Resolves the focused control through the application that is actually
/// accepting keyboard input. System Open/Save panels can be hosted outside the
/// application's ordinary frontmost Accessibility tree.
enum AccessibilityFocusResolver {
    enum Source: String, Equatable {
        case keyboardFocusApplication
        case systemWide
        case frontmostApplication
    }

    struct Resolution<Element> {
        let element: Element
        let source: Source
    }

    static func resolve<Element>(
        systemWideElement: Element,
        focusedElement: (Element) -> Element?,
        focusedApplication: (Element) -> Element?,
        frontmostApplication: () -> Element?
    ) -> Resolution<Element>? {
        resolutions(
            systemWideElement: systemWideElement,
            focusedElement: focusedElement,
            focusedApplication: focusedApplication,
            frontmostApplication: frontmostApplication
        ).first
    }

    /// Returns every focused-element source in priority order. Some browsers
    /// expose a generic page container from the application while the
    /// system-wide Accessibility object exposes the actual web editor. Callers
    /// that classify focus should inspect all candidates instead of stopping
    /// at the first non-nil element.
    static func resolutions<Element>(
        systemWideElement: Element,
        focusedElement: (Element) -> Element?,
        focusedApplication: (Element) -> Element?,
        frontmostApplication: () -> Element?
    ) -> [Resolution<Element>] {
        var results: [Resolution<Element>] = []

        if let application = focusedApplication(systemWideElement),
           let element = focusedElement(application) {
            results.append(
                Resolution(
                    element: element,
                    source: .keyboardFocusApplication
                )
            )
        }

        if let element = focusedElement(systemWideElement) {
            results.append(
                Resolution(element: element, source: .systemWide)
            )
        }

        if let application = frontmostApplication(),
           let element = focusedElement(application) {
            results.append(
                Resolution(
                    element: element,
                    source: .frontmostApplication
                )
            )
        }

        return results
    }
}

/// Some system dialogs focus an internal child of an editable control rather
/// than the AXTextField itself. Check a small, bounded ancestor chain so Home
/// and End still recognize the surrounding editor without scanning UI content.
enum AccessibilityTextInputFocusResolver {
    static func isTextInput<Element>(
        startingAt element: Element,
        maximumAncestorDepth: Int = 4,
        classifiesAsTextInput: (Element) -> Bool,
        parent: (Element) -> Element?
    ) -> Bool {
        var current: Element? = element
        var depth = 0

        while let candidate = current,
              depth <= maximumAncestorDepth {
            if classifiesAsTextInput(candidate) {
                return true
            }
            current = parent(candidate)
            depth += 1
        }
        return false
    }
}

/// Classifies every Accessibility focus source before concluding that the
/// current control is not editable. This is important for web editors where
/// the application-level source can be a generic AXWebArea while the
/// system-wide source points at the actual text entry area.
enum AccessibilityTextInputCandidateResolver {
    static func isTextInput<Element>(
        candidates: [Element],
        maximumAncestorDepth: Int = 4,
        classifiesAsTextInput: (Element) -> Bool,
        parent: (Element) -> Element?
    ) -> Bool {
        candidates.contains { candidate in
            AccessibilityTextInputFocusResolver.isTextInput(
                startingAt: candidate,
                maximumAncestorDepth: maximumAncestorDepth,
                classifiesAsTextInput: classifiesAsTextInput,
                parent: parent
            )
        }
    }
}

/// Resolves the caret destination for native single-line fields without
/// inspecting their text. Character count is Accessibility metadata; the
/// actual element value never needs to be copied.
enum AccessibilityTextCaretResolver {
    static func location(
        forRuleID ruleID: String,
        characterCount: Int
    ) -> Int? {
        guard characterCount >= 0 else {
            return nil
        }

        switch ruleID {
        case "editing.home", "editing.control-home":
            return 0
        case "editing.end", "editing.control-end":
            return characterCount
        default:
            return nil
        }
    }
}

/// Tracks a modifier-only Windows-key tap without retaining any typed input.
/// A chord cancels the pending tap; releasing Command then opens Spotlight.
struct WindowsKeyTapTracker {
    private(set) var pressedCommandKeys: Set<UInt16> = []
    private var isCandidate = false

    mutating func observe(_ stroke: KeyboardStroke) -> Bool {
        if stroke.phase == .flagsChanged,
           stroke.keyCode == MacKeyCode.leftCommand
            || stroke.keyCode == MacKeyCode.rightCommand {
            if !pressedCommandKeys.contains(stroke.keyCode),
               stroke.modifiers.contains(.command) {
                pressedCommandKeys.insert(stroke.keyCode)
                if pressedCommandKeys.count == 1 {
                    isCandidate = true
                }
                return false
            }

            pressedCommandKeys.remove(stroke.keyCode)
            let shouldOpen = pressedCommandKeys.isEmpty && isCandidate
            if pressedCommandKeys.isEmpty {
                isCandidate = false
            }
            return shouldOpen
        }

        if !pressedCommandKeys.isEmpty,
           stroke.phase == .down {
            isCandidate = false
        }
        return false
    }
}

/// Commits a key-down replacement until the matching physical key-up. This
/// prevents a focus, secure-input, or modifier change between the two events
/// from producing a different policy decision and an unmatched synthetic key.
struct KeyboardReplacementTransactionStore {
    private struct Transaction {
        let replacements: [KeyboardStroke]
        let allowsAutoRepeat: Bool
    }

    private var replacementsByPhysicalKey: [PhysicalKeyboardKey: Transaction] = [:]

    mutating func commit(
        physicalKey: PhysicalKeyboardKey,
        phase: KeyPhase,
        replacements: [KeyboardStroke],
        allowsAutoRepeat: Bool = true
    ) {
        guard phase == .down else {
            return
        }
        replacementsByPhysicalKey[physicalKey] = Transaction(
            replacements: replacements, allowsAutoRepeat: allowsAutoRepeat
        )
    }

    func keyUpReplacements(
        for physicalKey: PhysicalKeyboardKey
    ) -> [KeyboardStroke]? {
        guard let replacements = replacementsByPhysicalKey[physicalKey]?.replacements else {
            return nil
        }
        return replacements.map {
            KeyboardStroke(
                keyCode: $0.keyCode,
                phase: .up,
                modifiers: $0.modifiers
            )
        }
    }

    mutating func complete(physicalKey: PhysicalKeyboardKey) {
        replacementsByPhysicalKey.removeValue(forKey: physicalKey)
    }

    /// An empty sequence consumes a repeat while keeping the release paired.
    func autoRepeatReplacements(
        for physicalKey: PhysicalKeyboardKey
    ) -> [KeyboardStroke]? {
        guard let transaction = replacementsByPhysicalKey[physicalKey] else {
            return nil
        }
        guard transaction.allowsAutoRepeat else { return [] }
        return transaction.replacements.map {
            KeyboardStroke(
                keyCode: $0.keyCode,
                phase: .down,
                modifiers: $0.modifiers
            )
        }
    }

    mutating func releaseAll() -> [KeyboardStroke] {
        let releases = replacementsByPhysicalKey.values.flatMap { transaction in
            transaction.replacements.map {
                KeyboardStroke(
                    keyCode: $0.keyCode,
                    phase: .up,
                    modifiers: $0.modifiers
                )
            }
        }
        replacementsByPhysicalKey.removeAll()
        return releases
    }

}

/// Publishes an emergency release as an all-or-nothing transaction. A partial
/// batch must never clear the committed mapping because its remaining target
/// keys would have no matching key-up.
enum KeyboardEmergencyRelease {
    static func perform<Event>(
        strokes: [KeyboardStroke],
        makeEvents: ([KeyboardStroke]) -> [Event]?,
        publish: ([Event]) -> Void,
        complete: () -> Void
    ) -> Bool {
        guard !strokes.isEmpty,
              let events = makeEvents(strokes),
              events.count == strokes.count else {
            return false
        }

        publish(events)
        complete()
        return true
    }
}

/// Apple Silicon action keys can arrive as ordinary Quartz key events rather
/// than NX_SYSDEFINED. Keep that namespace separate from HID usages and NX
/// auxiliary key types. See docs/function-key-compatibility.md for evidence.
enum AppleActionKey {
    static let functionKeys: [UInt16: UInt16] = [
        0xA0: MacKeyCode.f3, // Mission Control
        0xB0: MacKeyCode.f5, // Dictation (also emitted by a configured Globe key)
        0xB1: MacKeyCode.f4, // Spotlight
        0xB2: MacKeyCode.f6, // Do Not Disturb
    ]

    static let names: [UInt16: String] = [
        0xA0: "Mission Control", 0xB0: "Dictation",
        0xB1: "Spotlight", 0xB2: "Do Not Disturb",
    ]
}

/// Decodes public macOS media-key events into F-key strokes. The event tap
/// translates only Alt+F4 and Ctrl+F4 on the media-mode F4 key; every other
/// media event keeps its native action. Unknown consumer keys fail open.
enum SystemDefinedKeyDecoder {
    // These two auxiliary-key values are emitted by modern Apple keyboards
    // but are not named in the public SDK header.
    private static let missionControlKeyType = 32
    private static let launchpadKeyType = 33

    private static let functionKeyByAuxiliaryKeyType: [Int: UInt16] = [
        Int(NX_KEYTYPE_BRIGHTNESS_DOWN): MacKeyCode.f1,
        Int(NX_KEYTYPE_BRIGHTNESS_UP): MacKeyCode.f2,
        missionControlKeyType: MacKeyCode.f3,
        Int(NX_KEYTYPE_LAUNCH_PANEL): MacKeyCode.f4,
        launchpadKeyType: MacKeyCode.f4,
        Int(NX_KEYTYPE_ILLUMINATION_DOWN): MacKeyCode.f5,
        Int(NX_KEYTYPE_ILLUMINATION_UP): MacKeyCode.f6,
        Int(NX_KEYTYPE_PREVIOUS): MacKeyCode.f7,
        Int(NX_KEYTYPE_REWIND): MacKeyCode.f7,
        Int(NX_KEYTYPE_PLAY): MacKeyCode.f8,
        Int(NX_KEYTYPE_NEXT): MacKeyCode.f9,
        Int(NX_KEYTYPE_FAST): MacKeyCode.f9,
        Int(NX_KEYTYPE_MUTE): MacKeyCode.f10,
        Int(NX_KEYTYPE_SOUND_DOWN): MacKeyCode.f11,
        Int(NX_KEYTYPE_SOUND_UP): MacKeyCode.f12,
    ]

    static func decode(
        data1: Int,
        modifiers: Set<KeyModifier>
    ) -> (stroke: KeyboardStroke, keyType: Int)? {
        let keyType = (data1 & 0xFFFF_0000) >> 16
        guard let keyCode = functionKeyByAuxiliaryKeyType[keyType] else {
            return nil
        }

        let state = (data1 & 0x0000_FF00) >> 8
        let phase: KeyPhase
        switch state {
        case 0xA:
            phase = .down
        case 0xB:
            phase = .up
        default:
            return nil
        }

        let stroke = KeyboardStroke(
            keyCode: keyCode,
            phase: phase,
            modifiers: modifiers.subtracting([.function])
        )
        return (stroke, keyType)
    }
}

enum SystemInputSourceCycler {
    static func selectNext() {
        guard !InputRuntimeSafety.isTestHost else { return }
        let properties: [CFString: Any] = [
            kTISPropertyInputSourceCategory:
                kTISCategoryKeyboardInputSource!,
            kTISPropertyInputSourceIsEnabled: true,
            kTISPropertyInputSourceIsSelectCapable: true,
        ]

        guard let rawSources = TISCreateInputSourceList(
            properties as CFDictionary,
            false
        )?.takeRetainedValue() as? [TISInputSource],
              !rawSources.isEmpty else {
            return
        }

        let current = TISCopyCurrentKeyboardInputSource()
            .takeRetainedValue()
        let currentIndex = rawSources.firstIndex {
            CFEqual($0, current)
        } ?? -1
        let nextIndex = (currentIndex + 1) % rawSources.count
        TISSelectInputSource(rawSources[nextIndex])
    }
}
