import Darwin
import Foundation

/// Tells a configuration that changes keys from an empty or default one, using
/// Karabiner-Elements' documented `karabiner.json` format. Only the selected
/// profile is active, so other profiles do not count.
enum KarabinerConfigurationRules {
    private typealias Object = [String: Any]

    /// Karabiner's own default function keys. Saved copies change nothing.
    private static let defaultFunctionKeys: [String: [String: String]] = [
        "f1": ["consumer_key_code": "display_brightness_decrement"],
        "f2": ["consumer_key_code": "display_brightness_increment"],
        "f3": ["apple_vendor_keyboard_key_code": "mission_control"],
        "f4": ["apple_vendor_keyboard_key_code": "spotlight"],
        "f5": ["consumer_key_code": "dictation"],
        "f6": ["generic_desktop": "do_not_disturb"],
        "f7": ["consumer_key_code": "rewind"],
        "f8": ["consumer_key_code": "play_or_pause"],
        "f9": ["consumer_key_code": "fast_forward"],
        "f10": ["consumer_key_code": "mute"],
        "f11": ["consumer_key_code": "volume_decrement"],
        "f12": ["consumer_key_code": "volume_increment"],
    ]

    /// Returns nil when the data is not a readable configuration.
    static func remaps(_ data: Data) -> Bool? {
        // Karabiner accepts comments, which strict JSON does not.
        let json = (try? JSONSerialization.jsonObject(with: data))
            ?? (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed))
        guard let root = json as? Object else { return nil }
        guard let value = root["profiles"] else { return false }
        guard let profiles = value as? [Object] else { return nil }
        // Karabiner uses the first profile when none is marked as selected.
        guard let profile = profiles.first(where: { $0["selected"] as? Bool == true })
                ?? profiles.first else { return false }

        if changesKeys(profile["simple_modifications"]) { return true }
        if changesKeys(profile["fn_function_keys"],
                       defaults: defaultFunctionKeys) { return true }

        let complex = profile["complex_modifications"] as? Object
        let rules = complex?["rules"] as? [Object] ?? []
        if rules.contains(where: isActive) { return true }

        let ignoresPointers =
            profile["ignore_pointing_device_events_by_default"] as? Bool ?? true
        let devices = profile["devices"] as? [Object] ?? []
        return devices.contains { device in
            guard !isIgnored(device, ignoresPointers: ignoresPointers) else {
                return false
            }
            return device["swap_grave_accent_and_non_us_backslash"] as? Bool == true
                || changesKeys(device["simple_modifications"])
                || changesKeys(device["fn_function_keys"])
                || mapsButtons(device["logitech_hidpp"])
        }
    }

    private static func isActive(_ rule: Object) -> Bool {
        guard rule["enabled"] as? Bool ?? true else { return false }
        return !(rule["manipulators"] as? [Any] ?? []).isEmpty
            || rule["eval_js"] is String
    }

    /// Version 17 can map the extra buttons of Logitech HID++ devices.
    private static func mapsButtons(_ value: Any?) -> Bool {
        let buttons = (value as? Object)?["buttons"] as? [Object] ?? []
        return buttons.contains { button in
            button["enabled"] as? Bool ?? true
                && (button["to"] as? [Object] ?? []).contains { !$0.isEmpty }
        }
    }

    /// Karabiner leaves some kinds of device alone unless told otherwise.
    private static func isIgnored(_ device: Object, ignoresPointers: Bool) -> Bool {
        if let ignore = device["ignore"] as? Bool { return ignore }
        let identifiers = device["identifiers"] as? Object ?? [:]
        func flag(_ name: String) -> Bool { identifiers[name] as? Bool == true }
        return flag("is_game_pad") || flag("is_consumer")
            || identifiers["vendor_id"] as? Int == 0x1050
            || flag("is_pointing_device") && ignoresPointers
    }

    /// Rows left empty in Karabiner's settings window change nothing.
    private static func changesKeys(
        _ value: Any?, defaults: [String: [String: String]] = [:]
    ) -> Bool {
        // The oldest format maps one key name to another.
        if let pairs = value as? [String: String] {
            return pairs.contains { !$0.key.isEmpty && !$0.value.isEmpty }
        }
        return (value as? [Object] ?? []).contains { entry in
            guard let from = entry["from"] as? Object, !from.isEmpty else {
                return false
            }
            let targets = (entry["to"] as? [Object]
                ?? (entry["to"] as? Object).map { [$0] } ?? [])
                .filter { !$0.isEmpty }
            guard !targets.isEmpty else { return false }
            guard from.count == 1, targets.count == 1,
                  let key = from["key_code"] as? String,
                  let standard = defaults[key] else { return true }
            return targets[0] as? [String: String] != standard
        }
    }
}

/// Decides whether Karabiner-Elements 16 or later applies a configuration that changes
/// keys. Its core service applies the user's file only while that user's
/// console user server is connected. Otherwise it applies only the system-wide
/// file, which also stands in when the user has no file.
final class KarabinerRemapMonitor {
    static let userServer = "karabiner-console-user-server"
    static let coreService = "karabiner-core-service"
    static let systemDirectory = URL(
        fileURLWithPath: "/Library/Application Support/org.pqrs"
    )

    private let user: KarabinerConfigurationReader
    private let system: KarabinerConfigurationReader
    private let installation: URL
    private let userProcessNames: () -> Set<String>
    private var serverRanAtLastScan: Bool?

    init(
        homeDirectory: URL,
        systemDirectory: URL = KarabinerRemapMonitor.systemDirectory,
        userProcessNames: @escaping () -> Set<String> = CurrentUserProcesses.names,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        user = KarabinerConfigurationReader(
            directory: homeDirectory,
            path: ".config/karabiner/karabiner.json", now: now)
        system = KarabinerConfigurationReader(
            directory: systemDirectory, path: "config/karabiner.json", now: now)
        installation = systemDirectory.appendingPathComponent("Karabiner-Elements")
        self.userProcessNames = userProcessNames
    }

    func remaps(processNames: Set<String>) -> Bool {
        let serverRuns = userProcessNames().contains(Self.userServer)
        serverRanAtLastScan = serverRuns
        if serverRuns {
            let answer = user.remaps()
            guard !answer, user.isMissing else {
                system.forget()
                return answer
            }
            return system.remaps()
        }
        user.forget()
        guard processNames.contains(Self.coreService) else {
            system.forget()
            return false
        }
        return system.remaps()
    }

    /// For the periodic health check: whether the console user server started
    /// or stopped, or a file that the last scan read has changed. Without the
    /// support folder, which the core service creates when it starts, there is
    /// no Karabiner to watch.
    var needsRescan: Bool {
        guard let serverRanAtLastScan,
              FileManager.default.fileExists(atPath: installation.path) else {
            return false
        }
        return userProcessNames().contains(Self.userServer) != serverRanAtLastScan
            || user.needsRescan || system.needsRescan
    }
}

/// The names of this user's own processes, cheap enough to repeat every few
/// seconds and needing no permission.
enum CurrentUserProcesses {
    static func names() -> Set<String> {
        let user = UInt32(getuid())
        let stride = MemoryLayout<pid_t>.stride
        let needed = proc_listpids(UInt32(PROC_UID_ONLY), user, nil, 0)
        guard needed > 0 else { return [] }
        var capacity = Int(needed) / stride + 64
        var pids: [pid_t] = []
        var count = 0
        // A full buffer may be truncated: the list grew, so read it again.
        for _ in 0..<3 {
            pids = [pid_t](repeating: 0, count: capacity)
            count = Int(proc_listpids(UInt32(PROC_UID_ONLY), user,
                                      &pids, Int32(capacity * stride))) / stride
            if count < capacity { break }
            capacity *= 2
        }
        var buffer = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        var names: Set<String> = []
        for pid in pids.prefix(max(count, 0)) where pid > 0 {
            guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            names.insert(String(cString: buffer).lowercased())
        }
        return names
    }
}

/// Reads one configuration file, read-only and with a size limit. Its
/// contents are not logged or stored: only the yes or no answer is kept.
final class KarabinerConfigurationReader {
    static let sizeLimit = 4 * 1024 * 1024
    /// How long an unreadable file may be a save still in progress.
    static let settleInterval: TimeInterval = 3

    private struct Stamp: Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modified: [Int]
        let changed: [Int]
    }

    private let directory: URL
    private let path: String
    private let now: () -> TimeInterval
    private var seen: (stamp: Stamp?, parsed: Bool?)?
    private var answer = false
    private var failingSince: TimeInterval?

    /// Whether the last read found no file at all.
    private(set) var isMissing = false

    init(
        directory: URL,
        path: String,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.directory = directory
        self.path = path
        self.now = now
    }

    /// Cheap enough for the periodic health check: opens but does not read.
    var needsRescan: Bool {
        guard let seen else { return false }
        return failingSince != nil || withFile { _, stamp in stamp } != seen.stamp
    }

    func forget() {
        seen = nil
        answer = false
        failingSince = nil
    }

    func remaps() -> Bool {
        let (stamp, parsed) = withFile { descriptor, stamp -> (Stamp?, Bool?) in
            guard let stamp else { return (nil, nil) }
            if let seen, seen.stamp == stamp { return (stamp, seen.parsed) }
            return (stamp, read(descriptor, size: Int(stamp.size))
                .flatMap(KarabinerConfigurationRules.remaps))
        }
        let unchanged = seen.map { $0.stamp == stamp } ?? false
        seen = (stamp, parsed)

        if let parsed {
            answer = parsed
            failingSince = nil
        } else if answer {
            // Keep an existing pause until the failure has settled, so a
            // half-written file does not switch shortcuts on and off.
            if let since = failingSince, unchanged {
                if now() - since >= Self.settleInterval {
                    answer = false
                    failingSince = nil
                }
            } else {
                failingSince = now()
            }
        }
        return answer
    }

    /// The stamp is nil for a missing, linked, unreadable, special or
    /// oversized file.
    private func withFile<Result>(_ body: (Int32, Stamp?) -> Result) -> Result {
        // Resolve the starting folder only. A link below it could lead into a
        // folder that macOS protects with a privacy prompt, so none is followed.
        isMissing = false
        var base = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(directory.path, &base) != nil else {
            isMissing = errno == ENOENT
            return body(-1, nil)
        }
        let file = String(cString: base) + "/" + path
        let descriptor = open(file, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            isMissing = errno == ENOENT
            return body(-1, nil)
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= Self.sizeLimit else { return body(descriptor, nil) }
        return body(descriptor, Stamp(
            device: info.st_dev,
            inode: info.st_ino,
            size: info.st_size,
            modified: [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec],
            changed: [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        ))
    }

    /// Returns nil if the length no longer matches, as during a save.
    private func read(_ descriptor: Int32, size: Int) -> Data? {
        var data = Data(count: size + 1)
        var total = 0
        while total <= size {
            let count = data.withUnsafeMutableBytes {
                Darwin.read(descriptor, $0.baseAddress! + total, size + 1 - total)
            }
            guard count >= 0 else { return nil }
            if count == 0 { break }
            total += count
        }
        return total == size ? data.prefix(size) : nil
    }
}
