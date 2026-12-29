import XCTest
@testable import WindsifyMac

final class KarabinerConfigurationTests: XCTestCase {
    private let mapping = #"{"from":{"key_code":"a"},"to":[{"key_code":"b"}]}"#

    private func profile(_ body: String) -> String {
        #"{"profiles":[{"name":"P","selected":true,\#(body)}]}"#
    }

    private func remaps(_ json: String) -> Bool? {
        KarabinerConfigurationRules.remaps(Data(json.utf8))
    }

    func testEmptyAndDefaultConfigurationsDoNotCount() {
        let cases = [
            "{}",
            #"{"profiles":[]}"#,
            #"{"profiles":[{"name":"Default profile","selected":true}]}"#,
            profile(#""virtual_hid_keyboard":{"keyboard_type_v2":"ansi"},"parameters":{"delay_milliseconds_before_open_device":1000}"#),
            profile(#""simple_modifications":[],"complex_modifications":{"parameters":{},"rules":[]},"devices":[]"#),
            // Rows added in the settings window but not filled in.
            profile(#""simple_modifications":[{"from":{},"to":[]},{"from":{"key_code":"a"},"to":[]},{"from":{"key_code":"a"},"to":[{}]},{"from":{},"to":[{"key_code":"b"}]}]"#),
            profile(#""fn_function_keys":[{"from":{"key_code":"f1"},"to":[{"consumer_key_code":"display_brightness_decrement"}]},{"from":{"key_code":"f4"},"to":{"apple_vendor_keyboard_key_code":"spotlight"}}]"#),
            profile(#""complex_modifications":{"rules":[{"enabled":false,"manipulators":[{"type":"basic"}]},{"description":"no manipulators","manipulators":[]},{"enabled":false,"eval_js":"x"}]}"#),
            profile(#""devices":[{"identifiers":{"is_keyboard":true},"manipulate_caps_lock_led":false,"disable_built_in_keyboard_if_exists":true,"fn_function_keys":[{"from":{"key_code":"f1"},"to":{}}]}]"#),
        ]
        for json in cases {
            XCTAssertEqual(remaps(json), false, json)
        }
    }

    func testEveryKindOfRemappingInTheSelectedProfileCounts() {
        let cases = [
            profile(#""simple_modifications":[\#(mapping)]"#),
            profile(#""simple_modifications":{"caps_lock":"escape"}"#),
            profile(#""fn_function_keys":[{"from":{"key_code":"f1"},"to":[{"key_code":"f1"}]}]"#),
            profile(#""fn_function_keys":[{"from":{"key_code":"f1"},"to":[{"consumer_key_code":"mute"}]}]"#),
            profile(#""complex_modifications":{"rules":[{"manipulators":[{"type":"basic"}]}]}"#),
            profile(#""complex_modifications":{"rules":[{"enabled":true,"eval_js":"x"}]}"#),
            profile(#""devices":[{"identifiers":{"is_keyboard":true},"simple_modifications":[\#(mapping)]}]"#),
            profile(#""devices":[{"identifiers":{"is_keyboard":true},"fn_function_keys":[\#(mapping)]}]"#),
            profile(#""devices":[{"identifiers":{"is_keyboard":true},"swap_grave_accent_and_non_us_backslash":true}]"#),
            profile(#""devices":[{"identifiers":{"is_pointing_device":true},"ignore":false,"simple_modifications":[\#(mapping)]}]"#),
            profile(#""ignore_pointing_device_events_by_default":false,"devices":[{"identifiers":{"is_pointing_device":true},"simple_modifications":[\#(mapping)]}]"#),
            // Karabiner falls back to the first profile.
            #"{"profiles":[{"simple_modifications":[\#(mapping)]},{}]}"#,
            "// comment\n" + profile(#""simple_modifications":[\#(mapping)]"#),
        ]
        for json in cases {
            XCTAssertEqual(remaps(json), true, json)
        }
    }

    func testIgnoredDevicesAndUnselectedProfilesDoNotCount() {
        let ignored = [
            #"{"identifiers":{"is_keyboard":true},"ignore":true,"#,
            #"{"identifiers":{"is_pointing_device":true},"#,
            #"{"identifiers":{"is_game_pad":true},"#,
            #"{"identifiers":{"is_consumer":true},"#,
            #"{"identifiers":{"is_keyboard":true,"vendor_id":4176},"#,
        ]
        for start in ignored {
            let json = profile(#""devices":[\#(start)"simple_modifications":[\#(mapping)]}]"#)
            XCTAssertEqual(remaps(json), false, json)
        }
        XCTAssertEqual(remaps(#"{"profiles":[{"simple_modifications":[\#(mapping)]},{"selected":true}]}"#), false)
    }

    func testDataThatIsNotAConfigurationIsUnreadable() {
        let whole = profile(#""simple_modifications":[\#(mapping)]"#)
        for json in ["", "not json", "[]", #"{"profiles":3}"#,
                     String(whole.dropLast(2))] {
            XCTAssertNil(remaps(json), json)
        }
    }

    func testReaderOnlyWarnsForFilesItCannotTrust() throws {
        let remapping = profile(#""simple_modifications":[\#(mapping)]"#)
        let fixture = try Fixture()
        defer { fixture.remove() }
        func fresh() -> Bool {
            fixture.reader().remaps()
        }

        XCTAssertFalse(fresh(), "missing")
        try fixture.write(remapping)
        XCTAssertTrue(fresh(), "positive control")

        try fixture.write("{")
        XCTAssertFalse(fresh(), "malformed")

        let padding = String(repeating: " ", count: KarabinerConfigurationReader.sizeLimit)
        try fixture.write(remapping + padding)
        XCTAssertFalse(fresh(), "oversized")

        try fixture.write(remapping)
        try FileManager.default.setAttributes([.posixPermissions: 0],
                                              ofItemAtPath: fixture.file.path)
        XCTAssertFalse(fresh(), "unreadable")
        try FileManager.default.removeItem(at: fixture.file)

        try FileManager.default.createDirectory(at: fixture.file,
                                                withIntermediateDirectories: false)
        XCTAssertFalse(fresh(), "directory")
        try FileManager.default.removeItem(at: fixture.file)

        XCTAssertEqual(mkfifo(fixture.file.path, 0o600), 0)
        XCTAssertFalse(fresh(), "pipe")
        try FileManager.default.removeItem(at: fixture.file)

        let target = fixture.home.appendingPathComponent("target.json")
        try Data(remapping.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: fixture.file,
                                                   withDestinationURL: target)
        XCTAssertFalse(fresh(), "linked file")

        let folder = fixture.file.deletingLastPathComponent()
        try FileManager.default.removeItem(at: folder)
        let elsewhere = fixture.home.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere,
                                                withIntermediateDirectories: false)
        try Data(remapping.utf8).write(to: elsewhere.appendingPathComponent("karabiner.json"))
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
        XCTAssertTrue(fresh(), "linked folder")
    }

    func testRelativeFolderChainTracksMappingsAndStopsAtTheLinkLimit() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write(profile(#""simple_modifications":[\#(mapping)]"#))
        let target = fixture.home.appendingPathComponent("dotfiles")
        try FileManager.default.moveItem(at: fixture.folder, to: target)
        try fixture.link("../hop0")
        for index in 0..<15 {
            let next = index == 14 ? "dotfiles" : "hop\(index + 1)"
            try fixture.link(next, at: "hop\(index)")
        }
        let monitor = fixture.monitor { [KarabinerRemapMonitor.userServer] }
        try fixture.install()
        XCTAssertTrue(monitor.remaps(processNames: []))
        try fixture.write("{}")
        XCTAssertTrue(monitor.needsRescan)
        XCTAssertFalse(monitor.remaps(processNames: []))
        try fixture.write(profile(#""simple_modifications":[\#(mapping)]"#))
        try FileManager.default.removeItem(at: fixture.folder)
        try fixture.link("../extra")
        try fixture.link("hop0", at: "extra")
        XCTAssertFalse(fixture.reader().remaps())
    }

    func testUnsafeOrBrokenLinksNeverOpenOrSelectSystemMappings() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeSystem(profile(#""simple_modifications":[\#(mapping)]"#))
        try FileManager.default.removeItem(at: fixture.folder)
        try fixture.link("loop", at: "loop")
        try fixture.link("dOcUmEnTs", at: "redirect")
        let home = fixture.home.path
        let protected = [
            "Desktop", "dOcUmEnTs", "Downloads", "Library", "Library/Mobile Documents",
            "Library/CloudStorage", "Library/Containers", "Pictures", "Photos", "Music",
            "Movies", "Archive.photoslibrary", "Archive.musiclibrary", "Archive.imovielibrary",
        ]
        // Populate the fake protected locations so an absent file cannot
        // make a missing policy check pass.
        for name in protected + ["safe"] {
            let folder = fixture.home.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appendingPathComponent("karabiner.json"))
        }
        let paths = (protected + ["Desktop/../safe", "redirect", "loop", "broken"]).map { home + "/" + $0 } + [
            "/mnt/external", "/Network/Server", "/home/other", home + "-other",
            "../Downloads", "../../outside"
        ]
        for target in paths {
            try fixture.link(target)
            let reader = fixture.reader(openFile: { _, _ in
                XCTFail("Unexpected open for \(target)")
                return -1
            })
            XCTAssertFalse(reader.remaps(), target)
            XCTAssertFalse(reader.isMissing, target)
            XCTAssertFalse(reader.needsRescan, target)
            let monitor = fixture.monitor { [KarabinerRemapMonitor.userServer] }
            XCTAssertFalse(monitor.remaps(processNames: []), target)
            try FileManager.default.removeItem(at: fixture.folder)
        }
    }

    func testLinkedConfigRootRescansWhenMissingBecomesUnsafe() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.install()
        let json = profile(#""simple_modifications":[\#(mapping)]"#)
        try fixture.writeSystem(json)
        let config = fixture.home.appendingPathComponent(".config")
        try FileManager.default.removeItem(at: config)
        let monitor = fixture.monitor { [KarabinerRemapMonitor.userServer] }
        XCTAssertTrue(monitor.remaps(processNames: []))
        try fixture.link("Library", at: ".config")
        XCTAssertTrue(monitor.needsRescan)
        XCTAssertFalse(monitor.remaps(processNames: []))
        try FileManager.default.removeItem(at: config)
        try fixture.link("dotfiles", at: ".config")
        let folder = fixture.home.appendingPathComponent("dotfiles/karabiner")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try fixture.write(json)
        XCTAssertTrue(monitor.needsRescan)
        XCTAssertTrue(monitor.remaps(processNames: []))
    }

    func testConfigurationSpellingFollowsVolumeCaseSensitivity() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write(profile(#""simple_modifications":[\#(mapping)]"#))
        let config = fixture.home.appendingPathComponent(".config")
        let capitalized = fixture.home.appendingPathComponent(".Config")
        XCTAssertEqual(rename(config.path, capitalized.path), 0)
        // The same spelling must resolve through the volume's own lookup.
        XCTAssertEqual(fixture.reader().remaps(), access(fixture.file.path, F_OK) == 0)
    }

    func testFolderReplacedAtTheSamePathCannotSupplyMappings() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("{}")
        let replacement = fixture.home.appendingPathComponent("replacement")
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: false)
        let json = profile(#""simple_modifications":[\#(mapping)]"#)
        try Data(json.utf8).write(to: replacement.appendingPathComponent("karabiner.json"))
        let original = fixture.home.appendingPathComponent("original")
        let reader = fixture.reader(openFile: { approved, flags in
            XCTAssertEqual(rename(fixture.folder.path, original.path), 0)
            XCTAssertEqual(rename(replacement.path, fixture.folder.path), 0)
            return open(approved, flags)
        })
        XCTAssertFalse(reader.remaps())
        XCTAssertTrue(fixture.reader().remaps())
    }

    func testChangedLinkAndWrongDescriptorCannotSupplyMappings() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write(profile(#""simple_modifications":[\#(mapping)]"#))
        let target = fixture.home.appendingPathComponent("safe")
        try FileManager.default.moveItem(at: fixture.folder, to: target)
        try fixture.link("../safe")
        let file = target.appendingPathComponent("karabiner.json").path
        var opened = false
        let reader = fixture.reader(openFile: { approved, flags in
            opened = true
            XCTAssertEqual(approved, file)
            XCTAssertNotEqual(flags & O_NOFOLLOW_ANY, 0)
            XCTAssertEqual(unlink(fixture.folder.path), 0)
            XCTAssertEqual(symlink("../Desktop", fixture.folder.path), 0)
            return open(approved, flags)
        })
        XCTAssertFalse(reader.remaps())
        XCTAssertTrue(opened)

        try FileManager.default.removeItem(at: fixture.folder)
        try fixture.link("../safe")
        let other = fixture.home.appendingPathComponent("other.json")
        try FileManager.default.copyItem(atPath: file, toPath: other.path)
        let wrong = fixture.reader(openFile: { _, flags in open(other.path, flags) })
        XCTAssertFalse(wrong.remaps())
        XCTAssertTrue(fixture.reader().remaps())
    }

    func testReaderNoticesChangesWithoutFlappingOnAHalfWrittenFile() throws {
        let remapping = profile(#""simple_modifications":[\#(mapping)]"#)
        let empty = profile(#""simple_modifications":[]"#)
        let fixture = try Fixture()
        defer { fixture.remove() }
        var time: TimeInterval = 100
        let reader = fixture.reader(now: { time })
        XCTAssertFalse(reader.needsRescan, "nothing has been read yet")

        try fixture.write(empty)
        XCTAssertFalse(reader.remaps())
        XCTAssertFalse(reader.needsRescan)
        try fixture.write(remapping)
        XCTAssertTrue(reader.needsRescan)
        XCTAssertTrue(reader.remaps())
        XCTAssertFalse(reader.needsRescan)

        // Still being written: keep the pause however long it keeps changing.
        for length in [10, 20, 30] {
            try fixture.write(String(remapping.prefix(length)))
            XCTAssertTrue(reader.remaps())
            XCTAssertTrue(reader.needsRescan)
            time += 10
        }
        // Two scans close together do not settle it.
        try fixture.write("{")
        XCTAssertTrue(reader.remaps())
        XCTAssertTrue(reader.remaps())
        time += KarabinerConfigurationReader.settleInterval + 10
        XCTAssertFalse(reader.remaps(), "settled as broken: warn only")
        XCTAssertFalse(reader.needsRescan)

        // A broken file never starts a pause.
        try fixture.write("{")
        XCTAssertFalse(reader.remaps())
        try fixture.write(remapping)
        XCTAssertTrue(reader.remaps())

        try FileManager.default.removeItem(at: fixture.file)
        XCTAssertTrue(reader.needsRescan)
        XCTAssertTrue(reader.remaps())
        time += KarabinerConfigurationReader.settleInterval
        XCTAssertFalse(reader.remaps(), "removed")

        try fixture.write(remapping)
        XCTAssertTrue(reader.remaps())
        try fixture.write(empty)
        XCTAssertFalse(reader.remaps(), "a readable change applies at once")

        reader.forget()
        XCTAssertFalse(reader.needsRescan)
    }

    func testVersion16ProcessesBlockOnlyWhileRemapping() throws {
        let rules = ConflictRuleEvaluator(rules: ConflictRules.standard)
        func blocks(_ processes: Set<String>, remapping: Bool,
                    settingsOpen: Bool = false) throws -> Bool {
            let finding = try XCTUnwrap(rules.evaluate(ConflictSnapshot(
                runningApplicationBundleIdentifiers:
                    settingsOpen ? ["org.pqrs.karabiner-elements"] : [],
                runningProcessNames: processes,
                karabinerConfigurationRemaps: remapping
            )).first { $0.id == "app.karabiner-elements" })
            XCTAssertTrue(finding.message.contains("running"))
            return finding.blocksKeyboardTranslation
        }

        for name in ["karabiner-core-service", "karabiner-console-user-server"] {
            XCTAssertTrue(try blocks([name], remapping: true))
            XCTAssertFalse(try blocks([name], remapping: false))
            XCTAssertFalse(try blocks([name], remapping: false, settingsOpen: true))
        }
        // Older versions are as protected as before.
        for name in ["karabiner_grabber", "karabiner_console_user_server"] {
            XCTAssertTrue(try blocks([name], remapping: false))
            XCTAssertTrue(try blocks([name, "karabiner-core-service"], remapping: false))
        }
        XCTAssertTrue(try blocks([], remapping: false, settingsOpen: true))
    }

    func testUserConfigurationCountsOnlyWithTheUsersConsoleServer() throws {
        let remapping = profile(#""simple_modifications":[\#(mapping)]"#)
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write(remapping)
        var mine: Set<String> = []
        let monitor = fixture.monitor { mine }
        let core = KarabinerRemapMonitor.coreService
        let server = KarabinerRemapMonitor.userServer

        XCTAssertFalse(monitor.remaps(processNames: [core]), "core service alone")
        // Another user's console server is in the full list, not in this one.
        XCTAssertFalse(monitor.remaps(processNames: [core, server]))
        mine = [server]
        XCTAssertTrue(monitor.remaps(processNames: [core, server]))
    }

    func testSystemConfigurationAppliesWithoutAUserServerOrUserFile() throws {
        let remapping = profile(#""simple_modifications":[\#(mapping)]"#)
        let empty = profile(#""simple_modifications":[]"#)
        let fixture = try Fixture()
        defer { fixture.remove() }
        var mine: Set<String> = []
        let monitor = fixture.monitor { mine }
        let core = KarabinerRemapMonitor.coreService

        try fixture.writeSystem(remapping)
        XCTAssertTrue(monitor.remaps(processNames: [core]))
        XCTAssertFalse(monitor.remaps(processNames: []), "nothing runs")

        mine = [KarabinerRemapMonitor.userServer]
        XCTAssertTrue(monitor.remaps(processNames: [core]), "no user file")
        try fixture.write(empty)
        XCTAssertFalse(monitor.remaps(processNames: [core]), "user file wins")
        try fixture.write("{")
        XCTAssertFalse(monitor.remaps(processNames: [core]), "unreadable user file")
    }

    func testHealthCheckNoticesTheUserServerAndFileChanges() throws {
        let remapping = profile(#""simple_modifications":[\#(mapping)]"#)
        let fixture = try Fixture()
        defer { fixture.remove() }
        var mine: Set<String> = []
        let monitor = fixture.monitor { mine }
        let core: Set<String> = [KarabinerRemapMonitor.coreService]
        XCTAssertFalse(monitor.needsRescan, "no scan yet")
        XCTAssertFalse(monitor.remaps(processNames: core))

        mine = [KarabinerRemapMonitor.userServer]
        XCTAssertFalse(monitor.needsRescan, "Karabiner is not installed")
        try fixture.install()
        XCTAssertTrue(monitor.needsRescan, "server started")
        XCTAssertFalse(monitor.remaps(processNames: core))
        XCTAssertFalse(monitor.needsRescan)

        try fixture.write(remapping)
        XCTAssertTrue(monitor.needsRescan, "user file appeared")
        XCTAssertTrue(monitor.remaps(processNames: core))
        mine = []
        XCTAssertTrue(monitor.needsRescan, "server stopped")
        XCTAssertFalse(monitor.remaps(processNames: core))

        try fixture.writeSystem(remapping)
        XCTAssertTrue(monitor.needsRescan, "system file appeared")
    }

    func testScanAndHealthCheckUseTheMonitor() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.install()
        try fixture.write(profile(#""simple_modifications":[\#(mapping)]"#))
        var mine: Set<String> = []
        let diagnostics = ConflictDiagnostics(snapshotProvider: SystemConflictSnapshotProvider(
            homeDirectory: fixture.home,
            hostIdentifierOverride: "test-host",
            connectedKeyboardsOverride: [],
            globalDomainOverride: [:],
            commandRunner: { _, _ in nil },
            processNamesOverride: [KarabinerRemapMonitor.coreService],
            karabiner: fixture.monitor { mine }
        ))
        func blocks() -> Bool {
            diagnostics.scan().contains {
                $0.id == "app.karabiner-elements" && $0.blocksKeyboardTranslation
            }
        }

        XCTAssertFalse(blocks())
        mine = [KarabinerRemapMonitor.userServer]
        XCTAssertTrue(diagnostics.configurationChanged())
        XCTAssertTrue(blocks())
    }

    func testVersion17LayoutCountsButtonMappingsOnSeizedDevices() throws {
        func device(_ identifiers: String, _ buttons: String) -> String {
            profile(#""devices":[{"identifiers":\#(identifiers),\#(buttons)}]"#)
        }
        let keyboard = #"{"is_keyboard":true,"vendor_id":1133}"#
        let mouse = #"{"is_pointing_device":true,"vendor_id":1133}"#
        let mapped = #""logitech_hidpp":{"buttons":[{"control_id":82,"enabled":true,"to":[{"key_code":"mission_control"}]}]}"#

        XCTAssertEqual(remaps(device(keyboard, mapped)), true)
        XCTAssertEqual(remaps(device(mouse, #""ignore":false,\#(mapped)"#)), true)
        XCTAssertEqual(remaps(device(mouse, mapped)), false, "ignored by default")
        for buttons in [
            #""logitech_hidpp":{}"#,
            #""logitech_hidpp":{"buttons":[]}"#,
            #""logitech_hidpp":{"buttons":[{"control_id":82,"enabled":false,"to":[{"key_code":"a"}]}]}"#,
            #""logitech_hidpp":{"buttons":[{"control_id":82,"to":[]}]}"#,
        ] {
            XCTAssertEqual(remaps(device(keyboard, buttons)), false, buttons)
        }

        // A clean version 17 install: the support folder holds only what the
        // core service copies there, and the helper apps live in the app.
        let fixture = try Fixture()
        defer { fixture.remove() }
        var mine: Set<String> = []
        let monitor = fixture.monitor { mine }
        let core: Set<String> = [KarabinerRemapMonitor.coreService]
        try fixture.write(device(keyboard, mapped))
        XCTAssertFalse(monitor.remaps(processNames: core))
        try fixture.install()
        try Data("{}".utf8).write(to: fixture.system.appendingPathComponent(
            "Karabiner-Elements/localizations.json"))
        mine = [KarabinerRemapMonitor.userServer]
        XCTAssertTrue(monitor.needsRescan)
        XCTAssertTrue(monitor.remaps(processNames: core))
    }

    func testOwnProcessListingFindsThisProcess() {
        let names = CurrentUserProcesses.names()
        XCTAssertTrue(names.contains(ProcessInfo.processInfo.processName.lowercased()))
        XCTAssertFalse(names.contains("launchd"), "root processes are excluded")
    }

    private struct Fixture {
        let home: URL
        let file: URL

        init() throws {
            home = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
                .appendingPathComponent(UUID().uuidString)
            file = home.appendingPathComponent(".config/karabiner/karabiner.json")
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        }

        var system: URL { home.appendingPathComponent("system") }

        var folder: URL { file.deletingLastPathComponent() }

        func link(_ target: String, at name: String? = nil) throws {
            let location = name.map { home.appendingPathComponent($0) } ?? folder
            try FileManager.default.createSymbolicLink(
                atPath: location.path, withDestinationPath: target)
        }

        func reader(
            openFile: @escaping (String, Int32) -> Int32 = { open($0, $1) },
            now: @escaping () -> TimeInterval = { 0 }
        ) -> KarabinerConfigurationReader {
            KarabinerConfigurationReader(
                directory: home, path: ".config/karabiner/karabiner.json",
                openFile: openFile, now: now)
        }

        func monitor(
            userProcessNames: @escaping () -> Set<String>
        ) -> KarabinerRemapMonitor {
            KarabinerRemapMonitor(homeDirectory: home, systemDirectory: system,
                                  userProcessNames: userProcessNames)
        }

        func install() throws {
            try FileManager.default.createDirectory(
                at: system.appendingPathComponent("Karabiner-Elements"),
                withIntermediateDirectories: true)
        }

        func write(_ text: String) throws {
            // Atomic, so every write is a new file with its own identity.
            try Data(text.utf8).write(to: file, options: .atomic)
        }

        func writeSystem(_ text: String) throws {
            let folder = system.appendingPathComponent("config")
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(
                to: folder.appendingPathComponent("karabiner.json"), options: .atomic)
        }

        func remove() {
            try? FileManager.default.removeItem(at: home)
        }
    }
}
