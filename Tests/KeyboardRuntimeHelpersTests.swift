import Carbon
import os
import XCTest
@testable import WindsifyMac

final class KeyboardRuntimeHelpersTests: XCTestCase {
    private static let injectedKeyboardType: Int64 = 0xFACE

    static func factoryWithStaleFlags() -> SyntheticKeyboardEventFactory {
        var factory = SyntheticKeyboardEventFactory(sourceProvider: { _ in CGEventSource(stateID: .privateState) })
        factory.makeEvent = { source, code, down in
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            // Simulate the state table at construction without posting to the session.
            event?.flags = [.maskSecondaryFn, .maskNumericPad, .maskHelp, .maskCommand, .maskAlternate,
                            .maskShift, .maskControl, .maskAlphaShift, .maskNonCoalesced,
                            CGEventFlags(rawValue: 0x2000_207f)]
            // A direct Quartz construction would otherwise have the same natural flags.
            event?.setIntegerValueField(.keyboardEventKeyboardType, value: injectedKeyboardType)
            return event
        }
        return factory
    }

    func testCachedShapeSurvivesContentionOnKeyUp() {
        let creationLock = OSAllocatedUnfairLock<Void>()
        let shapes = SyntheticKeyShapeSource(creationLock: creationLock)
        let arrow: CGEventFlags = [.maskSecondaryFn, .maskNumericPad]
        XCTAssertEqual(shapes.flags(for: MacKeyCode.leftArrow, keyDown: true), arrow)

        let locked = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = expectation(description: "Creation lock released")
        DispatchQueue.global().async {
            creationLock.withLock {
                locked.signal()
                XCTAssertEqual(release.wait(timeout: .now() + 2), .success)
            }
            finished.fulfill()
        }
        XCTAssertEqual(locked.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(shapes.flags(for: MacKeyCode.leftArrow, keyDown: false), arrow)
        release.signal()
        wait(for: [finished], timeout: 2)
    }

    func testShapeSourceRetriesOnNextUseThenThrottlesRepeatedFailures() throws {
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        let original = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: MacKeyCode.f5, keyDown: true))
        original.flags = []
        var attempts = 0
        var now: TimeInterval = 10
        var factory = SyntheticKeyboardEventFactory()
        factory.shapeSource = SyntheticKeyShapeSource(makeSource: {
            attempts += 1
            return attempts < 3 ? nil : CGEventSource(stateID: .privateState)
        }, now: { now })
        func rewrite() -> CGEvent? {
            factory.events(for: [KeyboardStroke(keyCode: MacKeyCode.leftArrow)],
                           preservingAutoRepeatFrom: original)?.first
        }

        XCTAssertNil(rewrite())
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(rewrite())
        XCTAssertEqual(attempts, 2)
        now += 0.5
        for _ in 0..<100 { XCTAssertNil(rewrite()) }
        XCTAssertEqual(attempts, 2)
        now += 0.5
        XCTAssertEqual(rewrite()?.flags, [.maskSecondaryFn, .maskNumericPad])
        XCTAssertEqual(rewrite()?.flags, [.maskSecondaryFn, .maskNumericPad])
        XCTAssertEqual(attempts, 3)
    }

    func testSyntheticModifiersUsePhysicalSidesAndExplicitFn() throws {
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        let original = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: MacKeyCode.a, keyDown: true))
        let rightShift = CGEventFlags(rawValue: 0x20004)
        original.flags = [rightShift, .maskSecondaryFn]
        let stroke = KeyboardStroke(keyCode: MacKeyCode.r, modifiers: [.shift, .function])
        let events = try XCTUnwrap(Self.factoryWithStaleFlags().events(for: [stroke], preservingAutoRepeatFrom: original))
        XCTAssertEqual(events.first?.flags, [rightShift, .maskSecondaryFn])
    }

    func testSyntheticTargetFlagsComeOnlyFromKeyAndAmbientState() throws {
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        let original = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: MacKeyCode.f5, keyDown: true))
        let factory = Self.factoryWithStaleFlags()
        let cases: [(Int, CGEventFlags)] = [
            (kVK_ANSI_KeypadEnter, .maskNumericPad),
            (kVK_ANSI_R, []),
            (kVK_Home, .maskSecondaryFn),
        ]
        for (key, shape) in cases {
            let strokes = [KeyPhase.down, .up].map {
                KeyboardStroke(keyCode: UInt16(key), phase: $0, modifiers: [.command])
            }
            original.flags = [.maskSecondaryFn, CGEventFlags(rawValue: 0x2000_0000)]
            let events = try XCTUnwrap(factory.events(for: strokes, preservingAutoRepeatFrom: original))
            for event in events {
                XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeyboardType), Self.injectedKeyboardType, "key \(key)")
            }
            let expected = shape.union(.maskCommand)
            XCTAssertEqual(events.map(\.flags), [expected, expected], "key \(key)")
        }
    }

    func testEmergencyReleasesRejectInheritedFlags() throws {
        let releases = [kVK_LeftArrow, kVK_ANSI_KeypadEnter, kVK_ANSI_R, kVK_Home].map {
            KeyboardStroke(keyCode: UInt16($0), phase: .up, modifiers: [.command])
        }
        let events = try XCTUnwrap(CGEventTapController.emergencyReleaseEvents(
            for: releases, physicalFlags: [.maskControl, .maskAlphaShift], factory: Self.factoryWithStaleFlags()
        ))
        for event in events {
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeyboardType), Self.injectedKeyboardType, "key \(key)")
        }
        let held: CGEventFlags = [.maskControl, .maskAlphaShift]
        XCTAssertEqual(events.map(\.flags), [
            [held, .maskSecondaryFn, .maskNumericPad], [held, .maskNumericPad], held, [held, .maskSecondaryFn],
        ])
    }

    func testSyntheticTargetShapeMatchesCleanQuartzEvents() throws {
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        let original = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: MacKeyCode.a, keyDown: true))
        original.flags = [.maskAlphaShift, .maskNonCoalesced]
        let factory = Self.factoryWithStaleFlags()
        let keys = [
            kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End,
            kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help, kVK_Delete, kVK_Return,
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        let shape: CGEventFlags = [.maskSecondaryFn, .maskNumericPad, .maskHelp]
        for key in keys {
            for phase in [KeyPhase.down, .up] {
                let stroke = KeyboardStroke(keyCode: UInt16(key), phase: phase, modifiers: [.command])
                let clean = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: stroke.keyCode,
                                                  keyDown: phase == .down))
                let event = try XCTUnwrap(factory.events(for: [stroke], preservingAutoRepeatFrom: original)?.first)
                XCTAssertEqual(event.flags, clean.flags.intersection(shape).union([original.flags, .maskCommand]),
                               "key \(key), \(phase)")
            }
        }
    }

    func testBareShortcutsRestorePhysicalModifiersInFree() throws {
        try Self.assertBareShortcutReleases(engine: KeyboardMappingEngine())
    }

    // The original key must be suppressed. Inspect exactly what the tap
    // would post, including a simulated modifier transition during the press.
    static func assertBareShortcutReleases(
        engine: any KeyboardMappingEvaluating,
        extra: [(MappingContext, UInt16, UInt16, CGEventFlags)] = []
    ) throws {
        let text = MappingContext(isTextInput: true)
        let cases = extra + [
            (text, MacKeyCode.home, MacKeyCode.leftArrow, CGEventFlags.maskCommand),
            (text, MacKeyCode.end, MacKeyCode.rightArrow, CGEventFlags.maskCommand),
        ]
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        let shortcutBits = CGEventFlags(rawValue: 0x1e207f)
        for (app, input, target, chord) in cases {
            for held: CGEventFlags in [[], CGEventFlags(rawValue: 0x20004)] { // none or right Shift
                let label = "key \(input) → \(target), held \(held.rawValue)"
                var context = app
                var posted: [CGEvent] = []
                var factory = factoryWithStaleFlags()
                factory.testHostPost = { posted.append(contentsOf: $0) }
                let tap = CGEventTapController(engine: engine, contextProvider: { context },
                                               syntheticEventFactory: factory)
                func send(_ type: CGEventType, flags: CGEventFlags, repeating: Bool = false) throws {
                    let event = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: input,
                                                      keyDown: type == .keyDown))
                    event.flags = flags
                    event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
                    XCTAssertNil(tap.handleEvent(proxy: proxy, type: type, event: event), label)
                }

                try send(.keyDown, flags: [])
                context = MappingContext(isSecureInput: true)
                try send(.keyDown, flags: [], repeating: true)
                if !held.isEmpty {
                    let shift = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: MacKeyCode.rightShift,
                                                      keyDown: true))
                    shift.flags = held
                    XCTAssertTrue(tap.handleEvent(proxy: proxy, type: .flagsChanged, event: shift)?
                        .takeUnretainedValue() === shift, label)
                }
                try send(.keyUp, flags: held)

                let repeats = input != MacKeyCode.f11 && input != MacKeyCode.f12
                XCTAssertEqual(posted.map(\.type), repeats ? [.keyDown, .keyDown, .keyUp] : [.keyDown, .keyUp], label)
                XCTAssertEqual(posted.map { $0.getIntegerValueField(.keyboardEventAutorepeat) },
                               repeats ? [0, 1, 0] : [0, 0], label)
                for outgoing in posted {
                    XCTAssertEqual(outgoing.getIntegerValueField(.keyboardEventKeycode), Int64(target), label)
                    XCTAssertEqual(outgoing.getIntegerValueField(.eventSourceUserData),
                                   CGEventTapController.syntheticEventMarker, label)
                }
                for down in posted.dropLast() {
                    XCTAssertEqual(down.flags.intersection(shortcutBits), chord, label)
                }
                let up = try XCTUnwrap(posted.last)
                XCTAssertEqual(up.flags.intersection(shortcutBits), held, label)
                if input == MacKeyCode.home || input == MacKeyCode.end {
                    for event in posted {
                        let modifiers = event.type == .keyUp ? held : chord
                        XCTAssertEqual(event.flags, [modifiers, .maskSecondaryFn, .maskNumericPad], label)
                    }
                }
            }
        }
    }

    func testOptionTabCyclesUntilOptionRelease() throws {
        try Self.assertTabCycle(engine: KeyboardMappingEngine(), reverse: false)
    }

    func testOptionShiftTabCyclesUntilOptionRelease() throws {
        try Self.assertTabCycle(engine: KeyboardMappingEngine(), reverse: true)
    }

    static func assertTabCycle(engine: any KeyboardMappingEvaluating, reverse: Bool) throws {
        let option: UInt16 = 58
        let shift: CGEventFlags = reverse ? CGEventFlags(rawValue: 0x20004) : []
        let leftOption = CGEventFlags(rawValue: 0x80020)
        let held = leftOption.union(shift)
        let mapped = CGEventFlags.maskCommand.union(shift)
        var events: [Step] = [(option, .flagsChanged, leftOption, leftOption)]
        if reverse { events.append((MacKeyCode.rightShift, .flagsChanged, held, held)) }
        for _ in 0..<3 {
            events.append((MacKeyCode.tab, .keyDown, held, mapped))
            events.append((MacKeyCode.tab, .keyUp, held, mapped))
        }
        events.append((option, .flagsChanged, shift, shift))
        if reverse { events.append((MacKeyCode.rightShift, .flagsChanged, [], [])) }
        try assertRewrites(engine, events)
    }

    func testControlReleasedBeforeCDoesNotReintroduceCommand() throws {
        let control: UInt16 = 59
        try Self.assertRewrites(KeyboardMappingEngine(), [
            (control, .flagsChanged, .maskControl, .maskControl),
            (MacKeyCode.c, .keyDown, .maskControl, .maskCommand),
            (control, .flagsChanged, [], []),
            (MacKeyCode.c, .keyUp, [], []),
        ])
    }

    func testUnrelatedShiftReleaseClearsMappedCommand() throws {
        let control: UInt16 = 59
        let shift = CGEventFlags(rawValue: 0x20004)
        try Self.assertRewrites(KeyboardMappingEngine(), [
            (control, .flagsChanged, .maskControl, .maskControl),
            (MacKeyCode.c, .keyDown, .maskControl, .maskCommand),
            (MacKeyCode.rightShift, .flagsChanged, [.maskControl, shift], [.maskControl, shift]),
            (control, .flagsChanged, shift, shift),
            (MacKeyCode.c, .keyUp, shift, .maskCommand),
            (MacKeyCode.rightShift, .flagsChanged, [], []),
        ])
    }

    private typealias Step = (UInt16, CGEventType, CGEventFlags, CGEventFlags)

    private static func assertRewrites(_ engine: any KeyboardMappingEvaluating, _ events: [Step]) throws {
        let controller = CGEventTapController(engine: engine, contextProvider: { MappingContext(isTextInput: true) })
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        for (index, step) in events.enumerated() {
            let (key, type, input, expected) = step
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: type == .keyDown))
            event.type = type
            event.flags = input
            let output = try XCTUnwrap(controller.handleEvent(proxy: proxy, type: type, event: event))
                .takeUnretainedValue()
            XCTAssertTrue(output === event)
            XCTAssertEqual(output.flags, expected, "step \(index), key \(key), type \(type)")
        }
    }

    func testShiftSelectionFastPathNeverQueriesAccessibilityContext() {
        var contextQueryCount = 0
        let controller = CGEventTapController(
            contextProvider: {
                contextQueryCount += 1
                return MappingContext(isTextInput: true)
            }
        )

        let strokes = [
            KeyboardStroke(
                keyCode: MacKeyCode.leftShift,
                phase: .flagsChanged,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.leftArrow,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.leftArrow,
                phase: .up,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.rightArrow,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.rightArrow,
                phase: .up,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.upArrow,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.upArrow,
                phase: .up,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.downArrow,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.downArrow,
                phase: .up,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.leftShift,
                phase: .flagsChanged
            ),
        ]

        for stroke in strokes {
            XCTAssertTrue(controller.passesThroughBeforeContext(stroke))
        }
        XCTAssertEqual(contextQueryCount, 0)
    }

    func testTypingFastPathNeverQueriesAccessibilityContext() throws {
        var contextQueryCount = 0
        let controller = CGEventTapController(
            contextProvider: {
                contextQueryCount += 1
                return MappingContext(isTextInput: true)
            }
        )
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))

        for keyCode in UnmappedTypingFastPath.letterKeyCodes.sorted() {
            for phase in [KeyPhase.down, .up] {
                for flags: CGEventFlags in [[], [.maskShift], [.maskAlphaShift]] {
                    let event = try XCTUnwrap(
                        CGEvent(
                            keyboardEventSource: source,
                            virtualKey: CGKeyCode(keyCode),
                            keyDown: phase == .down
                        )
                    )
                    event.flags = flags
                    let stroke = try XCTUnwrap(
                        CGEventTapController.keyboardStroke(
                            from: event,
                            type: phase == .down ? .keyDown : .keyUp
                        )
                    )
                    XCTAssertTrue(
                        controller.passesThroughBeforeContext(
                            stroke,
                            originalKeyCode: keyCode
                        )
                    )
                }
                // Positive control: any other modifier still reaches the
                // context-aware policy.
                for modifiers: Set<KeyModifier> in [
                    [.control], [.control, .shift], [.option],
                    [.option, .shift], [.command], [.function],
                ] {
                    XCTAssertFalse(
                        controller.passesThroughBeforeContext(
                            KeyboardStroke(
                                keyCode: keyCode,
                                phase: phase,
                                modifiers: modifiers
                            ),
                            originalKeyCode: keyCode
                        )
                    )
                }
            }
        }
        XCTAssertEqual(contextQueryCount, 0)
    }

    func testOnlyCompletedCommandTapQueriesContextOnModifierFastPath() {
        var contextQueryCount = 0
        let controller = CGEventTapController(
            contextProvider: {
                contextQueryCount += 1
                return MappingContext(isSecureInput: true)
            }
        )

        XCTAssertTrue(
            controller.passesThroughBeforeContext(
                KeyboardStroke(
                    keyCode: MacKeyCode.leftCommand,
                    phase: .flagsChanged,
                    modifiers: [.command]
                )
            )
        )
        XCTAssertEqual(contextQueryCount, 0)

        XCTAssertTrue(
            controller.passesThroughBeforeContext(
                KeyboardStroke(
                    keyCode: MacKeyCode.leftCommand,
                    phase: .flagsChanged
                )
            )
        )
        XCTAssertEqual(contextQueryCount, 1)
    }

    func testCGEventNavigationShapeNormalizationAndFastPathBoundaries() {
        let source = CGEventSource(stateID: .privateState)!
        let controller = CGEventTapController(
            contextProvider: {
                XCTFail("Context-free classification must not query AX")
                return MappingContext()
            }
        )

        for keyCode in [
            MacKeyCode.leftArrow,
            MacKeyCode.rightArrow,
            MacKeyCode.downArrow,
            MacKeyCode.upArrow,
        ] {
            let event = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(keyCode),
                keyDown: true
            )!
            event.flags = [
                .maskNumericPad,
                .maskSecondaryFn,
                .maskShift,
            ]
            let stroke = CGEventTapController.keyboardStroke(
                from: event,
                type: .keyDown
            )

            XCTAssertEqual(
                stroke,
                KeyboardStroke(
                    keyCode: keyCode,
                    modifiers: [.shift]
                )
            )
            XCTAssertTrue(
                stroke.map(controller.passesThroughBeforeContext) == true
            )

            for modifiers: Set<KeyModifier> in [
                [.control, .shift],
                [.command, .shift],
            ] {
                XCTAssertFalse(
                    controller.passesThroughBeforeContext(
                        KeyboardStroke(
                            keyCode: keyCode,
                            modifiers: modifiers
                        )
                    )
                )
            }
        }

        for keyCode in [MacKeyCode.home, MacKeyCode.end] {
            let event = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(keyCode),
                keyDown: true
            )!
            event.flags = [
                .maskNumericPad,
                .maskSecondaryFn,
                .maskShift,
            ]
            let stroke = CGEventTapController.keyboardStroke(
                from: event,
                type: .keyDown
            )
            XCTAssertEqual(
                stroke,
                KeyboardStroke(
                    keyCode: keyCode,
                    modifiers: [.shift]
                )
            )
            XCTAssertFalse(
                stroke.map(controller.passesThroughBeforeContext) == true
            )
        }

        let functionEvent = CGEvent(
            keyboardEventSource: source,
            virtualKey: CGKeyCode(MacKeyCode.f5),
            keyDown: true
        )!
        functionEvent.flags = [.maskSecondaryFn, .maskShift]
        XCTAssertEqual(
            CGEventTapController.keyboardStroke(
                from: functionEvent,
                type: .keyDown
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.f5,
                modifiers: [.function, .shift]
            )
        )
    }

    func testNativeShiftSelectionRemovesOnlySecondaryFnShapeFlag() {
        let source = CGEventSource(stateID: .privateState)!

        for keyCode in [
            MacKeyCode.leftArrow,
            MacKeyCode.rightArrow,
            MacKeyCode.downArrow,
            MacKeyCode.upArrow,
        ] {
            for phase in [KeyPhase.down, .up] {
                let event = CGEvent(
                    keyboardEventSource: source,
                    virtualKey: CGKeyCode(keyCode),
                    keyDown: phase == .down
                )!
                event.flags = [
                    .maskAlphaShift,
                    .maskNonCoalesced,
                    .maskNumericPad,
                    .maskSecondaryFn,
                    .maskShift,
                ]
                let originalStateID = event.getIntegerValueField(
                    .eventSourceStateID
                )
                let stroke = KeyboardStroke(
                    keyCode: keyCode,
                    phase: phase,
                    modifiers: [.shift]
                )

                XCTAssertTrue(
                    CGEventTapController.normalizeNativeShiftSelectionEvent(
                        event,
                        stroke: stroke
                    )
                )
                XCTAssertFalse(event.flags.contains(.maskSecondaryFn))
                XCTAssertTrue(event.flags.contains(.maskShift))
                XCTAssertTrue(event.flags.contains(.maskNumericPad))
                XCTAssertTrue(event.flags.contains(.maskAlphaShift))
                XCTAssertTrue(event.flags.contains(.maskNonCoalesced))
                XCTAssertEqual(
                    event.getIntegerValueField(.eventSourceStateID),
                    originalStateID
                )
            }
        }
    }

    func testRightShiftSelectionSequenceUsesTheSameNativeFastPath() throws {
        var contextQueryCount = 0
        let controller = CGEventTapController(
            contextProvider: {
                contextQueryCount += 1
                return MappingContext(isTextInput: true)
            }
        )
        let source = CGEventSource(stateID: .privateState)!

        XCTAssertTrue(
            controller.passesThroughBeforeContext(
                KeyboardStroke(
                    keyCode: MacKeyCode.rightShift,
                    phase: .flagsChanged,
                    modifiers: [.shift]
                )
            )
        )

        for keyCode in [MacKeyCode.leftArrow, MacKeyCode.rightArrow] {
            for phase in [KeyPhase.down, .up] {
                let event = CGEvent(
                    keyboardEventSource: source,
                    virtualKey: CGKeyCode(keyCode),
                    keyDown: phase == .down
                )!
                event.flags = [
                    .maskNumericPad,
                    .maskSecondaryFn,
                    .maskShift,
                ]
                let stroke = try XCTUnwrap(
                    CGEventTapController.keyboardStroke(
                        from: event,
                        type: phase == .down ? .keyDown : .keyUp
                    )
                )

                XCTAssertEqual(stroke.modifiers, [.shift])
                XCTAssertTrue(controller.passesThroughBeforeContext(stroke))
                XCTAssertTrue(
                    CGEventTapController.normalizeNativeShiftSelectionEvent(
                        event,
                        stroke: stroke
                    )
                )
                XCTAssertTrue(event.flags.contains(.maskShift))
                XCTAssertFalse(event.flags.contains(.maskSecondaryFn))
            }
        }

        XCTAssertTrue(
            controller.passesThroughBeforeContext(
                KeyboardStroke(
                    keyCode: MacKeyCode.rightShift,
                    phase: .flagsChanged
                )
            )
        )
        XCTAssertEqual(contextQueryCount, 0)
    }

    func testNativeShiftSelectionDoesNotNormalizeOtherShortcuts() {
        let source = CGEventSource(stateID: .privateState)!
        let cases = [
            KeyboardStroke(
                keyCode: MacKeyCode.rightArrow,
                modifiers: [.control, .shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.rightArrow,
                modifiers: [.command, .shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.home,
                modifiers: [.shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.rightShift,
                phase: .flagsChanged,
                modifiers: [.shift]
            ),
        ]

        for stroke in cases {
            let event = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(stroke.keyCode),
                keyDown: stroke.phase != .up
            )!
            event.flags = [.maskSecondaryFn, .maskShift]

            XCTAssertFalse(
                CGEventTapController.normalizeNativeShiftSelectionEvent(
                    event,
                    stroke: stroke
                )
            )
            XCTAssertTrue(event.flags.contains(.maskSecondaryFn))
        }
    }

    func testOneToOneRewriteKeepsSourceAndExactSelectionModifiers() {
        let source = CGEventSource(stateID: .privateState)!
        let event = CGEvent(
            keyboardEventSource: source,
            virtualKey: CGKeyCode(MacKeyCode.leftArrow),
            keyDown: true
        )!
        event.flags = [
            .maskAlphaShift,
            .maskControl,
            .maskNumericPad,
            .maskSecondaryFn,
            .maskShift,
        ]
        let sourceStateID = event.getIntegerValueField(.eventSourceStateID)
        XCTAssertEqual(
            CGEventTapController.keyboardStroke(
                from: event,
                type: .keyDown
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.leftArrow,
                modifiers: [.control, .shift]
            ),
            "SecondaryFn and NumericPad describe the navigation key shape, "
                + "not extra shortcut modifiers"
        )
        let decision = KeyboardMappingEngine().evaluate(
            KeyboardStroke(
                keyCode: MacKeyCode.leftArrow,
                modifiers: [.control, .shift]
            ),
            context: MappingContext(isTextInput: true)
        )
        guard case let .replace(replacements) = decision.action,
              let replacement = replacements.first else {
            return XCTFail("Expected Ctrl+Shift+Left to be replaced")
        }

        XCTAssertTrue(
            CGEventTapController.rewrite(
                event,
                ofType: .keyDown,
                with: replacement
            )
        )
        XCTAssertEqual(
            CGEventTapController.keyboardStroke(
                from: event,
                type: .keyDown
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.leftArrow,
                modifiers: [.option, .shift]
            )
        )
        XCTAssertTrue(event.flags.contains(.maskAlphaShift))
        XCTAssertTrue(event.flags.contains(.maskNumericPad))
        XCTAssertTrue(event.flags.contains(.maskSecondaryFn))
        XCTAssertFalse(event.flags.contains(.maskControl))
        XCTAssertFalse(event.flags.contains(.maskCommand))
        XCTAssertEqual(
            event.getIntegerValueField(.eventSourceStateID),
            sourceStateID
        )
        XCTAssertEqual(
            event.getIntegerValueField(.eventSourceUserData),
            CGEventTapController.syntheticEventMarker
        )

        let differentKey = KeyboardStroke(
            keyCode: MacKeyCode.home,
            modifiers: [.command]
        )
        XCTAssertFalse(
            CGEventTapController.rewrite(
                event,
                ofType: .keyDown,
                with: differentKey
            )
        )
        XCTAssertEqual(
            event.getIntegerValueField(.keyboardEventKeycode),
            Int64(MacKeyCode.leftArrow)
        )
    }

    func testSyntheticBatchUsesOriginalSourceAndFailsAtomically() {
        let originalSource = CGEventSource(stateID: .privateState)!
        let original = CGEvent(
            keyboardEventSource: originalSource,
            virtualKey: CGKeyCode(MacKeyCode.c),
            keyDown: true
        )!
        original.flags = [.maskAlphaShift, .maskControl]
        original.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        let factory = SyntheticKeyboardEventFactory()
        let strokes = [
            KeyboardStroke(
                keyCode: MacKeyCode.c,
                modifiers: [.command, .shift]
            ),
            KeyboardStroke(
                keyCode: MacKeyCode.c,
                phase: .up,
                modifiers: [.command, .shift]
            ),
        ]

        let events = factory.events(
            for: strokes,
            preservingAutoRepeatFrom: original
        )
        XCTAssertEqual(events?.count, 2)
        let originalSourceStateID = original.getIntegerValueField(
            .eventSourceStateID
        )
        for (event, phase) in zip(events ?? [], [KeyPhase.down, .up]) {
            XCTAssertEqual(
                event.getIntegerValueField(.eventSourceStateID),
                originalSourceStateID
            )
            XCTAssertEqual(
                CGEventTapController.keyboardStroke(
                    from: event,
                    type: phase == .down ? .keyDown : .keyUp
                ),
                KeyboardStroke(
                    keyCode: MacKeyCode.c,
                    phase: phase,
                    modifiers: [.command, .shift]
                )
            )
            XCTAssertTrue(event.flags.contains(.maskAlphaShift))
            XCTAssertFalse(event.flags.contains(.maskControl))
            XCTAssertEqual(
                event.getIntegerValueField(.keyboardEventAutorepeat),
                1
            )
        }

        let unavailableFactory = SyntheticKeyboardEventFactory(
            sourceProvider: { _ in nil }
        )
        XCTAssertNil(
            unavailableFactory.events(
                for: strokes,
                preservingAutoRepeatFrom: original
            )
        )
    }

    func testChangedKeySyntheticEventUsesTargetShapeAndAmbientCapsLock() {
        let source = CGEventSource(stateID: .privateState)!
        let original = CGEvent(
            keyboardEventSource: source,
            virtualKey: CGKeyCode(MacKeyCode.home),
            keyDown: true
        )!
        original.flags = [
            .maskAlphaShift,
            .maskControl,
            .maskSecondaryFn,
            .maskShift,
        ]
        let replacement = KeyboardStroke(
            keyCode: MacKeyCode.leftArrow,
            modifiers: [.command]
        )

        let event = SyntheticKeyboardEventFactory().events(
            for: [replacement],
            preservingAutoRepeatFrom: original
        )?.first

        XCTAssertEqual(
            event.flatMap {
                CGEventTapController.keyboardStroke(
                    from: $0,
                    type: .keyDown
                )
            },
            replacement
        )
        XCTAssertTrue(event?.flags.contains(.maskAlphaShift) == true)
        XCTAssertTrue(event?.flags.contains(.maskNumericPad) == true)
        XCTAssertTrue(event?.flags.contains(.maskSecondaryFn) == true)
        XCTAssertFalse(event?.flags.contains(.maskControl) == true)
        XCTAssertFalse(event?.flags.contains(.maskShift) == true)
    }

    func testReplacementTransactionUsesCommittedKeyUpMapping() {
        var transactions = KeyboardReplacementTransactionStore()
        let physicalKey = PhysicalKeyboardKey.keyCode(MacKeyCode.leftArrow)
        transactions.commit(
            physicalKey: physicalKey,
            phase: .down,
            replacements: [
                KeyboardStroke(
                    keyCode: MacKeyCode.leftArrow,
                    modifiers: [.option, .shift]
                ),
            ]
        )

        XCTAssertEqual(
            transactions.autoRepeatReplacements(for: physicalKey),
            [
                KeyboardStroke(
                    keyCode: MacKeyCode.leftArrow,
                    modifiers: [.option, .shift]
                ),
            ]
        )
        XCTAssertEqual(
            transactions.keyUpReplacements(for: physicalKey),
            [
                KeyboardStroke(
                    keyCode: MacKeyCode.leftArrow,
                    phase: .up,
                    modifiers: [.option, .shift]
                ),
            ]
        )
        XCTAssertNotNil(
            transactions.keyUpReplacements(for: physicalKey)
        )
        transactions.complete(physicalKey: physicalKey)
        XCTAssertNil(
            transactions.keyUpReplacements(for: physicalKey)
        )
    }

    func testChangedKeyHomeTransactionKeepsDownRepeatAndUpMapping() {
        var transactions = KeyboardReplacementTransactionStore()
        let physicalKey = PhysicalKeyboardKey.keyCode(MacKeyCode.home)
        let replacementDown = KeyboardStroke(
            keyCode: MacKeyCode.leftArrow,
            modifiers: [.command]
        )
        transactions.commit(
            physicalKey: physicalKey,
            phase: .down,
            replacements: [replacementDown]
        )

        XCTAssertEqual(
            transactions.autoRepeatReplacements(for: physicalKey),
            [replacementDown]
        )
        XCTAssertEqual(
            transactions.keyUpReplacements(for: physicalKey),
            [
                KeyboardStroke(
                    keyCode: MacKeyCode.leftArrow,
                    phase: .up,
                    modifiers: [.command]
                ),
            ]
        )
        transactions.complete(physicalKey: physicalKey)
        XCTAssertNil(transactions.keyUpReplacements(for: physicalKey))
    }

    func testReplacementTransactionsReleaseTargetsBeforeStop() {
        var transactions = KeyboardReplacementTransactionStore()
        let physicalKey = PhysicalKeyboardKey.keyCode(MacKeyCode.home)
        transactions.commit(
            physicalKey: physicalKey,
            phase: .down,
            replacements: [
                KeyboardStroke(
                    keyCode: MacKeyCode.leftArrow,
                    modifiers: [.command]
                ),
            ]
        )

        let releases = transactions.releaseAll()

        XCTAssertEqual(
            releases,
            [
                KeyboardStroke(
                    keyCode: MacKeyCode.leftArrow,
                    phase: .up,
                    modifiers: [.command]
                ),
            ]
        )
        XCTAssertNil(
            transactions.autoRepeatReplacements(for: physicalKey)
        )
        XCTAssertNil(
            transactions.keyUpReplacements(for: physicalKey)
        )

        let events = CGEventTapController.emergencyReleaseEvents(
            for: releases, physicalFlags: CGEventFlags(rawValue: 0x42000)
        )
        XCTAssertEqual(events?.count, 1)
        guard let event = events?.first else {
            return XCTFail("Expected a complete emergency release batch")
        }
        XCTAssertEqual(
            CGEventTapController.keyboardStroke(
                from: event,
                type: .keyUp
            ),
            KeyboardStroke(keyCode: MacKeyCode.leftArrow, phase: .up, modifiers: [.control])
        )
        XCTAssertEqual(event.flags.rawValue & 0x207f, 0x2000)
        XCTAssertEqual(
            event.getIntegerValueField(.eventSourceStateID),
            Int64(CGEventSourceStateID.combinedSessionState.rawValue)
        )
        XCTAssertEqual(
            event.getIntegerValueField(.eventSourceUserData),
            CGEventTapController.syntheticEventMarker
        )
    }

    func testEmergencyReleaseCompletesOnlyAfterAFullBatchPublishes() {
        var transactions = KeyboardReplacementTransactionStore()
        let physicalKey = PhysicalKeyboardKey.keyCode(MacKeyCode.home)
        transactions.commit(
            physicalKey: physicalKey,
            phase: .down,
            replacements: [
                KeyboardStroke(
                    keyCode: MacKeyCode.leftArrow,
                    modifiers: [.command]
                ),
                KeyboardStroke(
                    keyCode: MacKeyCode.upArrow,
                    modifiers: [.command]
                ),
            ]
        )
        let releases = transactions.keyUpReplacements(for: physicalKey)!
        var published: [Int] = []

        XCTAssertFalse(
            KeyboardEmergencyRelease.perform(
                strokes: releases,
                makeEvents: { _ in [1] },
                publish: { published = $0 },
                complete: {
                    transactions.complete(physicalKey: physicalKey)
                }
            )
        )
        XCTAssertTrue(published.isEmpty)
        XCTAssertNotNil(transactions.keyUpReplacements(for: physicalKey))

        XCTAssertTrue(
            KeyboardEmergencyRelease.perform(
                strokes: releases,
                makeEvents: { _ in [1, 2] },
                publish: { published = $0 },
                complete: {
                    transactions.complete(physicalKey: physicalKey)
                }
            )
        )
        XCTAssertEqual(published, [1, 2])
        XCTAssertNil(transactions.keyUpReplacements(for: physicalKey))
    }

    func testComposedFlagsRetainIntentionalFunctionModifier() {
        let flags = CGEventTapController.composedFlags(
            targetShape: [],
            ambient: [],
            modifiers: [.function]
        )

        XCTAssertTrue(flags.contains(.maskSecondaryFn))
    }

    func testRealClaudeControlCFlagsLoseBothAggregateAndPhysicalControl() {
        for key in [MacKeyCode.a, MacKeyCode.c, MacKeyCode.v] {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState),
                                    virtualKey: key, keyDown: down)!
                // Exact input flags from the user's opt-in live Ctrl+C check.
                event.flags = CGEventFlags(rawValue: 262401)
                XCTAssertTrue(CGEventTapController.rewrite(event, ofType: down ? .keyDown : .keyUp,
                    with: .init(keyCode: key, phase: down ? .down : .up, modifiers: [.command])))
                XCTAssertEqual(event.flags.rawValue, 0x00100100)
                XCTAssertEqual(event.flags.rawValue & 0x00002001, 0)
                XCTAssertTrue(event.flags.contains(.maskCommand))
            }
        }
    }

    func testModifierCompositionDropsRemovedSidesAndKeepsRequestedSidesAndKeyShape() {
        let families: [(KeyModifier, UInt64)] = [(.control, 0x2001), (.shift, 0x6), (.command, 0x18), (.option, 0x60)]
        let sides = families.reduce(UInt64(0)) { $0 | $1.1 }
        let shape: CGEventFlags = [.maskAlphaShift, .maskNonCoalesced, .maskSecondaryFn, .maskNumericPad]
        for (modifier, retained) in families {
            let result = CGEventTapController.composedFlags(
                targetShape: CGEventFlags(rawValue: sides).union(shape), ambient: [], modifiers: [modifier])
            XCTAssertEqual(result.rawValue & sides, retained)
            XCTAssertEqual(result.intersection(shape), shape)
        }
    }

    #if DEBUG
    func testHomeEndDiagnosticsPersistOnlyKeyCodeAndRuleIdentifier() {
        let suiteName = "app.windsify.tests.keyboard-focus-diagnostics."
            + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: KeyboardFocusDiagnostics.enabledDefaultsKey)
        defaults.set(
            [
                "frontmostBundleIdentifier": "com.example.private",
                "focusedProcessIdentifier": 123,
                "ancestry": [["role": "AXTextField"]],
            ],
            forKey: KeyboardFocusDiagnostics.snapshotDefaultsKey
        )

        KeyboardFocusDiagnostics.recordIfEnabled(
            stroke: KeyboardStroke(
                keyCode: MacKeyCode.home,
                modifiers: [.control, .shift]
            ),
            decision: RuleDecision(
                ruleID: "editing.control-home",
                action: .suppress
            ),
            defaults: defaults
        )

        let snapshot = defaults.dictionary(
            forKey: KeyboardFocusDiagnostics.snapshotDefaultsKey
        )
        XCTAssertEqual(
            Set(snapshot?.keys.map { $0 } ?? []),
            Set(["keyCode", "ruleID"])
        )
        XCTAssertEqual(snapshot?["keyCode"] as? Int, Int(MacKeyCode.home))
        XCTAssertEqual(
            snapshot?["ruleID"] as? String,
            "editing.control-home"
        )
    }

    func testHomeEndDiagnosticsRequireExplicitOptInAndRelevantKey() {
        let suiteName = "app.windsify.tests.keyboard-focus-diagnostics."
            + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let decision = RuleDecision(
            ruleID: "editing.home",
            action: .suppress
        )

        KeyboardFocusDiagnostics.recordIfEnabled(
            stroke: KeyboardStroke(keyCode: MacKeyCode.home),
            decision: decision,
            defaults: defaults
        )
        XCTAssertNil(
            defaults.object(
                forKey: KeyboardFocusDiagnostics.snapshotDefaultsKey
            )
        )

        defaults.set(true, forKey: KeyboardFocusDiagnostics.enabledDefaultsKey)
        KeyboardFocusDiagnostics.recordIfEnabled(
            stroke: KeyboardStroke(keyCode: MacKeyCode.a),
            decision: decision,
            defaults: defaults
        )
        XCTAssertNil(
            defaults.object(
                forKey: KeyboardFocusDiagnostics.snapshotDefaultsKey
            )
        )
    }
    #endif

    func testFocusResolverUsesKeyboardFocusApplicationForSystemPanel() {
        let focusedElements = [
            "open-save-panel-service": "new-folder-name-field",
            "frontmost-app": "background-control",
        ]

        let resolution = AccessibilityFocusResolver.resolve(
            systemWideElement: "system-wide",
            focusedElement: { focusedElements[$0] },
            focusedApplication: { element in
                element == "system-wide"
                    ? "open-save-panel-service"
                    : nil
            },
            frontmostApplication: { "frontmost-app" }
        )

        XCTAssertEqual(resolution?.element, "new-folder-name-field")
        XCTAssertEqual(resolution?.source, .keyboardFocusApplication)
    }

    func testFocusResolverFallsBackToSystemThenFrontmostElement() {
        XCTAssertEqual(
            AccessibilityFocusResolver.resolve(
                systemWideElement: "system-wide",
                focusedElement: { element in
                    element == "system-wide" ? "direct-focus" : nil
                },
                focusedApplication: { _ in nil },
                frontmostApplication: { "frontmost-app" }
            )?.element,
            "direct-focus"
        )

        XCTAssertEqual(
            AccessibilityFocusResolver.resolve(
                systemWideElement: "system-wide",
                focusedElement: { element in
                    element == "frontmost-app" ? "fallback-focus" : nil
                },
                focusedApplication: { _ in nil },
                frontmostApplication: { "frontmost-app" }
            )?.element,
            "fallback-focus"
        )
    }

    func testFocusResolverReturnsEveryAvailableCandidateInPriorityOrder() {
        let focusedElements = [
            "keyboard-app": "generic-web-area",
            "system-wide": "reddit-comment-editor",
            "frontmost-app": "frontmost-web-area",
        ]

        let resolutions = AccessibilityFocusResolver.resolutions(
            systemWideElement: "system-wide",
            focusedElement: { focusedElements[$0] },
            focusedApplication: { _ in "keyboard-app" },
            frontmostApplication: { "frontmost-app" }
        )

        XCTAssertEqual(
            resolutions.map(\.element),
            [
                "generic-web-area",
                "reddit-comment-editor",
                "frontmost-web-area",
            ]
        )
        XCTAssertEqual(
            resolutions.map(\.source),
            [
                .keyboardFocusApplication,
                .systemWide,
                .frontmostApplication,
            ]
        )
    }

    func testTextInputFocusResolverFindsEditableAncestor() {
        let parents = [
            "internal-field-child": "text-field",
            "text-field": "dialog",
        ]

        XCTAssertTrue(
            AccessibilityTextInputFocusResolver.isTextInput(
                startingAt: "internal-field-child",
                classifiesAsTextInput: { $0 == "text-field" },
                parent: { parents[$0] }
            )
        )
        XCTAssertFalse(
            AccessibilityTextInputFocusResolver.isTextInput(
                startingAt: "button-child",
                classifiesAsTextInput: { $0 == "text-field" },
                parent: { parents[$0] }
            )
        )
    }

    func testTextInputCandidateResolverUsesPreciseSystemWideEditor() {
        let parents = [
            "reddit-editor-child": "reddit-editor",
            "reddit-editor": "web-area",
        ]

        XCTAssertTrue(
            AccessibilityTextInputCandidateResolver.isTextInput(
                candidates: ["generic-web-area", "reddit-editor-child"],
                classifiesAsTextInput: { $0 == "reddit-editor" },
                parent: { parents[$0] }
            )
        )
        XCTAssertFalse(
            AccessibilityTextInputCandidateResolver.isTextInput(
                candidates: ["generic-web-area", "page-container"],
                classifiesAsTextInput: { $0 == "reddit-editor" },
                parent: { parents[$0] }
            )
        )
    }

    func testTextCaretResolverUsesCharacterCountWithoutTextContent() {
        XCTAssertEqual(
            AccessibilityTextCaretResolver.location(
                forRuleID: "editing.home",
                characterCount: 18
            ),
            0
        )
        XCTAssertEqual(
            AccessibilityTextCaretResolver.location(
                forRuleID: "editing.end",
                characterCount: 18
            ),
            18
        )
        XCTAssertEqual(
            AccessibilityTextCaretResolver.location(
                forRuleID: "editing.control-end",
                characterCount: 18
            ),
            18
        )
        XCTAssertNil(
            AccessibilityTextCaretResolver.location(
                forRuleID: "editing.shift-end",
                characterCount: 18
            )
        )
        XCTAssertNil(
            AccessibilityTextCaretResolver.location(
                forRuleID: "editing.end",
                characterCount: -1
            )
        )
    }

    func testTextInputClassifierRecognizesNativeAndWebEditors() {
        XCTAssertTrue(
            TextInputAccessibilityClassifier.isTextInput(
                role: "AXTextArea",
                subrole: nil,
                isEditable: false,
                valueIsSettable: false,
                selectedTextRangeIsSettable: false
            )
        )
        XCTAssertTrue(
            TextInputAccessibilityClassifier.isTextInput(
                role: "AXGroup",
                subrole: nil,
                isEditable: true,
                valueIsSettable: false,
                selectedTextRangeIsSettable: false
            )
        )
        XCTAssertTrue(
            TextInputAccessibilityClassifier.isTextInput(
                role: "AXWebArea",
                subrole: nil,
                isEditable: false,
                valueIsSettable: true,
                selectedTextRangeIsSettable: false
            )
        )
        XCTAssertTrue(
            TextInputAccessibilityClassifier.isTextInput(
                role: "AXGroup",
                subrole: nil,
                isEditable: false,
                valueIsSettable: false,
                selectedTextRangeIsSettable: true
            )
        )
    }

    func testTextInputClassifierRejectsNonTextControls() {
        XCTAssertFalse(
            TextInputAccessibilityClassifier.isTextInput(
                role: "AXSlider",
                subrole: nil,
                isEditable: false,
                valueIsSettable: true,
                selectedTextRangeIsSettable: false
            )
        )
        XCTAssertFalse(
            TextInputAccessibilityClassifier.isTextInput(
                role: "AXButton",
                subrole: nil,
                isEditable: false,
                valueIsSettable: false,
                selectedTextRangeIsSettable: false
            )
        )
    }

    func testWindowsKeyTapOpensOnlyForModifierOnlyTap() {
        var tracker = WindowsKeyTapTracker()
        XCTAssertFalse(
            tracker.observe(
                KeyboardStroke(
                    keyCode: MacKeyCode.leftCommand,
                    phase: .flagsChanged,
                    modifiers: [.command]
                )
            )
        )
        XCTAssertTrue(
            tracker.observe(
                KeyboardStroke(
                    keyCode: MacKeyCode.leftCommand,
                    phase: .flagsChanged
                )
            )
        )

        XCTAssertFalse(
            tracker.observe(
                KeyboardStroke(
                    keyCode: MacKeyCode.leftCommand,
                    phase: .flagsChanged,
                    modifiers: [.command]
                )
            )
        )
        XCTAssertFalse(
            tracker.observe(
                KeyboardStroke(
                    keyCode: MacKeyCode.e,
                    modifiers: [.command]
                )
            )
        )
        XCTAssertFalse(
            tracker.observe(
                KeyboardStroke(
                    keyCode: MacKeyCode.leftCommand,
                    phase: .flagsChanged
                )
            )
        )
    }

    func testSystemDefinedMediaKeysDecodeToFunctionKeys() {
        let cases: [(Int, UInt16)] = [
            (Int(NX_KEYTYPE_BRIGHTNESS_DOWN), MacKeyCode.f1),
            (Int(NX_KEYTYPE_BRIGHTNESS_UP), MacKeyCode.f2),
            (32, MacKeyCode.f3),
            (Int(NX_KEYTYPE_LAUNCH_PANEL), MacKeyCode.f4),
            (33, MacKeyCode.f4),
            (Int(NX_KEYTYPE_ILLUMINATION_DOWN), MacKeyCode.f5),
            (Int(NX_KEYTYPE_ILLUMINATION_UP), MacKeyCode.f6),
            (Int(NX_KEYTYPE_PREVIOUS), MacKeyCode.f7),
            (Int(NX_KEYTYPE_REWIND), MacKeyCode.f7),
            (Int(NX_KEYTYPE_PLAY), MacKeyCode.f8),
            (Int(NX_KEYTYPE_NEXT), MacKeyCode.f9),
            (Int(NX_KEYTYPE_FAST), MacKeyCode.f9),
            (Int(NX_KEYTYPE_MUTE), MacKeyCode.f10),
            (Int(NX_KEYTYPE_SOUND_DOWN), MacKeyCode.f11),
            (Int(NX_KEYTYPE_SOUND_UP), MacKeyCode.f12),
        ]

        for (auxiliaryKeyType, keyCode) in cases {
            let downData = (auxiliaryKeyType << 16) | (0xA << 8)
            XCTAssertEqual(
                SystemDefinedKeyDecoder.decode(
                    data1: downData,
                    modifiers: [.option]
                )?.stroke,
                KeyboardStroke(
                    keyCode: keyCode,
                    modifiers: [.option]
                )
            )

            let upData = (auxiliaryKeyType << 16) | (0xB << 8)
            XCTAssertEqual(
                SystemDefinedKeyDecoder.decode(
                    data1: upData,
                    modifiers: []
                )?.stroke,
                KeyboardStroke(
                    keyCode: keyCode,
                    phase: .up
                )
            )
        }
    }

    func testUnknownSystemDefinedKeyFailsOpen() {
        XCTAssertNil(
            SystemDefinedKeyDecoder.decode(
                data1: (999 << 16) | (0xA << 8),
                modifiers: []
            )
        )
    }

    func testAllStandardFunctionKeysPreserveDownUpAndFnLayer() throws {
        let keys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for key in keys {
            for fn in [false, true] {
                for down in [false, true] {
                    let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down))
                    event.flags = fn ? [.maskAlternate, .maskSecondaryFn] : [.maskAlternate]
                    let stroke = CGEventTapController.keyboardStroke(from: event, type: down ? .keyDown : .keyUp)
                    XCTAssertEqual(stroke, KeyboardStroke(keyCode: key, phase: down ? .down : .up,
                                                         modifiers: fn ? [.option, .function] : [.option]))
                }
            }
        }
    }

    func testAppleActionKeysDecodeWithoutChangingOriginalEvents() throws {
        for (raw, expected): (UInt16, UInt16) in [(0xA0, 99), (0xB0, 96), (0xB1, 118), (0xB2, 97)] {
            for down in [false, true] {
                let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: raw, keyDown: down))
                event.flags = [.maskAlternate, .maskSecondaryFn, .maskNonCoalesced]
                let stroke = CGEventTapController.keyboardStroke(from: event, type: down ? .keyDown : .keyUp)
                XCTAssertEqual(stroke, KeyboardStroke(keyCode: expected, phase: down ? .down : .up, modifiers: [.option]))
                XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(raw))
                XCTAssertTrue(event.flags.contains(.maskSecondaryFn))
            }
        }
    }

    func testSpotlightOptionShortcutUsesCloseRuleAndNativeGuards() throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0xB1, keyDown: true))
        event.flags = [.maskAlternate, .maskSecondaryFn]
        let stroke = try XCTUnwrap(CGEventTapController.keyboardStroke(from: event, type: .keyDown))
        let engine = KeyboardMappingEngine()
        XCTAssertEqual(engine.evaluate(stroke).action, .replace([KeyboardStroke(keyCode: MacKeyCode.w, modifiers: [.command])]))
        XCTAssertEqual(engine.evaluate(stroke, context: MappingContext(bundleIdentifier: "com.apple.Safari")).action,
                       .replace([KeyboardStroke(keyCode: MacKeyCode.w, modifiers: [.command, .shift])]))
        XCTAssertEqual(engine.evaluate(stroke, context: MappingContext(isSecureInput: true)).action, .passThrough)
        XCTAssertEqual(engine.evaluate(stroke, context: MappingContext(bundleIdentifier: "com.microsoft.windowsapp")).action, .passThrough)
    }

    func testBareAppleActionKeysKeepNativeFunctions() throws {
        for raw: UInt16 in [0xA0, 0xB0, 0xB1, 0xB2] {
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: raw, keyDown: true))
            event.flags = [.maskSecondaryFn]
            let stroke = try XCTUnwrap(CGEventTapController.keyboardStroke(from: event, type: .keyDown))
            XCTAssertEqual(KeyboardMappingEngine().evaluate(stroke).action, .passThrough)
            XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(raw))
        }
    }

    func testFunctionRowMetadataAcceptsDriverPackingAndExcludesOtherKeys() {
        XCTAssertEqual(FunctionRowMetadata.sanitizedSummary("0x0007003d,0x000c0221,0x0007003e,0x000c00cf"),
                       "F4=HID 0x000C:0x0221, F5=HID 0x000C:0x00CF")
        XCTAssertEqual(FunctionRowMetadata.sanitizedSummary("0x70000003f,0x10000009b,0x700000004,0x700000005"),
                       "F6=HID 0x0001:0x009B")
        XCTAssertNil(FunctionRowMetadata.sanitizedSummary("0x00070004,0x00070005"))
        XCTAssertNil(FunctionRowMetadata.sanitizedSummary("0x0007003d,private document text"))
        XCTAssertNil(FunctionRowMetadata.sanitizedSummary("0x0007003d"))
        XCTAssertNil(FunctionRowMetadata.sanitizedSummary(String(repeating: "a", count: 9000)))
    }

    // Issue 21: dedicated Volume Up/Down and Mute keys (for example on a
    // Logitech K520) arrive as NX_SYSDEFINED auxiliary-key events. With no
    // Windsify rule for the resulting F-key chord, the tap must return the
    // original media event instead of replacing it with a plain F10-F12.
    // Fn plus a top-row key, or Apple's standard function-key setting,
    // delivers ordinary F1-F12 key codes, which must still reach the app.
    // Mapped chords from the media row must still translate.
    static func assertMediaRowBehavior(
        engine: any KeyboardMappingEvaluating,
        premium: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        var syntheticSourceRequests = 0
        var bundleIdentifier = "com.apple.TextEdit"
        let controller = CGEventTapController(
            engine: engine,
            contextProvider: { MappingContext(bundleIdentifier: bundleIdentifier) },
            syntheticEventFactory: SyntheticKeyboardEventFactory(sourceProvider: { _ in
                syntheticSourceRequests += 1
                return CGEventSource(stateID: .privateState)
            })
        )
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        let systemDefined = try XCTUnwrap(CGEventType(rawValue: 14))
        func media(_ keyType: Int32, _ state: Int, _ flags: NSEvent.ModifierFlags = []) throws -> CGEvent {
            try XCTUnwrap(NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: (Int(keyType) << 16) | (state << 8), data2: -1
            )?.cgEvent)
        }
        func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = []) throws -> CGEvent {
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState),
                                              virtualKey: code, keyDown: down))
            event.flags = flags
            return event
        }
        func passesOriginal(_ event: CGEvent, _ type: CGEventType) -> Bool {
            controller.handleEvent(proxy: proxy, type: type, event: event)?
                .takeUnretainedValue() === event
        }
        // A mapped chord: the original is consumed and one replacement is
        // built for each of key down and key up.
        func translates(_ keyType: Int32, _ flags: NSEvent.ModifierFlags, in app: String,
                        _ label: String) throws {
            bundleIdentifier = app
            defer { bundleIdentifier = "com.apple.TextEdit" }
            let before = syntheticSourceRequests
            for state in [0xA, 0xB] {
                XCTAssertNil(controller.handleEvent(proxy: proxy, type: systemDefined,
                                                    event: try media(keyType, state, flags)),
                             label, file: file, line: line)
            }
            XCTAssertEqual(syntheticSourceRequests - before, 2, label, file: file, line: line)
        }

        // Bug: Mute, Volume Down and Volume Up, with and without Fn.
        for keyType in [NX_KEYTYPE_MUTE, NX_KEYTYPE_SOUND_DOWN, NX_KEYTYPE_SOUND_UP] {
            for flags: NSEvent.ModifierFlags in [[], [.function]] {
                for state in [0xA, 0xB] {
                    XCTAssertTrue(passesOriginal(try media(keyType, state, flags), systemDefined),
                                  "NX key type \(keyType) state \(state) flags \(flags.rawValue)",
                                  file: file, line: line)
                }
            }
        }
        XCTAssertEqual(syntheticSourceRequests, 0, "no synthetic F-key replacement", file: file, line: line)

        // Controls that already work: an unknown auxiliary key and ordinary
        // kVK_VolumeUp/Down/Mute key codes.
        for state in [0xA, 0xB] {
            XCTAssertTrue(passesOriginal(try media(999, state), systemDefined), file: file, line: line)
        }
        for code: CGKeyCode in [72, 73, 74] {
            for down in [true, false] {
                XCTAssertTrue(passesOriginal(try key(code, down: down), down ? .keyDown : .keyUp),
                              "key code \(code)", file: file, line: line)
            }
        }

        // Fn plus a top-row key, or Apple's standard function-key setting,
        // sends standard F1-F12 key codes, usually with SecondaryFn. They
        // reach an ordinary app unchanged.
        let standardFunctionKeys: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for code in standardFunctionKeys {
            for flags: CGEventFlags in [[], [.maskSecondaryFn]] {
                for down in [true, false] {
                    XCTAssertTrue(passesOriginal(try key(code, down: down, flags: flags), down ? .keyDown : .keyUp),
                                  "F-key code \(code) flags \(flags.rawValue)", file: file, line: line)
                }
            }
        }
        XCTAssertEqual(syntheticSourceRequests, 0, file: file, line: line)

        // Only Alt+F4 and Ctrl+F4 on the media-mode F4 key translate, with
        // or without Fn.
        try translates(NX_KEYTYPE_LAUNCH_PANEL, [.option], in: "com.apple.TextEdit", "Alt+F4")
        try translates(NX_KEYTYPE_LAUNCH_PANEL, [.option, .function], in: "com.apple.TextEdit", "Fn+Alt+F4")
        try translates(NX_KEYTYPE_LAUNCH_PANEL, [.control], in: "com.apple.TextEdit", "Ctrl+F4")
        try translates(33, [.option], in: "com.google.Chrome", "browser Alt+F4 on Launchpad")

        // Every other media key stays native in both editions: Brightness Up
        // in Finder, keyboard-backlight Down in a browser, Ctrl+Volume Up.
        for (keyType, flags, app, label): (Int32, NSEvent.ModifierFlags, String, String) in [
            (NX_KEYTYPE_BRIGHTNESS_UP, [], "com.apple.finder", "Finder Brightness Up"),
            (NX_KEYTYPE_ILLUMINATION_DOWN, [], "com.google.Chrome", "browser backlight Down"),
            (32, [], "com.google.Chrome", "browser Mission Control"),
            (NX_KEYTYPE_SOUND_DOWN, [], "com.google.Chrome", "browser Volume Down"),
            (NX_KEYTYPE_SOUND_UP, [], "com.google.Chrome", "browser Volume Up"),
            (NX_KEYTYPE_SOUND_UP, [.control], "com.apple.TextEdit", "Ctrl+Volume Up"),
            (NX_KEYTYPE_MUTE, [.control], "com.google.Chrome", "Ctrl+Mute"),
            (NX_KEYTYPE_LAUNCH_PANEL, [.shift], "com.apple.TextEdit", "Shift+Launchpad"),
        ] as [(Int32, NSEvent.ModifierFlags, String, String)] {
            bundleIdentifier = app
            for state in [0xA, 0xB] {
                XCTAssertTrue(passesOriginal(try media(keyType, state, flags), systemDefined),
                              "\(label) state \(state)", file: file, line: line)
            }
        }
        bundleIdentifier = "com.apple.TextEdit"
        XCTAssertEqual(syntheticSourceRequests, 8, "only the four F4 close chords", file: file, line: line)

        // Real F-key events keep their Windsify meaning.
        func realKeyTranslates(_ code: CGKeyCode, _ flags: CGEventFlags, in app: String,
                               _ label: String) throws {
            bundleIdentifier = app
            defer { bundleIdentifier = "com.apple.TextEdit" }
            for down in [true, false] {
                // Translated: replaced (nil) or rewritten in place with the marker.
                let event = try key(code, down: down, flags: flags)
                let translated = withExtendedLifetime(event) {
                    controller.handleEvent(proxy: proxy, type: down ? .keyDown : .keyUp, event: event)
                        .map {
                            $0.takeUnretainedValue().getIntegerValueField(.eventSourceUserData)
                                == CGEventTapController.syntheticEventMarker
                        } ?? true
                }
                XCTAssertTrue(translated, label, file: file, line: line)
            }
        }
        try realKeyTranslates(111, .maskControl, in: "com.apple.TextEdit", "Ctrl+F12")
        try realKeyTranslates(118, .maskAlternate, in: "com.apple.TextEdit", "Alt+F4")
        if premium {
            try realKeyTranslates(120, [], in: "com.apple.finder", "Finder F2")
            try realKeyTranslates(96, .maskSecondaryFn, in: "com.google.Chrome", "browser Fn+F5")
        }
    }

    // A media press that went through natively must have its native release
    // go through too, even if Ctrl or Option was added before release; a
    // mapped press must get its mapped release after the modifier is let go.
    // Repeats follow their press, and secure input, excluded apps and remote
    // desktops keep every media event native.
    static func assertMediaKeyTransactions(
        engine: any KeyboardMappingEvaluating,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        var syntheticSourceRequests = 0
        var context = MappingContext(bundleIdentifier: "com.apple.TextEdit")
        let controller = CGEventTapController(
            engine: engine,
            contextProvider: { context },
            syntheticEventFactory: SyntheticKeyboardEventFactory(sourceProvider: { _ in
                syntheticSourceRequests += 1
                return CGEventSource(stateID: .privateState)
            })
        )
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        let systemDefined = try XCTUnwrap(CGEventType(rawValue: 14))
        func media(_ keyType: Int32, _ state: Int, _ flags: NSEvent.ModifierFlags = [],
                   repeat isRepeat: Bool = false) throws -> CGEvent {
            try XCTUnwrap(NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: (Int(keyType) << 16) | (state << 8) | (isRepeat ? 1 : 0), data2: -1
            )?.cgEvent)
        }
        func native(_ event: CGEvent, _ label: String) {
            let before = syntheticSourceRequests
            XCTAssertTrue(controller.handleEvent(proxy: proxy, type: systemDefined, event: event)?
                .takeUnretainedValue() === event, label, file: file, line: line)
            XCTAssertEqual(syntheticSourceRequests, before, label, file: file, line: line)
        }
        func mapped(_ event: CGEvent, _ label: String) {
            let before = syntheticSourceRequests
            XCTAssertNil(controller.handleEvent(proxy: proxy, type: systemDefined, event: event),
                         label, file: file, line: line)
            XCTAssertEqual(syntheticSourceRequests - before, 1, label, file: file, line: line)
        }

        // Native press, modifier added before release: the release stays native.
        for keyType in [NX_KEYTYPE_SOUND_UP, NX_KEYTYPE_BRIGHTNESS_UP] {
            for added: NSEvent.ModifierFlags in [[.control], [.option]] {
                let label = "NX \(keyType) + \(added.rawValue)"
                native(try media(keyType, 0xA), label + " down")
                native(try media(keyType, 0xA, added, repeat: true), label + " repeat")
                native(try media(keyType, 0xB, added), label + " up")
            }
        }

        // Mapped press, modifier released before the key: the release stays mapped.
        let mappedChords: [(Int32, NSEvent.ModifierFlags)] = [
            (NX_KEYTYPE_LAUNCH_PANEL, .option),  // Alt+F4
            (NX_KEYTYPE_LAUNCH_PANEL, .control), // Ctrl+F4
        ]
        for (keyType, modifier) in mappedChords {
            let label = "NX \(keyType) mapped with \(modifier.rawValue)"
            mapped(try media(keyType, 0xA, modifier), label + " down")
            mapped(try media(keyType, 0xA, modifier, repeat: true), label + " repeat")
            mapped(try media(keyType, 0xB), label + " up")
            // The next bare press is native again.
            native(try media(keyType, 0xA), label + " next down")
            native(try media(keyType, 0xB), label + " next up")
        }

        // Ctrl+Volume Up is not mapped: held, with Ctrl released or Option
        // added before release, press, repeat and release all stay native.
        for (keyType, pressed, released): (Int32, NSEvent.ModifierFlags, NSEvent.ModifierFlags) in [
            (NX_KEYTYPE_SOUND_UP, [.control], []),
            (NX_KEYTYPE_SOUND_UP, [.control], [.control, .option]),
            (NX_KEYTYPE_BRIGHTNESS_UP, [.control], []),
        ] as [(Int32, NSEvent.ModifierFlags, NSEvent.ModifierFlags)] {
            let label = "NX \(keyType) held with \(pressed.rawValue) released with \(released.rawValue)"
            native(try media(keyType, 0xA, pressed), label + " down")
            native(try media(keyType, 0xA, released, repeat: true), label + " repeat")
            native(try media(keyType, 0xB, released), label + " up")
        }

        // Guarded contexts keep mapped and unmapped media chords native.
        for (guarded, label) in [
            (MappingContext(bundleIdentifier: "com.apple.TextEdit", isSecureInput: true), "secure input"),
            (MappingContext(bundleIdentifier: "com.apple.TextEdit", keyboardMappingExcluded: true), "excluded app"),
            (MappingContext(bundleIdentifier: "com.microsoft.rdc.macos"), "remote desktop"),
        ] {
            context = guarded
            let chords: [(Int32, NSEvent.ModifierFlags)] = [
                (NX_KEYTYPE_SOUND_UP, []), (NX_KEYTYPE_MUTE, [.control]),
                (NX_KEYTYPE_LAUNCH_PANEL, [.option]),
            ]
            for (keyType, flags) in chords {
                native(try media(keyType, 0xA, flags), "\(label) NX \(keyType) down")
                native(try media(keyType, 0xA, flags, repeat: true), "\(label) NX \(keyType) repeat")
                native(try media(keyType, 0xB, flags), "\(label) NX \(keyType) up")
            }
        }
    }

    // A media key pressed while Win is held cancels the Win tap: releasing
    // Win must not open search. A bare Win tap is the positive control.
    func testMediaKeyWhileWinHeldDoesNotOpenSearch() throws {
        let searchOpened = expectation(description: "bare Win tap opens search")
        var opened: [String] = []
        let controller = CGEventTapController(
            engine: KeyboardMappingEngine(),
            contextProvider: { MappingContext(bundleIdentifier: "com.apple.TextEdit") },
            applicationOpener: {
                opened.append($0)
                if opened.count == 1 { searchOpened.fulfill() }
            }
        )
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        let systemDefined = try XCTUnwrap(CGEventType(rawValue: 14))
        func win(down: Bool) throws -> CGEvent {
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState),
                                              virtualKey: CGKeyCode(MacKeyCode.leftCommand), keyDown: down))
            event.type = .flagsChanged
            event.flags = down ? .maskCommand : []
            return event
        }
        func volumeUp(_ state: Int) throws -> CGEvent {
            try XCTUnwrap(NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: [.command],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: (Int(NX_KEYTYPE_SOUND_UP) << 16) | (state << 8), data2: -1
            )?.cgEvent)
        }
        func send(_ event: CGEvent, _ type: CGEventType) {
            withExtendedLifetime(event) {
                _ = controller.handleEvent(proxy: proxy, type: type, event: event)
            }
        }

        send(try win(down: true), .flagsChanged)
        send(try win(down: false), .flagsChanged)
        wait(for: [searchOpened], timeout: 5)
        XCTAssertEqual(opened, ["com.apple.Spotlight"], "bare Win tap opens search")

        send(try win(down: true), .flagsChanged)
        let down = try volumeUp(0xA)
        XCTAssertTrue(withExtendedLifetime(down) {
            controller.handleEvent(proxy: proxy, type: systemDefined, event: down)?.takeUnretainedValue() === down
        }, "Volume Up stays native while Win is held")
        send(try volumeUp(0xB), systemDefined)
        send(try win(down: false), .flagsChanged)
        // Any erroneous open was enqueued on main by the Win release above.
        let drained = expectation(description: "Win release callbacks finished")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
        XCTAssertEqual(opened, ["com.apple.Spotlight"], "Win+Volume Up does not open search")
    }

    func testMediaKeyTransactionsInFreePolicy() throws {
        try Self.assertMediaKeyTransactions(engine: KeyboardMappingEngine())
    }

    func testMediaAndFunctionKeyTransactionsStayIndependent() throws {
        let controller = CGEventTapController(
            engine: KeyboardMappingEngine(),
            contextProvider: { MappingContext(bundleIdentifier: "com.apple.TextEdit") }
        )
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        let systemDefined = try XCTUnwrap(CGEventType(rawValue: 14))

        func sendFunctionKey(down: Bool) throws {
            let event = try XCTUnwrap(CGEvent(
                keyboardEventSource: CGEventSource(stateID: .privateState),
                virtualKey: MacKeyCode.f4, keyDown: down
            ))
            event.flags = down ? .maskControl : []
            let type: CGEventType = down ? .keyDown : .keyUp
            let result = controller.handleEvent(proxy: proxy, type: type, event: event)?
                .takeUnretainedValue()
            // Ctrl+F4 maps to Cmd+W. Its release must follow the held
            // replacement even though Control has already been released.
            XCTAssertNil(result, down ? "F4 down uses replacement" : "F4 up uses replacement")
        }

        func sendMediaKey(state: Int) throws {
            let event = try XCTUnwrap(NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: (Int(NX_KEYTYPE_LAUNCH_PANEL) << 16) | (state << 8), data2: -1
            )?.cgEvent)
            XCTAssertTrue(controller.handleEvent(proxy: proxy, type: systemDefined, event: event)?
                .takeUnretainedValue() === event, "Launchpad stays native")
        }

        try sendFunctionKey(down: true)
        try sendFunctionKey(down: false)

        try sendFunctionKey(down: true)
        try sendMediaKey(state: 0xA)
        try sendMediaKey(state: 0xB)
        try sendFunctionKey(down: false)

        try sendMediaKey(state: 0xA)
        try sendFunctionKey(down: true)
        try sendFunctionKey(down: false)
        try sendMediaKey(state: 0xB)
    }

    func testUnmappedMediaKeysKeepNativeEventInFreePolicy() throws {
        try Self.assertMediaRowBehavior(engine: KeyboardMappingEngine(), premium: false)
    }
}
