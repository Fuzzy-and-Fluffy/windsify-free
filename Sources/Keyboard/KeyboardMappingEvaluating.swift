import Foundation

/// Pure keyboard-policy boundary shared by the Free event adapter and the
/// private Pro policy. Public Free source contains this contract and the
/// essentials implementation, but not the Pro rule table.
protocol KeyboardMappingEvaluating: Sendable {
    func evaluate(
        _ stroke: KeyboardStroke,
        context: MappingContext
    ) -> RuleDecision

    func contextFreeDecision(
        for stroke: KeyboardStroke
    ) -> RuleDecision?

    func preservesCodeEditorKeyboard(bundleIdentifier: String?) -> Bool

    func codeEditorContext(bundleIdentifier: String?, processIdentifier: Int32) -> MappingContext?

    func permitsHostShortcut(in context: MappingContext) -> Bool

    /// The decision and its context for a key that does not depend on the
    /// focused element, so the event tap need not ask the front app (which
    /// may be busy). The decision must equal `evaluate` with the full
    /// context. Nil: the key needs the focus query.
    func decisionWithoutFocus(
        for stroke: KeyboardStroke,
        bundleIdentifier: String?,
        isSecureInput: Bool
    ) -> FocusFreeDecision?
}

extension KeyboardMappingEvaluating {
    func preservesCodeEditorKeyboard(bundleIdentifier: String?) -> Bool { false }

    func codeEditorContext(bundleIdentifier: String?, processIdentifier: Int32) -> MappingContext? {
        // The Free/default policy never queries editor pane structure.
        nil
    }

    func decisionWithoutFocus(
        for stroke: KeyboardStroke,
        bundleIdentifier: String?,
        isSecureInput: Bool
    ) -> FocusFreeDecision? {
        nil
    }

    func evaluate(_ stroke: KeyboardStroke) -> RuleDecision {
        evaluate(stroke, context: MappingContext())
    }
}

/// A decision made from the front app alone, with the context it used.
struct FocusFreeDecision: Equatable, Sendable {
    let context: MappingContext
    let decision: RuleDecision
}
