import XCTest
@testable import WindsifyMac

final class FreeKeyboardEngineTests: XCTestCase {
    private let engine = KeyboardMappingEngine()

    func testControlHOpensHistoryInDocumentedBrowsers() {
        let commandY = [
            "com.google.Chrome", "com.google.Chrome.beta",
            "com.google.Chrome.canary", "com.microsoft.edgemac",
            "com.brave.Browser", "company.thebrowser.Browser", "com.apple.Safari",
        ]
        for bundleIdentifier in commandY {
            for phase in [KeyPhase.down, .up] {
                XCTAssertEqual(
                    engine.evaluate(
                        KeyboardStroke(keyCode: MacKeyCode.h, phase: phase, modifiers: [.control]),
                        context: MappingContext(bundleIdentifier: bundleIdentifier)
                    ),
                    RuleDecision(
                        ruleID: "browser.control-h-history",
                        action: .replace([
                            KeyboardStroke(keyCode: MacKeyCode.y, phase: phase, modifiers: [.command]),
                        ])
                    ),
                    bundleIdentifier
                )
            }
        }
        for bundleIdentifier in [
            "com.operasoftware.Opera", "org.mozilla.firefox",
            "org.mozilla.firefoxdeveloperedition",
        ] {
            XCTAssertEqual(
                engine.evaluate(
                    KeyboardStroke(keyCode: MacKeyCode.h, modifiers: [.control]),
                    context: MappingContext(bundleIdentifier: bundleIdentifier)
                ).action,
                .replace([KeyboardStroke(keyCode: MacKeyCode.h, modifiers: [.command, .shift])]),
                bundleIdentifier
            )
        }
    }

    func testControlHKeepsOrdinaryMappingWhereNoHistoryShortcutIsDocumented() {
        let hide = RuleDecision(
            ruleID: "generic.control-to-command",
            action: .replace([KeyboardStroke(keyCode: MacKeyCode.h, modifiers: [.command])])
        )
        for bundleIdentifier in [
            "com.operasoftware.OperaGX", "com.apple.TextEdit",
        ] {
            XCTAssertEqual(
                engine.evaluate(
                    KeyboardStroke(keyCode: MacKeyCode.h, modifiers: [.control]),
                    context: MappingContext(bundleIdentifier: bundleIdentifier)
                ),
                hide,
                bundleIdentifier
            )
        }
        // Only the exact Ctrl+H chord changes.
        XCTAssertEqual(
            engine.evaluate(
                KeyboardStroke(keyCode: MacKeyCode.h, modifiers: [.control, .shift]),
                context: MappingContext(bundleIdentifier: "com.google.Chrome")
            ).ruleID,
            "generic.control-to-command"
        )
    }

    func testControlHInBrowserStillRespectsGuards() {
        let stroke = KeyboardStroke(keyCode: MacKeyCode.h, modifiers: [.control])
        XCTAssertEqual(
            engine.evaluate(stroke, context: MappingContext(
                bundleIdentifier: "com.google.Chrome", isSecureInput: true)).ruleID,
            "native.secure-input")
        XCTAssertEqual(
            engine.evaluate(stroke, context: MappingContext(
                bundleIdentifier: "com.google.Chrome", keyboardMappingExcluded: true)).ruleID,
            "native.application-excluded")
        XCTAssertEqual(
            engine.evaluate(stroke, context: MappingContext(
                bundleIdentifier: "com.microsoft.rdc.macos")).ruleID,
            "native.remote-desktop")
        XCTAssertEqual(
            engine.evaluate(stroke, context: MappingContext(
                bundleIdentifier: "com.apple.Terminal")).ruleID,
            "terminal.native-control")
    }

    func testFreeMapsOrdinaryControlShortcutToCommand() {
        XCTAssertEqual(
            engine.evaluate(
                KeyboardStroke(
                    keyCode: MacKeyCode.c,
                    modifiers: [.control]
                )
            ),
            RuleDecision(
                ruleID: "generic.control-to-command",
                action: .replace([
                    KeyboardStroke(
                        keyCode: MacKeyCode.c,
                        modifiers: [.command]
                    ),
                ])
            )
        )
    }

    func testFreePreservesShiftArrowSelection() {
        for keyCode in [
            MacKeyCode.leftArrow,
            MacKeyCode.rightArrow,
            MacKeyCode.upArrow,
            MacKeyCode.downArrow,
        ] {
            XCTAssertEqual(
                engine.evaluate(
                    KeyboardStroke(
                        keyCode: keyCode,
                        modifiers: [.shift]
                    )
                ),
                RuleDecision(
                    ruleID: "native.shift-selection",
                    action: .passThrough
                )
            )
        }
    }

    func testFreeMapsHomeAndEndOnlyInTextInput() {
        let textContext = MappingContext(isTextInput: true)

        XCTAssertEqual(
            engine.evaluate(
                KeyboardStroke(keyCode: MacKeyCode.home),
                context: textContext
            ).ruleID,
            "editing.home"
        )
        XCTAssertEqual(
            engine.evaluate(
                KeyboardStroke(keyCode: MacKeyCode.end),
                context: textContext
            ).ruleID,
            "editing.end"
        )
        XCTAssertEqual(
            engine.evaluate(
                KeyboardStroke(keyCode: MacKeyCode.home)
            ),
            RuleDecision(
                ruleID: "native.unmapped",
                action: .passThrough
            )
        )
    }

    func testFreePreservesTerminalControlAndRemoteDesktopShortcuts() {
        let stroke = KeyboardStroke(
            keyCode: MacKeyCode.c,
            modifiers: [.control]
        )

        XCTAssertEqual(
            engine.evaluate(
                stroke,
                context: MappingContext(
                    bundleIdentifier: "com.apple.Terminal"
                )
            ),
            RuleDecision(
                ruleID: "terminal.native-control",
                action: .passThrough
            )
        )
        XCTAssertEqual(
            engine.evaluate(
                stroke,
                context: MappingContext(
                    bundleIdentifier: "com.microsoft.rdc.macos"
                )
            ),
            RuleDecision(
                ruleID: "native.remote-desktop",
                action: .passThrough
            )
        )
    }

    func testFreeDoesNotContainProFinderSystemOrWindowRules() {
        let finderContext = MappingContext(
            bundleIdentifier: "com.apple.finder"
        )

        XCTAssertEqual(
            engine.evaluate(
                KeyboardStroke(keyCode: MacKeyCode.f2),
                context: finderContext
            ),
            RuleDecision(
                ruleID: "native.unmapped",
                action: .passThrough
            )
        )
        XCTAssertEqual(
            engine.evaluate(
                KeyboardStroke(
                    keyCode: MacKeyCode.e,
                    modifiers: [.command]
                )
            ),
            RuleDecision(
                ruleID: "native.unmapped",
                action: .passThrough
            )
        )
        XCTAssertEqual(
            engine.evaluate(
                KeyboardStroke(
                    keyCode: MacKeyCode.leftArrow,
                    modifiers: [.command]
                )
            ),
            RuleDecision(
                ruleID: "native.unmapped",
                action: .passThrough
            )
        )
    }

    func testFreeKeepsWindowsInputSourceShortcut() {
        XCTAssertEqual(
            engine.evaluate(
                KeyboardStroke(
                    keyCode: MacKeyCode.space,
                    modifiers: [.command]
                )
            ),
            RuleDecision(
                ruleID: "windows.input-source",
                action: .cycleInputSource
            )
        )
    }

    func testUnmappedTypingFastPathAcceptsExactlyBareAndShiftLetters() {
        var accepted: [KeyboardStroke] = []
        for stroke in KeyboardDecisionTable.allStrokes
            where UnmappedTypingFastPath.passesThrough(stroke) {
            accepted.append(stroke)
        }

        var expected: [KeyboardStroke] = []
        for keyCode in KeyboardDecisionTable.letterKeyCodes {
            for phase in [KeyPhase.down, .up] {
                for modifiers: Set<KeyModifier> in [[], [.shift]] {
                    expected.append(
                        KeyboardStroke(
                            keyCode: keyCode,
                            phase: phase,
                            modifiers: modifiers
                        )
                    )
                }
            }
        }

        XCTAssertEqual(accepted.count, 26 * 2 * 2)
        XCTAssertEqual(
            Set(accepted.map(KeyboardDecisionTable.describe)),
            Set(expected.map(KeyboardDecisionTable.describe))
        )
    }

    func testFreePassesFastPathTypingThroughInEveryContext() {
        XCTAssertEqual(
            KeyboardDecisionTable.fastPathViolations(
                contexts: KeyboardDecisionTable.contexts,
                evaluate: { engine.evaluate($0, context: $1) }
            ),
            []
        )
    }
}

/// Every key code, modifier combination and phase, plus application/focus
/// contexts covering each Free and Pro policy branch. Shared by the Free and
/// Pro engine tests that lock the typing fast path.
enum KeyboardDecisionTable {
    // Literal ANSI letter key codes, independent of UnmappedTypingFastPath.
    static let letterKeyCodes: [UInt16] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17,
        31, 32, 34, 35, 37, 38, 40, 45, 46,
    ]

    static let modifierSets: [Set<KeyModifier>] = {
        let all = KeyModifier.allCases
        var result: [Set<KeyModifier>] = []
        for mask in 0..<(1 << all.count) {
            var modifiers: Set<KeyModifier> = []
            for (index, modifier) in all.enumerated()
                where mask & (1 << index) != 0 {
                modifiers.insert(modifier)
            }
            result.append(modifiers)
        }
        return result
    }()

    static let allStrokes: [KeyboardStroke] = {
        var result: [KeyboardStroke] = []
        for keyCode in UInt16(0)...UInt16(255) {
            for phase in [KeyPhase.down, .up, .flagsChanged] {
                for modifiers in modifierSets {
                    result.append(
                        KeyboardStroke(
                            keyCode: keyCode,
                            phase: phase,
                            modifiers: modifiers
                        )
                    )
                }
            }
        }
        return result
    }()

    static let contexts: [MappingContext] = {
        let bundleIdentifiers: [String?] = [
            nil,
            "com.apple.TextEdit",
            "com.apple.finder",
            "com.apple.Terminal",
            "com.googlecode.iterm2",
            "com.google.Chrome",
            "com.apple.Safari",
            "com.microsoft.rdc.macos",
            "com.microsoft.VSCode",
            "com.todesktop.230313mzl4w4u92",
            "com.apple.dt.Xcode",
            "com.openai.codex",
            "com.anthropic.claudefordesktop",
        ]
        var result: [MappingContext] = []
        for bundleIdentifier in bundleIdentifiers {
            for isTextInput in [false, true] {
                for isSecureInput in [false, true] {
                    for focus in [
                        EditorInputContext.unknown, .textInput, .terminal,
                    ] {
                        for isEmbeddedTerminal in [false, true] {
                            for bridge in [false, true] {
                                for excluded in [false, true] {
                                    result.append(
                                        MappingContext(
                                            bundleIdentifier: bundleIdentifier,
                                            isTextInput: isTextInput,
                                            isSecureInput: isSecureInput,
                                            isEmbeddedTerminal: isEmbeddedTerminal,
                                            editorInputContext: focus,
                                            vscodeTerminalBridgeEnabled: bridge,
                                            keyboardMappingExcluded: excluded
                                        )
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        return result
    }()

    static func describe(_ stroke: KeyboardStroke) -> String {
        let modifiers = stroke.modifiers.map(\.rawValue).sorted()
            .joined(separator: "+")
        return "\(stroke.keyCode)/\(stroke.phase)/[\(modifiers)]"
    }

    /// Returns every (stroke, context) pair that the fast path passes before
    /// Accessibility but that the engine would not pass through unchanged.
    static func fastPathViolations(
        contexts: [MappingContext],
        evaluate: (KeyboardStroke, MappingContext) -> RuleDecision
    ) -> [String] {
        var violations: [String] = []
        for stroke in allStrokes
            where UnmappedTypingFastPath.passesThrough(stroke) {
            for context in contexts {
                let decision = evaluate(stroke, context)
                if decision.action != .passThrough {
                    violations.append(
                        "\(describe(stroke)) in \(context): \(decision.ruleID)"
                    )
                }
            }
        }
        return violations
    }
}
