import AppKit
import ApplicationServices
import Foundation

/// Reads only the configured Spotlight search shortcut. Missing or unusable
/// evidence requires setup; it never guesses a
/// Command+Space chord that could belong to an input source or another app.
enum SpotlightShortcutPolicy {
    static func configuredShortcut(from symbolicHotKeys: Any?) -> KeyboardStroke? {
        guard let hotKeys = symbolicHotKeys as? [String: Any],
              let entry = hotKeys["64"] as? [String: Any],
              integer(entry["enabled"], allowsBoolean: true) == 1,
              let value = entry["value"] as? [String: Any],
              value["type"] as? String == "standard",
              let parameters = value["parameters"] as? [Any],
              parameters.count == 3,
              integer(parameters[0]) != nil,
              let keyCode = integer(parameters[1]),
              (0...127).contains(keyCode),
              !(54...63).contains(keyCode),
              let flags = integer(parameters[2]), flags >= 0 else {
            return nil
        }

        let supportedFlags: [(CGEventFlags, KeyModifier)] = [
            (.maskCommand, .command), (.maskControl, .control),
            (.maskAlternate, .option), (.maskShift, .shift),
            (.maskSecondaryFn, .function),
        ]
        let mask = supportedFlags.reduce(UInt64(0)) { $0 | $1.0.rawValue }
        guard UInt64(flags) & ~mask == 0 else { return nil }
        let modifiers = Set(supportedFlags.compactMap { flag, modifier in
            UInt64(flags) & flag.rawValue != 0 ? modifier : nil
        })
        return KeyboardStroke(keyCode: UInt16(keyCode), modifiers: modifiers)
    }

    private static func integer(_ value: Any?, allowsBoolean: Bool = false) -> Int64? {
        guard let number = value as? NSNumber,
              allowsBoolean || CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite,
              number.doubleValue == Double(number.int64Value) else { return nil }
        return number.int64Value
    }
}

/// Pure selection for an explicit native-menu acceptance check. Reports contain
/// fixed categories and counters, never the strings compared during discovery.
enum SpotlightMenuSelectionPolicy {
    enum Owner: String, CaseIterable {
        case spotlight = "com.apple.Spotlight"
        case systemUIServer = "com.apple.systemuiserver"
        case controlCenter = "com.apple.controlcenter"
    }
    enum Identity: String { case identifier, systemDescription, systemTitle, unmatched }
    enum ItemRole {
        case menuBarItem, button, menuButton, group, other

        init(_ role: String) {
            switch role {
            case kAXMenuBarItemRole as String: self = .menuBarItem
            case kAXButtonRole as String: self = .button
            case kAXMenuButtonRole as String: self = .menuButton
            case kAXGroupRole as String: self = .group
            default: self = .other
            }
        }

        var canIdentifySearch: Bool {
            switch self {
            case .menuBarItem, .button, .menuButton: return true
            case .group, .other: return false
            }
        }
    }
    struct RoleCounts: Equatable {
        var menuBarItems = 0, buttons = 0, menuButtons = 0, groups = 0, other = 0
        mutating func record(_ role: ItemRole) {
            switch role {
            case .menuBarItem: menuBarItems += 1
            case .button: buttons += 1
            case .menuButton: menuButtons += 1
            case .group: groups += 1
            case .other: other += 1
            }
        }
    }
    enum Status: String {
        case ready, notFound, ambiguous, unreadable, childLimit, budgetExceeded
        case permissionUnavailable, testHost, unsupportedAction, targetChanged
        case actionRequested, actionFailed
    }
    enum AXFailure: String {
        case apiDisabled, cannotComplete, notImplemented, attributeUnsupported, noValue
        case invalidUIElement, illegalArgument, other
        init(_ error: AXError) {
            switch error {
            case .apiDisabled: self = .apiDisabled
            case .cannotComplete: self = .cannotComplete
            case .notImplemented: self = .notImplemented
            case .attributeUnsupported: self = .attributeUnsupported
            case .noValue: self = .noValue
            case .invalidUIElement: self = .invalidUIElement
            case .illegalArgument: self = .illegalArgument
            default: self = .other
            }
        }
    }
    struct Metadata: Equatable {
        let owner: Owner?
        let processIdentifier: pid_t
        let isMenuItem: Bool
        let identity: Identity
        let supportsPress: Bool
    }
    struct Candidate<Element> {
        let element: Element
        let metadata: Metadata
    }
    struct Report: Equatable {
        var status: Status = .notFound
        var axError: AXFailure?
        var applications = 0, roots = 0, items = 0, matches = 0
        var actionRequested = false
        var owner: Owner?
        var identity: Identity = .unmatched
        var roles = RoleCounts()
        var titleProbes = 0, titlesAvailable = 0
    }
    struct Selection<Element> {
        let candidate: Candidate<Element>?
        let report: Report
    }
    struct IdentityRead: Equatable {
        let identity: Identity
        var titleProbes = 0, titlesAvailable = 0
    }

    static func identity(identifier: String?, description: String?, title: String? = nil) -> Identity {
        if let identifier, ["com.apple.menuextra.spotlight", "com.apple.Spotlight", "Spotlight"].contains(identifier) {
            return .identifier
        }
        if ["Spotlight", "聚焦"].contains(description ?? "") { return .systemDescription }
        return ["Spotlight", "聚焦"].contains(title ?? "") ? .systemTitle : .unmatched
    }

    static func readIdentity(identifier: () -> String?, description: () -> String?, title: () -> String?) -> IdentityRead {
        let first = identity(identifier: identifier(), description: nil)
        if first != .unmatched { return .init(identity: first) }
        let second = identity(identifier: nil, description: description())
        if second != .unmatched { return .init(identity: second) }
        let value = title()
        return .init(identity: identity(identifier: nil, description: nil, title: value),
                     titleProbes: 1, titlesAvailable: value == nil ? 0 : 1)
    }

    static func select<Element>(_ candidates: [Candidate<Element>], report: Report = Report(),
                                evidenceReadable: Bool, sameElement: (Element, Element) -> Bool) -> Selection<Element> {
        var report = report
        guard evidenceReadable else {
            if report.status == .notFound { report.status = .unreadable }
            return .init(candidate: nil, report: report)
        }
        var matches: [Candidate<Element>] = []
        for candidate in candidates where candidate.metadata.identity != .unmatched {
            guard candidate.metadata.owner != nil, candidate.metadata.processIdentifier > 0,
                  candidate.metadata.isMenuItem else {
                report.status = .unreadable
                return .init(candidate: nil, report: report)
            }
            if let existing = matches.first(where: { sameElement($0.element, candidate.element) }) {
                guard existing.metadata == candidate.metadata else {
                    report.status = .targetChanged
                    return .init(candidate: nil, report: report)
                }
            } else {
                matches.append(candidate)
            }
        }
        report.matches = matches.count
        guard matches.count == 1, let candidate = matches.first else {
            report.status = matches.isEmpty ? .notFound : .ambiguous
            return .init(candidate: nil, report: report)
        }
        report.owner = candidate.metadata.owner
        report.identity = candidate.metadata.identity
        report.status = candidate.metadata.supportsPress ? .ready : .unsupportedAction
        return .init(candidate: candidate.metadata.supportsPress ? candidate : nil, report: report)
    }

    static func requestPress<Element>(_ selection: Selection<Element>,
        revalidate: (Candidate<Element>) -> Metadata?, press: (Element) -> AXError) -> Report {
        var report = selection.report
        guard report.status == .ready, let candidate = selection.candidate else { return report }
        guard revalidate(candidate) == candidate.metadata else {
            report.status = .targetChanged
            return report
        }
        let error = press(candidate.element)
        report.actionRequested = true
        report.status = error == .success ? .actionRequested : .actionFailed
        report.axError = error == .success ? nil : .init(error)
        return report
    }
}

/// Explicit acceptance adapter, deliberately not a production search fallback.
/// Reads only built-in menu roots and immediate children; never walks content.
enum SystemSpotlightMenuActivation {
    typealias Policy = SpotlightMenuSelectionPolicy
    static let maximumChildren = 64
    static let queryBudget: TimeInterval = 0.4
    static let messageTimeout: Float = 0.03

    private final class Reader {
        let deadline = ProcessInfo.processInfo.systemUptime + queryBudget
        var report = Policy.Report()
        var readable = true

        func fail(_ status: Policy.Status, error: AXError? = nil) {
            if readable {
                report.status = status
                report.axError = error.map(Policy.AXFailure.init)
            }
            readable = false
        }

        func check(_ error: AXError, optional: Bool = false) -> Bool {
            guard readable else { return false }
            guard ProcessInfo.processInfo.systemUptime < deadline else { fail(.budgetExceeded); return false }
            if optional && [.attributeUnsupported, .noValue].contains(error) { return true }
            guard error == .success else { fail(.unreadable, error: error); return false }
            return true
        }

        func prepare(_ element: AXUIElement) -> Bool {
            guard check(.success) else { return false }
            return check(AXUIElementSetMessagingTimeout(element, messageTimeout))
        }

        func attribute(_ name: CFString, of element: AXUIElement, optional: Bool = false) -> CFTypeRef? {
            guard prepare(element) else { return nil }
            var raw: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, name, &raw)
            guard check(error, optional: optional) else { return nil }
            if error == .success && raw == nil { fail(.unreadable) }
            return error == .success ? raw : nil
        }

        func string(_ name: CFString, of element: AXUIElement, optional: Bool = false) -> String? {
            guard let raw = attribute(name, of: element, optional: optional) else { return nil }
            guard let value = raw as? String else { fail(.unreadable); return nil }
            return value
        }

        func pid(_ element: AXUIElement) -> pid_t? {
            guard prepare(element) else { return nil }
            var pid: pid_t = 0
            guard check(AXUIElementGetPid(element, &pid)), pid > 0 else { fail(.unreadable); return nil }
            return pid
        }

        func roots(of app: AXUIElement, pid: pid_t) -> [AXUIElement] {
            guard string(kAXRoleAttribute as CFString, of: app) == kAXApplicationRole as String else {
                fail(.unreadable)
                return []
            }
            var roots: [AXUIElement] = []
            for name in [kAXMenuBarAttribute, kAXExtrasMenuBarAttribute] {
                guard let raw = attribute(name as CFString, of: app, optional: true) else { continue }
                guard let root = SystemSpotlightMenuActivation.element(raw), self.pid(root) == pid,
                      string(kAXRoleAttribute as CFString, of: root) == kAXMenuBarRole as String else {
                    fail(.unreadable)
                    break
                }
                if !roots.contains(where: { CFEqual($0, root) }) { roots.append(root) }
            }
            return roots
        }

        func children(of root: AXUIElement) -> [AXUIElement]? {
            guard prepare(root) else { return nil }
            var count = 0
            guard check(AXUIElementGetAttributeValueCount(root, kAXChildrenAttribute as CFString, &count)) else { return nil }
            guard (0...maximumChildren).contains(count) else { fail(.childLimit); return nil }
            if count == 0 { return [] }
            guard prepare(root) else { return nil }
            var values: CFArray?
            guard check(AXUIElementCopyAttributeValues(root, kAXChildrenAttribute as CFString, 0, count, &values)),
                  let raw = values as? [Any], raw.count == count else { fail(.unreadable); return nil }
            var children: [AXUIElement] = []
            for value in raw {
                guard let item = SystemSpotlightMenuActivation.element(value as CFTypeRef) else { fail(.unreadable); return nil }
                children.append(item)
            }
            return children
        }

        func metadata(_ item: AXUIElement, owner: Policy.Owner, expectedPID: pid_t,
                      countCoverage: Bool = false) -> Policy.Metadata? {
            guard pid(item) == expectedPID,
                  let role = string(kAXRoleAttribute as CFString, of: item) else { fail(.unreadable); return nil }
            let decodedRole = Policy.ItemRole(role)
            if countCoverage { report.roles.record(decodedRole) }
            var identity = Policy.Identity.unmatched
            var supportsPress = false
            if decodedRole.canIdentifySearch {
                let decoded = Policy.readIdentity(identifier: {
                    self.string(kAXIdentifierAttribute as CFString, of: item, optional: true)
                }, description: {
                    self.string(kAXDescriptionAttribute as CFString, of: item, optional: true)
                }, title: {
                    self.string(kAXTitleAttribute as CFString, of: item, optional: true)
                })
                guard readable else { return nil }
                identity = decoded.identity
                if countCoverage {
                    report.titleProbes += decoded.titleProbes
                    report.titlesAvailable += decoded.titlesAvailable
                }
                if identity != .unmatched {
                    guard prepare(item) else { return nil }
                    var raw: CFArray?
                    guard check(AXUIElementCopyActionNames(item, &raw)), let actions = raw as? [String] else {
                        fail(.unreadable)
                        return nil
                    }
                    supportsPress = actions.contains(kAXPressAction as String)
                }
            }
            return .init(owner: owner, processIdentifier: expectedPID, isMenuItem: decodedRole.canIdentifySearch,
                         identity: identity, supportsPress: supportsPress)
        }
    }

    private struct Item {
        let element: AXUIElement
        let root: AXUIElement
    }

    private static func element(_ raw: CFTypeRef) -> AXUIElement? {
        guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func applications(for owner: Policy.Owner) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: owner.rawValue)
            .filter { !$0.isTerminated && $0.bundleIdentifier == owner.rawValue }
    }

    static func inspect() -> Policy.Report { run(press: false) }
    static func requestPress() -> Policy.Report { run(press: true) }

    private static func run(press: Bool) -> Policy.Report {
        guard !InputRuntimeSafety.isTestHost else { return .init(status: .testHost) }
        guard AXIsProcessTrusted() else { return .init(status: .permissionUnavailable) }
        let reader = Reader()
        var candidates: [Policy.Candidate<Item>] = []
        for owner in Policy.Owner.allCases {
            guard reader.readable else { break }
            let apps = applications(for: owner)
            guard apps.count <= 4 else { reader.fail(.unreadable); break }
            reader.report.applications += apps.count
            for app in apps {
                let roots = reader.roots(of: AXUIElementCreateApplication(app.processIdentifier), pid: app.processIdentifier)
                for root in roots {
                    reader.report.roots += 1
                    guard let items = reader.children(of: root) else { break }
                    for item in items {
                        reader.report.items += 1
                        guard let metadata = reader.metadata(item, owner: owner, expectedPID: app.processIdentifier,
                                                             countCoverage: true) else { break }
                        candidates.append(.init(element: Item(element: item, root: root), metadata: metadata))
                    }
                }
            }
        }
        let selection = Policy.select(candidates, report: reader.report, evidenceReadable: reader.readable,
                                      sameElement: { CFEqual($0.element, $1.element) })
        guard press else { return selection.report }
        var result = Policy.requestPress(selection, revalidate: { candidate in
            guard let owner = candidate.metadata.owner,
                  let app = NSRunningApplication(processIdentifier: candidate.metadata.processIdentifier),
                  !app.isTerminated, app.bundleIdentifier == owner.rawValue else { return nil }
            let roots = reader.roots(of: AXUIElementCreateApplication(app.processIdentifier), pid: app.processIdentifier)
            guard roots.contains(where: { CFEqual($0, candidate.element.root) }),
                  let children = reader.children(of: candidate.element.root),
                  children.contains(where: { CFEqual($0, candidate.element.element) }) else { return nil }
            return reader.metadata(candidate.element.element, owner: owner, expectedPID: app.processIdentifier)
        }, press: { item in
            guard reader.prepare(item.element) else { return .cannotComplete }
            reader.report.actionRequested = true
            return AXUIElementPerformAction(item.element, kAXPressAction as CFString)
        })
        result.actionRequested = reader.report.actionRequested
        if !reader.readable {
            result.status = reader.report.status
            result.axError = reader.report.axError
        }
        return result
    }

    struct Readback: Equatable {
        enum Focus: String { case textInput, other, unavailable }
        var status: Policy.Status = .notFound
        var axError: Policy.AXFailure?
        var applications = 0
        var focusedWindow = false
        var focus: Focus = .unavailable
    }

    /// A readable focus snapshot is not a claim that the search UI is visible.
    /// Call again after the UI settles; no polling or background capture is armed.
    static func spotlightReadback() -> Readback {
        guard !InputRuntimeSafety.isTestHost else { return .init(status: .testHost) }
        guard AXIsProcessTrusted() else { return .init(status: .permissionUnavailable) }
        let apps = applications(for: .spotlight)
        guard apps.count <= 1 else { return .init(status: .ambiguous, applications: apps.count) }
        guard let app = apps.first else { return Readback() }
        let reader = Reader()
        var result = Readback(applications: 1)
        let application = AXUIElementCreateApplication(app.processIdentifier)
        if reader.string(kAXRoleAttribute as CFString, of: application) != kAXApplicationRole as String {
            reader.fail(.unreadable)
        }
        if let raw = reader.attribute(kAXFocusedWindowAttribute as CFString, of: application, optional: true) {
            if let window = element(raw), reader.pid(window) == app.processIdentifier,
               reader.string(kAXRoleAttribute as CFString, of: window) == kAXWindowRole as String {
                result.focusedWindow = true
            } else { reader.fail(.unreadable) }
        }
        if let raw = reader.attribute(kAXFocusedUIElementAttribute as CFString, of: application, optional: true) {
            if let focus = element(raw), reader.pid(focus) == app.processIdentifier,
               let role = reader.string(kAXRoleAttribute as CFString, of: focus) {
                result.focus = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role) ? .textInput : .other
            } else { reader.fail(.unreadable) }
        }
        result.status = reader.readable ? .ready : reader.report.status
        result.axError = reader.report.axError
        if !reader.readable { result.focusedWindow = false; result.focus = .unavailable }
        return result
    }
}

/// Both Windows-key activation paths use this adapter. It installs no input
/// listener and changes no system shortcut preferences.
final class SystemSpotlightActivation {
    enum Outcome: String { case testHost, shortcutUnavailable, eventCreationFailed, actionRequested }
    enum Failure: Equatable { case shortcutUnavailable, eventCreationFailed }

    static let shared = SystemSpotlightActivation()

    private let isTestHost: () -> Bool
    private let shortcutProvider: () -> KeyboardStroke?
    private let eventBuilder: ([KeyboardStroke]) -> [CGEvent]?
    private let publish: ([CGEvent]) -> Void
    private let reportFailure: (Failure) -> Void
    private var failureWasReported = false

    init(
        isTestHost: @escaping () -> Bool = { InputRuntimeSafety.isTestHost },
        shortcutProvider: @escaping () -> KeyboardStroke? = SystemSpotlightActivation.configuredShortcut,
        eventBuilder: @escaping ([KeyboardStroke]) -> [CGEvent]? = { SystemSpotlightActivation.events(for: $0) },
        publish: @escaping ([CGEvent]) -> Void = { events in
            guard !InputRuntimeSafety.isTestHost else { return }
            for event in events { event.post(tap: .cgSessionEventTap) }
        },
        reportFailure: @escaping (Failure) -> Void = SystemSpotlightActivation.showFailure
    ) {
        self.isTestHost = isTestHost
        self.shortcutProvider = shortcutProvider
        self.eventBuilder = eventBuilder
        self.publish = publish
        self.reportFailure = reportFailure
    }

    @discardableResult
    func activate() -> Outcome {
        guard !isTestHost() else { return .testHost }
        guard let shortcut = shortcutProvider() else {
            reportOnce(.shortcutUnavailable)
            return .shortcutUnavailable
        }
        let strokes = [KeyPhase.down, .up].map {
            KeyboardStroke(keyCode: shortcut.keyCode, phase: $0, modifiers: shortcut.modifiers)
        }
        guard let events = eventBuilder(strokes), events.count == strokes.count else {
            reportOnce(.eventCreationFailed)
            return .eventCreationFailed
        }
        publish(events)
        failureWasReported = false
        // Posting the configured input is not proof that Spotlight appeared.
        return .actionRequested
    }

    private func reportOnce(_ failure: Failure) {
        // Repeats must not open a chain of modal alerts. Publishing a configured
        // shortcut makes a later, new failure reportable.
        guard !failureWasReported else { return }
        failureWasReported = true
        reportFailure(failure)
    }

    static func events(for strokes: [KeyboardStroke],
                       physicalFlags: CGEventFlags = CGEventTapController.heldModifiers()) -> [CGEvent]? {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return nil }
        var events: [CGEvent] = []
        for stroke in strokes {
            guard stroke.phase != .flagsChanged,
                  let event = CGEvent(keyboardEventSource: source,
                                      virtualKey: CGKeyCode(stroke.keyCode),
                                      keyDown: stroke.phase == .down) else { return nil }
            event.flags = CGEventTapController.composedFlags(
                targetShape: [], ambient: [], modifiers: stroke.modifiers)
            event.setIntegerValueField(.eventSourceUserData,
                                       value: CGEventTapController.syntheticEventMarker)
            events.append(event)
        }
        CGEventTapController.restoreModifiers(on: events.last, from: physicalFlags)
        return events
    }

    private static func configuredShortcut() -> KeyboardStroke? {
        let domain = "com.apple.symbolichotkeys" as CFString
        return readConfiguredShortcut(isTestHost: { InputRuntimeSafety.isTestHost }, synchronize: {
            // Refresh external System Settings changes. AppSynchronize can write
            // pending edits, but Windsify never sets/removes values in this domain.
            CFPreferencesAppSynchronize(domain)
        }, read: {
            CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain)
        })
    }

    static func readConfiguredShortcut(isTestHost: () -> Bool, synchronize: () -> Bool,
                                       read: () -> Any?) -> KeyboardStroke? {
        guard !isTestHost(), synchronize() else { return nil }
        return SpotlightShortcutPolicy.configuredShortcut(from: read())
    }

    private static func showFailure(_ failure: Failure) {
        guard !InputRuntimeSafety.isTestHost else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("Spotlight could not open")
        switch failure {
        case .shortcutUnavailable:
            alert.informativeText = L10n.text("Windsify cannot open Spotlight because Show Spotlight search is disabled or its shortcut is unavailable. In System Settings > Keyboard > Keyboard Shortcuts > Spotlight, enable Show Spotlight search and choose a shortcut that does not conflict with input-source switching, then try again.")
        case .eventCreationFailed:
            alert.informativeText = L10n.text("Windsify could not send the configured Spotlight shortcut. Restart Windsify and try again. You can still open Spotlight from the menu bar.")
        }
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.text("OK"))
        alert.runModal()
    }
}
