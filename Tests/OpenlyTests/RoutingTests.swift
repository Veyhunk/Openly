import AppKit
import AVFoundation
import Carbon
import Foundation

@MainActor final class RoutingTests {
    func testConfigurationScopes() throws {
        typealias Fields = ConfigurationScope.Fields
        func fixture(_ value: String) -> Fields {
            ["version": 1, "closeWindowBehavior": value, "lastBrowserAppID": value,
             "routing": ["order": value, "tools": [value]] as Fields,
             "clipboard": ["cleanup": value, "rules": [value], "commandDirectory": value] as Fields,
             "startup": ["duration": value, "noticeSounds": ["shift": value], "shiftAction": ["path": value]] as Fields]
        }
        let source = fixture("source")
        let local = fixture("local")
        for scope in ConfigurationScope.allCases {
            let bytes = try scope.export(source)
            let doc = try JSONSerialization.jsonObject(with: bytes) as! Fields
            let exported = doc["settings"] as! Fields
            let general = scope == .general
            XCTAssertEqual(exported["lastBrowserAppID"] == nil, general)
            XCTAssertEqual((exported["clipboard"] as! Fields)["rules"] == nil, general)
            XCTAssertEqual((exported["startup"] as! Fields)["shiftAction"] == nil, general)
            let merged = try JSONSerialization.jsonObject(with: scope.merged(doc, over: local)) as! Fields
            XCTAssertEqual(merged["closeWindowBehavior"] as? String, general ? "source" : "local")
            XCTAssertEqual(merged["lastBrowserAppID"] as? String, general ? "local" : "source")
            XCTAssertEqual((merged["routing"] as! Fields)["tools"] as? [String], [general ? "local" : "source"])
            XCTAssertEqual((merged["clipboard"] as! Fields)["cleanup"] as? String, general ? "source" : "local")
            let startup = merged["startup"] as! Fields
            XCTAssertEqual((startup["noticeSounds"] as! Fields)["shift"] as? String, general ? "source" : "local")
            var mixed = doc
            var fields = exported
            fields[general ? "associations" : "dockIconVisible"] = true
            mixed["settings"] = fields
            XCTAssertThrowsError(try scope.merged(mixed, over: local))
        }
    }

    func testStartupSounds() throws {
        var prefs = MonitorPreferences()
        var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs)) as! ConfigurationScope.Fields
        fields.removeValue(forKey: "noticeSounds")
        let old = try JSONDecoder().decode(MonitorPreferences.self, from: JSONSerialization.data(withJSONObject: fields))
        XCTAssertEqual(old, prefs)
        XCTAssertNil(old.noticeSounds.selection(for: .start))
        prefs.noticeSounds.enabled = true
        prefs.noticeSounds.timeout = ""
        XCTAssertEqual(prefs.noticeSounds.selection(for: .start), "Pop.aiff")
        XCTAssertEqual(prefs.noticeSounds.selection(for: .shift), "Glass.aiff")
        XCTAssertNil(prefs.noticeSounds.selection(for: .timeout))
        let restored = try JSONDecoder().decode(MonitorPreferences.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(restored, prefs)
        let sounds = StartupSound.discover()
        XCTAssertEqual(Set(sounds.map(\.id)).count, sounds.count)
        XCTAssertTrue(sounds.contains { $0.id == "Glass.aiff" && $0.matches("glass") && $0.matches("提醒") })
        XCTAssertNil(StartupSound.resolve("", in: sounds))
        XCTAssertEqual(StartupSound.resolve("missing", in: sounds)?.group, "系统提醒音")
        for sound in sounds {
            let player = try AVAudioPlayer(contentsOf: sound.url)
            XCTAssertTrue(player.duration > 0)
        }
        print("可用系统音效共 \(sounds.count) 个")
    }

    func testSlowAudioDoesNotBlockShiftSampling() async throws {
        let (starts, signal) = AsyncStream<ContinuousClock.Instant>.makeStream()
        let service = StartupSoundService { _ in
            signal.yield(.now)
            Thread.sleep(forTimeInterval: 0.65)
            throw CocoaError(.fileReadUnknown)
        }
        let first = service.play("Pop.aiff")
        let completion = Task {
            await first.value
            signal.finish()
        }
        var iterator = starts.makeAsyncIterator()
        guard let start = await iterator.next() else { fatalError("Missing audio request") }
        var previous = start
        var samples = 0
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            let now = ContinuousClock.now
            XCTAssertTrue(previous.duration(to: now) < .milliseconds(500))
            previous = now
            samples += 1
        } while start.duration(to: previous) < .milliseconds(650)
        await completion.value
        XCTAssertTrue(samples > 1)
        await service.play(nil).value
        print("模拟音频启动 650 ms，主线程完成 \(samples) 次采样")
    }

    func testStartupKey() throws {
        XCTAssertNil(StartupKey(code: 57))
        XCTAssertNil(StartupKey(code: 63))
        XCTAssertNil(StartupKey(code: 65535))
        XCTAssertEqual(StartupKey(code: 60), .shift)
        XCTAssertEqual(StartupKey(code: 61)?.environmentValue, "flag-524288")
        XCTAssertEqual(StartupKey(code: 62)?.environmentValue, "flag-262144")
        XCTAssertEqual(StartupKey(code: 54)?.environmentValue, "flag-1048576")
        XCTAssertEqual(StartupKey(code: 0)?.environmentValue, "key-0")
        XCTAssertEqual(StartupKey(code: 49)?.name, "空格")
        var settings = MonitorPreferences()
        XCTAssertEqual(settings.triggerKey, .shift)
        settings.triggerKey = StartupKey(code: 12)!
        settings.timeoutAction = ScriptAction(enabled: true, path: "/tmp/test.app", arguments: " --slow")
        settings.duration = 0
        settings.triggerHoldDuration = 7
        XCTAssertTrue(settings.holdFitsListeningWindow)
        let countdown = StartupKeyTest(settings)
        XCTAssertEqual(countdown.duration, 5)
        XCTAssertFalse(countdown.listening)
        settings.duration = 6
        XCTAssertFalse(settings.holdFitsListeningWindow)
        settings.duration = 7
        XCTAssertFalse(settings.holdFitsListeningWindow)
        settings.duration = 10
        XCTAssertTrue(settings.holdFitsListeningWindow)
        XCTAssertEqual(StartupKeyTest(settings).duration, 7)
        settings.triggerHoldDuration = 1
        XCTAssertEqual(StartupKeyTest(settings).duration, 5)
        settings.timeoutAction.enabled = false
        XCTAssertEqual(StartupKeyTest(settings).duration, 1)
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(MonitorPreferences.self, from: data), settings)
    }

    func testScreenContentProtection() throws {
        var settings = MonitorPreferences()
        XCTAssertFalse(settings.screenContentProtection)
        settings.screenContentProtection = true
        XCTAssertFalse(settings.protectsScreen)
        settings.listeningEnabled = true
        XCTAssertTrue(settings.automaticListening)
        XCTAssertTrue(settings.protectsScreen)
        settings.timeoutAction = ScriptAction(enabled: true, path: "/tmp/Countdown.app", arguments: " --slow")
        settings.duration = 0
        XCTAssertFalse(settings.waitsForCountdown)
        settings.unlockEnabled = true
        XCTAssertTrue(settings.waitsForCountdown)
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(MonitorPreferences.self, from: data), settings)
        settings.timeoutAction.arguments = "--slow-test"
        XCTAssertTrue(settings.waitsForCountdown)
        settings.timeoutAction.arguments = "--slow-extra"
        XCTAssertFalse(settings.waitsForCountdown)
        settings.timeoutAction.arguments = "--slow"
        settings.duration = 5
        XCTAssertFalse(settings.waitsForCountdown)
        settings.duration = 0
        settings.timeoutAction.enabled = false
        XCTAssertFalse(settings.waitsForCountdown)
        settings.timeoutAction.enabled = true
        settings.screenContentProtection = false
        XCTAssertFalse(settings.waitsForCountdown)
    }

    func testStartupScreenActions() throws {
        var settings = MonitorPreferences()
        settings.duration = 0
        settings.listeningEnabled = true
        settings.unlockEnabled = true
        settings.timeoutAction = ScriptAction(enabled: true, path: "/tmp/timeout.sh")
        let data = try JSONEncoder().encode(settings)
        var legacy = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        for key in ["lockAction", "unlockAction", "stopLockScriptOnUnlock", "screenContentProtection", "triggerKey"] {
            legacy.removeValue(forKey: key)
        }
        let old = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertEqual(try JSONDecoder().decode(MonitorPreferences.self, from: old), settings)

        settings.unlockEnabled = false
        settings.lockAction = ScriptAction(enabled: true, path: "/tmp/lock.sh", arguments: "--solid")
        settings.stopLockScriptOnUnlock = true
        XCTAssertTrue(settings.automaticListening)
        XCTAssertTrue(settings.managedLockScript)
        settings.lockAction.path = "/tmp/Example.app"
        XCTAssertFalse(settings.managedLockScript)
        settings.lockAction.enabled = false
        settings.unlockAction = ScriptAction(enabled: true, path: "/tmp/unlock.sh", arguments: "stop")
        XCTAssertTrue(settings.automaticListening)
        let saved = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(MonitorPreferences.self, from: saved), settings)

        func sequence(_ preferences: MonitorPreferences) -> [String] {
            var events: [String] = []
            preferences.handleUnlock {
                events.append($0.path)
            } beginListening: {
                events.append(preferences.duration == 0 ? preferences.timeoutAction.path : "listen")
            }
            return events
        }
        XCTAssertEqual(sequence(settings), ["/tmp/unlock.sh"])
        settings.unlockEnabled = true
        XCTAssertEqual(sequence(settings), ["/tmp/unlock.sh", "/tmp/timeout.sh"])
        settings.duration = 5
        XCTAssertEqual(sequence(settings), ["/tmp/unlock.sh", "listen"])
        settings.unlockAction.enabled = false
        XCTAssertEqual(sequence(settings), ["listen"])
        settings.unlockAction.enabled = true
        settings.listeningEnabled = false
        XCTAssertFalse(settings.automaticListening)
        XCTAssertEqual(sequence(settings), [])
    }

    func testStartupUnlock() {
        func session(_ uid: uid_t, foreground: Bool = true, locked: Bool = false) -> StartupSession {
            StartupSession([
                kCGSessionUserIDKey as String: uid,
                kCGSessionOnConsoleKey as String: foreground,
                "CGSSessionScreenIsLocked": locked
            ])
        }

        let current = session(getuid())
        let other = session(getuid() &+ 1)
        let locked = session(getuid(), locked: true)
        var tracker = StartupUnlockTracker()
        XCTAssertFalse(tracker.lock(in: other))
        XCTAssertFalse(tracker.unlock(in: current))
        XCTAssertTrue(tracker.lock(in: locked))
        XCTAssertFalse(tracker.lock(in: locked))
        XCTAssertFalse(tracker.unlock(in: other))
        XCTAssertFalse(tracker.unlock(in: session(getuid(), foreground: false)))
        XCTAssertFalse(tracker.unlock(in: StartupSession(nil)))
        XCTAssertFalse(tracker.unlock(in: locked))
        XCTAssertTrue(tracker.unlock(in: current))
        XCTAssertFalse(tracker.unlock(in: current))
        tracker.lock(in: locked)
        XCTAssertTrue(tracker.unlock(in: current))
    }

    func testStartupAccountReturn() {
        let current = StartupSession([
            kCGSessionUserIDKey as String: getuid(),
            kCGSessionOnConsoleKey as String: true
        ])
        let locked = StartupSession([
            kCGSessionUserIDKey as String: getuid(),
            kCGSessionOnConsoleKey as String: true,
            "CGSSessionScreenIsLocked": true
        ])
        var tracker = StartupUnlockTracker()
        tracker.returnToConsole()
        XCTAssertFalse(tracker.unlock(in: current))
        tracker.lock(in: locked)
        tracker.leave()
        XCTAssertFalse(tracker.unlock(in: current))
        tracker.returnToConsole()
        XCTAssertFalse(tracker.unlock(in: StartupSession(nil)))
        XCTAssertFalse(tracker.unlock(in: locked))
        XCTAssertTrue(tracker.unlock(in: current))
        tracker.returnToConsole()
        XCTAssertFalse(tracker.unlock(in: current))

        tracker.leave()
        tracker.returnToConsole()
        tracker.leave()
        XCTAssertFalse(tracker.unlock(in: current))
        tracker.returnToConsole()
        XCTAssertTrue(tracker.unlock(in: current))
        XCTAssertFalse(tracker.unlock(in: current))
    }

    func testOpeningPermissionAssessment() {
        func evaluate(_ option: RouteOption, chromium: Bool = true, accessibility: Bool = true,
                      automation: Bool = true, profiles: BrowserProfileAccessState = .available,
                      bridge: Bool = true) -> RouteOpenAssessment {
            RouteOpenAssessment.evaluate(option: option, chromium: chromium, accessibility: accessibility,
                                         automationReady: automation, profileAccess: profiles, bridgeReady: bridge,
                                         nativeNewWindow: false)
        }
        XCTAssertFalse(evaluate(.standard, accessibility: false, automation: false, profiles: .denied, bridge: false).needsConfirmation)
        let profile = RouteOption(id: "profile", section: "", title: "", mode: "default")
        XCTAssertTrue(evaluate(profile, profiles: .denied).needsConfirmation)
        XCTAssertFalse(evaluate(profile, profiles: .denied).mayFail)
        XCTAssertFalse(evaluate(profile, accessibility: false, automation: false, bridge: false).needsConfirmation)
        let temporary = RouteOption(id: "temporary", section: "", title: "", mode: "temporary")
        XCTAssertFalse(evaluate(temporary, accessibility: false, profiles: .denied).needsConfirmation)
        let fallback = RouteOption(id: "ax", section: "", title: "", mode: "browserAXWindow")
        XCTAssertTrue(evaluate(fallback).needsConfirmation)
        XCTAssertFalse(evaluate(fallback).mayFail)
        XCTAssertTrue(evaluate(fallback, accessibility: false).mayFail)
        let native = RouteOption(id: "native", section: "", title: "", mode: "window",
                                 scriptWindow: .init(id: 1, title: "Test", processID: -1))
        XCTAssertTrue(evaluate(native, automation: false).mayFail)
        XCTAssertFalse(evaluate(native, accessibility: false).needsConfirmation)
        let extensionWindow = RouteOption(id: "extension", section: "", title: "", mode: "browserWindow", browserWindowID: 1)
        XCTAssertTrue(evaluate(extensionWindow, bridge: false).mayFail)
        XCTAssertTrue(evaluate(extensionWindow, bridge: false).needsConfirmation)
        XCTAssertFalse(evaluate(extensionWindow).mayFail)
        XCTAssertFalse(evaluate(extensionWindow, accessibility: false, automation: false).needsConfirmation)
    }

    func testTrialOpeningPreservesRequestsAndCounts() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let previousState = ProcessInfo.processInfo.environment["OPENLY_STATE_DIR"]
        let advanced = OpenlyPreferences.advancedRoutingMode
        setenv("OPENLY_STATE_DIR", folder.path, 1)
        OpenlyPreferences.advancedRoutingMode = true
        defer {
            OpenlyPreferences.advancedRoutingMode = advanced
            if let previousState { setenv("OPENLY_STATE_DIR", previousState, 1) } else { unsetenv("OPENLY_STATE_DIR") }
            try? FileManager.default.removeItem(at: folder)
        }
        let bundle = folder.appendingPathComponent("Fixture.app")
        let contents = bundle.appendingPathComponent("Contents")
        let binaries = contents.appendingPathComponent("MacOS")
        try FileManager.default.createDirectory(at: binaries, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: binaries.appendingPathComponent("runner").path, withDestinationPath: "/usr/bin/true")
        let info = ["CFBundleIdentifier": "org.openly.test-fixture", "CFBundleExecutable": "runner", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let app = AppInfo(id: "com.google.Chrome", name: "Fixture", path: bundle.path, version: nil,
                          isSystemApp: false, supportedExtensions: ["openlysample"], iconPath: nil)
        var state = LocalState()
        state.apps = [app]
        try StateFiles.write(state)
        let model = RouterModel()
        model.enqueue([folder.appendingPathComponent("first.openlysample"), folder.appendingPathComponent("second.openlysample")], explicitlyRequested: true)
        let original = model.items
        model.setOpeningCount(3, for: original[0])
        model.select(original[0])
        let option = RouteOption(id: "profile", section: "", title: "", mode: "default")
        model.choose(option, app: app)
        XCTAssertFalse(model.busy)
        model.trySelectedOpening()
        while model.busy { await Task.yield() }
        XCTAssertEqual(model.items, original)
        XCTAssertEqual(model.openingCount(for: original[0]), 3)
        XCTAssertTrue(model.trialResult?.contains("试开请求已提交") == true)
        model.remove([original[1]])
        let unavailable = RouteOption(id: "unavailable", section: "", title: "", mode: "window",
                                      scriptWindow: .init(id: 1, title: "Gone", processID: -1))
        model.choose(unavailable, app: app)
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.selectedAssessment.mayFail)
        model.trySelectedOpening()
        while model.busy { await Task.yield() }
        XCTAssertEqual(model.items, [original[0]])
        XCTAssertEqual(model.openingCount(for: original[0]), 3)
        XCTAssertTrue(model.trialResult?.contains("试开未全部完成") == true)
        model.cancelAll()
    }

    func testBrowserExtensionVersionComparison() throws {
        XCTAssertTrue(BrowserExtensionVersion("1.9.0")! < BrowserExtensionVersion("1.10.0")!)
        XCTAssertEqual(BrowserExtensionVersion("1.1"), BrowserExtensionVersion("1.1.0"))
        XCTAssertNil(BrowserExtensionVersion("1..0"))
        XCTAssertNil(BrowserExtensionVersion("1.65536"))
        let oldSnapshot = try JSONDecoder().decode(BrowserSnapshot.self, from: Data(#"{"windows":[],"groups":[]}"#.utf8))
        XCTAssertNil(oldSnapshot.extensionVersion)
    }

    func testClipboardPortalMergeWithOptionalDeduplication() {
        let first = "https://example.org/first"
        let second = "https://example.org/second"
        let existing = PortalDestination.groups(in: first)
        let incoming = PortalDestination.groups(in: "\(first) \(second) \(first)", deduplicate: false)
        XCTAssertEqual(incoming.first?.map(\.displayText), [first, second, first])
        let unique = PortalDestination.merged(existing, with: incoming, deduplicate: true)
        XCTAssertEqual(unique.first?.map(\.displayText), [first, second])
        let all = PortalDestination.merged(existing, with: incoming, deduplicate: false)
        XCTAssertEqual(all.first?.map(\.displayText), [first, first, second, first])
        let counted = PortalDestination.countedAddresses(all.first ?? [])
        XCTAssertEqual(counted.map { $0.destination.displayText }, [first, second])
        XCTAssertEqual(counted.map { $0.count }, [3, 1])
        let commands = CommandRecognizer.commands(in: "```sh\npwd\n```\n```sh\npwd\n```",
                                                  allowlist: ["pwd"], deduplicate: false)
        XCTAssertEqual(commands, ["pwd", "pwd"])
    }

    func testClipboardRecognitionRetainsFileAndCommand() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("key")
        try Data().write(to: file)
        let command = "ssh -i '\(file.path)' example.org"
        let groups = PortalDestination.groups(in: command, allowlist: ["ssh"])
        XCTAssertTrue(groups.flatMap { $0 }.contains { $0.kind == .file && $0.url?.path == file.path })
        XCTAssertTrue(groups.flatMap { $0 }.contains { $0.kind == .command && $0.displayText == command })
    }

    func testClipboardCommandsRespectCodeFencePreference() {
        let text = ["```text", "uname -s", "```", "~~~example", "uptime", "unknown-command", "~~~",
                    "```sh", "uname -r", "```", "uname -m"].joined(separator: "\n")
        let allowlist = ["uname", "uptime"]
        XCTAssertEqual(CommandRecognizer.commands(in: text, allowlist: allowlist),
                       ["uname -s", "uptime", "uname -r", "uname -m"])
        let groups = PortalDestination.groups(in: text, allowlist: allowlist, shellFencesOnly: true)
        XCTAssertEqual(groups.flatMap { $0 }.filter { $0.kind == .command }.map(\.displayText),
                       ["uname -r", "uname -m"])
    }

    func testCommonInformationMaskKeepsPasswordFieldFormatting() {
        let samples = [
            ("pwd: demo", "pwd: ******"),
            ("pwd demo", "pwd ******"),
            (#"pwd:"demo phrase""#, #"pwd:"******""#),
            (#"{"pwd":"a\"b","next":1}"#, #"{"pwd":"******","next":1}"#),
            ("PASSWORD='demo phrase'", "PASSWORD='******'"),
            ("密码：demo", "密码：******"),
            ("new_pwd: value\npwd :\npwd: \"\"", "new_pwd: value\npwd :\npwd: \"\"")
        ]
        for (input, expected) in samples {
            XCTAssertEqual(CommonInformationMask.mask(input), expected)
            XCTAssertEqual(CommonInformationMask.mask(expected), expected)
        }
    }

    func testCommonInformationMaskRecognizesIdentifiersAndIPAddresses() {
        let input = "手机 +86 138-0000-0000，身份证 99000020000101001X，IP 192.0.2.14:8080 / [2001:db8::1]:443 / ::ffff:192.0.2.14。"
        XCTAssertEqual(CommonInformationMask.mask(input),
                       "手机 +86 13xxxxxxxxx，身份证 <身份证>，IP <IPv4>:8080 / [<IPv6>]:443 / <IPv6>。")
        let nonmatches = "1.2.3 1.2.3.4.5 999.0.2.14 12:34:56 9913800000000"
        XCTAssertEqual(CommonInformationMask.mask(nonmatches), nonmatches)
    }

    func testCommonInformationMaskUsesIndependentSavedStrategies() throws {
        var settings = InformationMaskSettings()
        settings[.phone] = .init(enabled: false, strategy: .prefix)
        settings[.identity] = .init(strategy: .edges)
        settings[.password] = .init(strategy: .length)
        settings[.ipv4] = .init(strategy: .network)
        settings[.ipv6] = .init(enabled: false, strategy: .network)
        let decoded = try JSONDecoder().decode(InformationMaskSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(settings, decoded)
        let input = "13800000000 350099200001011234 pwd: demo123, 192.0.2.14, ::ffff:192.0.2.14"
        let expected = "13800000000 3500xxxxxxxxxx1234 pwd: *******, 192.0.x.x, ::ffff:192.0.2.14"
        XCTAssertEqual(CommonInformationMask.mask(input, settings: decoded), expected)
        XCTAssertEqual(CommonInformationMask.mask(expected, settings: decoded), expected)
        XCTAssertEqual(settings.preview(.ipv6), "2001:db8:xxxx:xxxx:xxxx:xxxx:xxxx:xxxx")
    }

    func testClipboardReplacementKeepsPriorityAfterJSONRoundTrip() throws {
        let rules = [
            ClipboardRule(keyword: "key", mode: .fixed, value: "short"),
            ClipboardRule(keyword: "key123", mode: .fixed, value: "long")
        ]
        let decoded = try JSONDecoder().decode([ClipboardRule].self, from: JSONEncoder().encode(rules))
        let result = RuleProcessor.transform("key123 key", rules: decoded)
        XCTAssertEqual(result.output, "long short")
        XCTAssertNil(result.error)
    }

    func testNormalizationAndInvalidTypes() {
        XCTAssertEqual(RoutingRules.normalize(" .PDF \n"), "pdf")
        XCTAssertNil(RoutingRules.typeID("../foo"))
        XCTAssertNil(RoutingRules.typeID("*"))
    }
    func testAliasesAreOneWriteAndKeepScope() {
        let plan = RoutingRules.plan(["jpg", ".JPEG", "jpg"], target: "example.app") { _ in "old.app" }
        XCTAssertEqual(plan.count, 1)
        XCTAssertTrue(plan[0].extensions.contains("jpg"))
        XCTAssertTrue(plan[0].extensions.contains("jpeg"))
        XCTAssertEqual(plan[0].previousAppID, "old.app")
    }
    func testRecoveryPreservesExternalChanges() {
        let record = AssociationRecord(id: "public.text", extensions: ["txt"], previousAppID: "old", targetAppID: "openly")
        XCTAssertEqual(RoutingRules.recoveryTarget(record: record, current: "openly"), "old")
        XCTAssertEqual(RoutingRules.recoveryTarget(record: record, current: "new"), "new")
        XCTAssertNil(RoutingRules.recoveryTarget(record: record, current: nil))
    }
    func testVersionedImportAndLegacyCompatibility() throws {
        let legacy = Data(#"{"version":"1.0","exportDate":"2026-01-01","associations":[{"extensions":["pdf"],"bundleID":"example"}]}"#.utf8)
        let config = try JSONDecoder().decode(BackupConfig.self, from: legacy)
        XCTAssertNoThrow(try RoutingRules.validate(config))
        XCTAssertNil(config.associations[0].takeover)
        var future = config; future.version = "99.0"
        XCTAssertThrowsError(try RoutingRules.validate(future))
    }
    func testSnapshotRoundTrip() throws {
        var value = LocalState()
        value.records = [.init(id: "scheme:https", extensions: [], previousAppID: "browser", targetAppID: RoutingRules.managerID)]
        let copy = try JSONDecoder().decode(LocalState.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(copy.records[0].previousAppID, "browser")
    }
    func testDefaultAppPriorityPreservesExistingPreferences() throws {
        let saved = Data(#"{"autoGroup":true,"createGroupOnDrop":false,"order":"使用次数","rememberCustom":false,"editArguments":false,"layout":"横向","tools":[]}"#.utf8)
        var preferences = try JSONDecoder().decode(RoutingPreferences.self, from: saved)
        XCTAssertTrue(preferences.prioritizeDefaultApp)
        XCTAssertTrue(preferences.mergeIdenticalRequests)
        XCTAssertTrue(preferences.autoGroup)
        XCTAssertEqual(preferences.order, .frequency)
        preferences.prioritizeDefaultApp = false
        preferences.mergeIdenticalRequests = false
        let restored = try JSONDecoder().decode(RoutingPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(restored, preferences)
        XCTAssertFalse(restored.prioritizeDefaultApp)
        XCTAssertFalse(restored.mergeIdenticalRequests)
    }
    func testBrowserAutomationTargetsTheExactWindowAndPreservesURL() throws {
        let target = ScriptBrowserWindow(id: 42, title: "Current tab", processID: getpid())
        let url = URL(string: "https://example.com/?q=%22quoted%22&x=two")!
        for (id, propertyCode) in [(BrowserAutomation.safariID, AEKeyword(0x7055524C)), ("com.google.Chrome", AEKeyword(0x55524C20))] {
            let event = BrowserAutomation.makeTabEvent(url, in: target, appID: id)
            XCTAssertEqual(event.eventID, AEEventID(kAECreateElement))
            let properties = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))
            XCTAssertEqual(properties?.forKeyword(propertyCode)?.stringValue, url.absoluteString)
            let location = event.paramDescriptor(forKeyword: AEKeyword(keyAEInsertHere))
            XCTAssertEqual(location?.descriptorType, typeInsertionLoc)
            let window = location?.forKeyword(AEKeyword(keyAEObject))
            XCTAssertEqual(window?.descriptorType, typeObjectSpecifier)
            let identifier = window?.forKeyword(AEKeyword(keyAEKeyData))
            if id == BrowserAutomation.safariID {
                XCTAssertEqual(identifier?.descriptorType, typeSInt32)
                XCTAssertEqual(identifier?.int32Value, target.id)
            } else {
                XCTAssertEqual(identifier?.descriptorType, typeUnicodeText)
                XCTAssertEqual(identifier?.stringValue, String(target.id))
            }
            let address = id == BrowserAutomation.safariID
                ? NSAppleEventDescriptor(bundleIdentifier: id)
                : NSAppleEventDescriptor(processIdentifier: target.processID)
            XCTAssertEqual(event.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr)), address)
        }
    }

    func testTemporaryBrowserArgumentsDoNotReusePersonalProfile() {
        let url = URL(string: "https://example.com/a?q=hello%20world")!
        let args = BrowserService.arguments(profile: "Profile 2", mode: "temporary", urls: [url], temporaryDirectory: URL(fileURLWithPath: "/tmp/Openly-test"))
        XCTAssertEqual(args, ["--user-data-dir=/tmp/Openly-test", "--new-window", url.absoluteString])
        XCTAssertFalse(args.contains { $0.hasPrefix("--profile-directory") })
    }
    func testBrowserArgumentsKeepURLAsSingleArgument() {
        let url = URL(string: "https://example.com/?q=%24%28touch%20bad%29")!
        let args = BrowserService.arguments(profile: "Profile 1", mode: "incognito", urls: [url])
        XCTAssertEqual(args.count, 3)
        XCTAssertEqual(args.last, url.absoluteString)
        XCTAssertTrue(args.contains("--incognito"))
    }
    func testBrowserWindowRefreshOpensInBackground() {
        let url = URL(string: "chrome-extension://example/bridge.html")!
        let background = BrowserService.arguments(profile: "Profile 1", mode: "default", urls: [url], background: true)
        XCTAssertEqual(background, ["--profile-directory=Profile 1", "--open-in-background", url.absoluteString])
        XCTAssertEqual(try? BrowserService.launchArguments(profile: "Profile 1", mode: "default", urls: [url], background: true), background)
        for mode in ["default", "new", "incognito"] {
            let args = try? BrowserService.launchArguments(profile: "Profile 2", mode: mode, urls: [url])
            XCTAssertEqual(args?.first, "--profile-directory=Profile 2")
            XCTAssertEqual(args?.last, url.absoluteString)
            XCTAssertFalse(args?.contains("-n") ?? true)
            XCTAssertFalse(args?.contains { $0.hasPrefix("--user-data-dir=") } ?? true)
            XCTAssertEqual(args?.contains("--new-window"), mode == "new")
            XCTAssertEqual(args?.contains("--incognito"), mode == "incognito")
        }
        var temporaryDirectories: [URL] = []
        defer { for directory in temporaryDirectories { try? FileManager.default.removeItem(at: directory) } }
        for _ in 0..<2 {
            do {
                let args = try BrowserService.launchArguments(profile: "Default", mode: "temporary", urls: [url])
                guard let argument = args.first else {
                    XCTAssertTrue(false)
                    continue
                }
                XCTAssertTrue(argument.hasPrefix("--user-data-dir="))
                let directory = URL(fileURLWithPath: String(argument.dropFirst("--user-data-dir=".count)))
                temporaryDirectories.append(directory)
                XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
                let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
                XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
                XCTAssertEqual(args, [argument, "--new-window", url.absoluteString])
            } catch { XCTAssertTrue(false) }
        }
        XCTAssertEqual(Set(temporaryDirectories).count, 2)
        XCTAssertFalse(BrowserService.arguments(profile: "Default", mode: "default", urls: [url]).contains("--open-in-background"))
    }
    func testBrowserProfileParserKeepsAllProfiles() throws {
        let data = Data(#"{"profile":{"info_cache":{"Default":{"name":"个人"},"Profile 5":{"name":"工作"},"Profile 6":{"name":"深色"}},"last_active_profiles":["Profile 5","obsolete"]}}"#.utf8)
        let result = BrowserService.parseProfiles(data: data)
        XCTAssertEqual(result.state, .available)
        XCTAssertEqual(result.profiles.map(\.id), ["Default", "Profile 5", "Profile 6"])
        XCTAssertEqual(result.activeProfiles.map(\.id), ["Profile 5"])
    }
    @MainActor func testExtensionIDValidation() {
        XCTAssertTrue(BrowserBridge.validExtensionID(String(repeating: "a", count: 32)))
        XCTAssertFalse(BrowserBridge.validExtensionID("../bad"))
        XCTAssertFalse(BrowserBridge.validExtensionID(String(repeating: "z", count: 32)))
    }
    func testAppGridDefaultsToSupportedApps() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Openly-candidates-" + UUID().uuidString)
        setenv("OPENLY_STATE_DIR", folder.path, 1)
        let automatic = OpenlyPreferences.autoOpenSingleOption
        let advanced = OpenlyPreferences.advancedRoutingMode
        OpenlyPreferences.autoOpenSingleOption = false
        OpenlyPreferences.advancedRoutingMode = false
        defer {
            OpenlyPreferences.autoOpenSingleOption = automatic
            OpenlyPreferences.advancedRoutingMode = advanced
            unsetenv("OPENLY_STATE_DIR"); try? FileManager.default.removeItem(at: folder)
        }
        var stored = LocalState()
        stored.apps = [
            .init(id: "supported", name: "Text", path: "/tmp/Text.app", version: nil, isSystemApp: false, supportedExtensions: ["openlysample"], iconPath: nil, supportedSchemes: []),
            .init(id: "other", name: "Other", path: "/tmp/Other.app", version: nil, isSystemApp: false, supportedExtensions: ["pdf"], iconPath: nil, supportedSchemes: [])
        ]
        try StateFiles.write(stored)
        let model = RouterModel()
        model.enqueue([URL(fileURLWithPath: "/tmp/sample.openlysample"), URL(fileURLWithPath: "/tmp/second.openlysample")])
        XCTAssertEqual(model.candidates.map(\.id), ["supported"])
        model.chooseApp(model.candidates[0])
        XCTAssertTrue(model.details.isEmpty)
        XCTAssertEqual(model.activeGroup?.destination?.appID, "supported")
    }

    func testAppActivation() {
        let multiple: [RouteOption] = [.standard, .init(id: "new", section: "打开方式", title: "新窗口", mode: "new")]
        XCTAssertEqual(AppActivation.doubleClick.action(for: []), .none)
        XCTAssertEqual(AppActivation.doubleClick.action(for: [.standard]), .open(.standard))
        XCTAssertEqual(AppActivation.doubleClick.action(for: multiple), .none)
        XCTAssertEqual(AppActivation.keyboard.action(for: [.standard]), .open(.standard))
        XCTAssertEqual(AppActivation.keyboard.action(for: multiple), .focus(.standard))
    }

    func testBrowserCardsEnumerateProfilesWindowsAndGroups() {
        let model = RouterModel()
        let options = model.browserOptions(
            [.init(id: "Default", name: "Personal"), .init(id: "Profile 1", name: "Work")],
            snapshots: ["Profile 1": .init(windows: [.init(id: 10, title: "Project", incognito: false, count: 3)],
                                          groups: [.init(id: 20, windowId: 10, title: "References", color: "blue")])]
        )
        XCTAssertEqual(options.count, 9)
        XCTAssertEqual(options.prefix(3).map(\.title), ["默认", "新窗口", "无痕窗口"])
        XCTAssertEqual(Set(options.map(\.id)).count, options.count)
        XCTAssertEqual(options.filter { $0.mode == "temporary" }.count, 1)
        let group = options.first { $0.groupID == 20 }!
        XCTAssertEqual(group.profile, "Profile 1")
        XCTAssertEqual(group.browserWindowID, 10)
    }

    func testBrowserWindowSourcesPreferExtensionThenAutomationThenAX() {
        let standard = RouteOption.standard
        let extensionWindow = RouteOption(id: "extension", section: "Work", title: "Window", mode: "browserWindow", browserWindowID: 9)
        let automation = RouteOption(id: "automation", section: "Native", title: "Window", mode: "scriptBrowserWindow",
                                     scriptWindow: .init(id: 9, title: "Window", processID: 10))
        let fallback = RouteOption(id: "ax", section: "AX", title: "Window", mode: "browserAXWindow", windowToken: UUID())

        XCTAssertEqual(RouterModel.prioritizedBrowserOptions([standard], automation: [], fallback: [fallback], runningProcessIDs: [10, 11]),
                       [standard, fallback])
        XCTAssertEqual(RouterModel.prioritizedBrowserOptions([standard], automation: [automation], fallback: [fallback], runningProcessIDs: [10, 11]),
                       [standard, automation])
        XCTAssertEqual(RouterModel.prioritizedBrowserOptions([standard, extensionWindow], automation: [automation], fallback: [fallback], runningProcessIDs: [10]),
                       [standard, extensionWindow])
        XCTAssertEqual(RouterModel.prioritizedBrowserOptions([standard, extensionWindow], automation: [automation], fallback: [fallback], runningProcessIDs: [10, 11]),
                       [standard, extensionWindow, automation])
    }

    func testExtensionWindowIdentityMatchesOnlyWithinBrowserProcess() {
        var extensionWindow = RouteOption(id: "extension", section: "Work", title: "Window", mode: "browserWindow", browserWindowID: 9)
        extensionWindow.browserProcessID = 10
        let same = RouteOption(id: "same", section: "Native", title: "Window", mode: "scriptBrowserWindow",
                               scriptWindow: .init(id: 9, title: "Window", processID: 10))
        let other = RouteOption(id: "other", section: "Native", title: "Window", mode: "scriptBrowserWindow",
                                scriptWindow: .init(id: 9, title: "Window", processID: 11))
        let shown = RouterModel.prioritizedBrowserOptions([extensionWindow], automation: [same, other],
                                                          fallback: [], runningProcessIDs: [10, 11])
        XCTAssertEqual(shown, [extensionWindow, other])
    }

    func testCorruptStateIsPreserved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Openly-corrupt-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("OPENLY_STATE_DIR", folder.path, 1)
        defer { unsetenv("OPENLY_STATE_DIR"); try? FileManager.default.removeItem(at: folder) }
        let original = Data("invalid-json".utf8)
        try original.write(to: folder.appendingPathComponent("state.json"))
        let store = AppStore()
        XCTAssertTrue(store.error != nil)
        store.persist()
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("state.json")), original)
    }
    func testSelectedRoutesSurviveRegroupAndMerge() {
        let a = URL(fileURLWithPath: "/tmp/A.PDF")
        let b = URL(fileURLWithPath: "/tmp/B.pdf")
        let c = URL(fileURLWithPath: "/tmp/C.pdf")
        let web = URL(string: "https://example.org/demo")!
        var queue = OpenQueue(grouped: false)
        queue.append([a, b, c, web, a])
        XCTAssertEqual(queue.groups.count, 4)
        queue.choose(.init(appID: "preview"), for: queue.groups[0].id)
        queue.choose(.init(appID: "finder"), for: queue.groups[1].id)
        queue.choose(.init(appID: "preview"), for: queue.groups[2].id)
        queue.changeGrouping(true)
        let source = queue.groups.first { $0.items.contains { $0.url == a } }!
        let target = queue.groups.first { $0.items.contains { $0.url == b } }!
        let webGroup = queue.groups.first { $0.items.contains { $0.url == web } }!
        XCTAssertEqual(source.items.map(\.url), [a, c])
        queue.merge(source.id, into: webGroup.id)
        XCTAssertEqual(queue.groups.count, 3)
        queue.merge(source.id, into: target.id)
        XCTAssertEqual(queue.groups.first { $0.id == target.id }?.destination?.appID, "finder")
        queue.remove([target.items[0].id])
        queue.changeGrouping(false)
        XCTAssertEqual(queue.groups.filter { $0.destination?.appID == "finder" }.flatMap(\.items).map(\.url), [a, c])
    }

    func testScriptArgumentsArePassedAsSeparateTokens() throws {
        let file = URL(fileURLWithPath: "/tmp/季度 报告.pdf")
        let link = URL(string: "https://example.org/?q=%24%28demo%29")!
        let tokens = try ScriptTool.invocation("--label '报告 1' {items}", urls: [file, link])
        XCTAssertEqual(tokens, ["--label", "报告 1", file.path, link.absoluteString])
        XCTAssertThrowsError(try ScriptTool.invocation("--label '未关闭 {item}", urls: [file]))
        XCTAssertThrowsError(try ScriptTool.invocation("{item}", urls: [file, link]))
    }

    func testRepeatedRequestsDeduplicateAndPreserveManualCounts() {
        let original = URL(fileURLWithPath: "/tmp/demo/../repeat.pdf")
        let normalized = original.standardizedFileURL
        var queue = OpenQueue(grouped: true)
        queue.append([original, normalized])
        let item = queue.groups[0].items[0]
        XCTAssertEqual(queue.groups[0].items.map(\.url), [normalized])
        XCTAssertEqual(item.original, original)
        XCTAssertEqual(queue.count(for: item), 1)
        queue.setCount(3, for: item)
        queue.changeGrouping(false)
        XCTAssertTrue(queue.append([normalized]).isEmpty)
        queue.complete([item.id: 2])
        XCTAssertEqual(queue.count(for: item), 1)
        queue.complete([item.id: 1])
        XCTAssertTrue(queue.groups.isEmpty)
        XCTAssertEqual(queue.count(for: item), 0)
    }

    func testDeduplicationKeepsBrowserTransactionsIndependent() {
        let url = URL(string: "https://example.org/repeat")!
        var queue = OpenQueue(grouped: false)
        let browserRequest = queue.append([url], mergeRepeated: false)[0]
        let directRequests = queue.append([url, url], excludingFromDeduplication: [browserRequest.id])
        XCTAssertEqual(directRequests.count, 1)
        XCTAssertTrue(directRequests.first?.id != browserRequest.id)
        XCTAssertEqual(queue.count(for: browserRequest), 1)
    }

    func testDisablingMergeKeepsIdenticalRequestsIndependent() {
        let url = URL(string: "https://example.org/repeat")!
        var queue = OpenQueue(grouped: true)
        let items = queue.append([url, url], mergeRepeated: false)
        let first = items[0], second = items[1]
        XCTAssertEqual(queue.groups[0].items.count, 2)
        XCTAssertTrue(first.id != second.id)
        queue.setCount(3, for: second)
        queue.complete([first.id: 1])
        XCTAssertEqual(queue.groups[0].items, [second])
        XCTAssertEqual(queue.count(for: second), 3)
    }

    func testQueueNeverChangesConfirmedRequest() {
        let first = URL(fileURLWithPath: "/tmp/first.txt")
        let second = URL(fileURLWithPath: "/tmp/second.txt")
        var queue = OpenQueue(grouped: true)
        queue.append([first])
        let confirmed = queue.groups[0].items.map(\.id)
        queue.append([second])
        queue.remove(Set(confirmed))
        XCTAssertEqual(queue.groups[0].items.map(\.url), [second])
    }
}

func XCTAssertEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) { precondition(a == b, "Expected \(a) == \(b)", file: (file), line: line) }
func XCTAssertTrue(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) { precondition(value, "Expected true", file: (file), line: line) }
func XCTAssertFalse(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) { precondition(!value, "Expected false", file: (file), line: line) }
func XCTAssertNil<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) { precondition(value == nil, "Expected nil", file: (file), line: line) }
func XCTAssertNoThrow(_ expression: @autoclosure () throws -> Void) { do { try expression() } catch { fatalError("Unexpected error: \(error)") } }
func XCTAssertThrowsError<T>(_ expression: @autoclosure () throws -> T) { do { _ = try expression(); fatalError("Expected error") } catch {} }

@main struct TestMain {
    @MainActor static func main() async throws {
        if CommandLine.arguments.contains("--integration") || CommandLine.arguments.contains("--legacy-probe") { try await SystemChecks.run(); return }
        let tests = RoutingTests()
        try tests.testConfigurationScopes()
        try tests.testStartupSounds()
        try await tests.testSlowAudioDoesNotBlockShiftSampling()
        try tests.testStartupKey()
        try tests.testScreenContentProtection()
        try tests.testStartupScreenActions()
        tests.testStartupUnlock()
        tests.testStartupAccountReturn()
        tests.testOpeningPermissionAssessment()
        try await tests.testTrialOpeningPreservesRequestsAndCounts()
        try tests.testBrowserExtensionVersionComparison()
        tests.testClipboardPortalMergeWithOptionalDeduplication()
        try tests.testClipboardRecognitionRetainsFileAndCommand()
        tests.testClipboardCommandsRespectCodeFencePreference()
        tests.testCommonInformationMaskKeepsPasswordFieldFormatting()
        tests.testCommonInformationMaskRecognizesIdentifiersAndIPAddresses()
        try tests.testCommonInformationMaskUsesIndependentSavedStrategies()
        try tests.testClipboardReplacementKeepsPriorityAfterJSONRoundTrip()
        tests.testNormalizationAndInvalidTypes()
        tests.testAliasesAreOneWriteAndKeepScope()
        tests.testRecoveryPreservesExternalChanges()
        try tests.testVersionedImportAndLegacyCompatibility()
        try tests.testSnapshotRoundTrip()
        try tests.testDefaultAppPriorityPreservesExistingPreferences()
        try tests.testBrowserAutomationTargetsTheExactWindowAndPreservesURL()
        tests.testTemporaryBrowserArgumentsDoNotReusePersonalProfile()
        tests.testBrowserArgumentsKeepURLAsSingleArgument()
        tests.testBrowserWindowRefreshOpensInBackground()
        try tests.testBrowserProfileParserKeepsAllProfiles()
        tests.testExtensionIDValidation()
        tests.testSelectedRoutesSurviveRegroupAndMerge()
        try tests.testScriptArgumentsArePassedAsSeparateTokens()
        tests.testQueueNeverChangesConfirmedRequest()
        tests.testRepeatedRequestsDeduplicateAndPreserveManualCounts()
        tests.testDeduplicationKeepsBrowserTransactionsIndependent()
        tests.testDisablingMergeKeepsIdenticalRequestsIndependent()
        try tests.testCorruptStateIsPreserved()
        try tests.testAppGridDefaultsToSupportedApps()
        tests.testAppActivation()
        tests.testBrowserCardsEnumerateProfilesWindowsAndGroups()
        tests.testBrowserWindowSourcesPreferExtensionThenAutomationThenAX()
        tests.testExtensionWindowIdentityMatchesOnlyWithinBrowserProcess()
        print("PASS: 42 configuration, startup, routing, permission, trial, recovery, import, isolation, queue and clipboard checks")
    }
}
