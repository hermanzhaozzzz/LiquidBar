import Foundation
import Testing
@testable import LiquidBar

@Test
func defaultPresetsAndSafetyLimits() {
    var settings = AppSettings()
    #expect(settings.menuBarTemperatureDisplay == .cpu)
    #expect(settings.presets[.quiet] == CoolingPreset(fanDuty: 35, radiatorDuty: 40))
    #expect(settings.presets[.daily] == CoolingPreset(fanDuty: 50, radiatorDuty: 55))
    #expect(settings.presets[.performance] == CoolingPreset(fanDuty: 75, radiatorDuty: 80))
    #expect(settings.presets[.full] == CoolingPreset(fanDuty: 100, radiatorDuty: 100))

    settings.manualFanDuty = [0, 101, 20]
    settings.sanitize()
    #expect(settings.manualFanDuty == [30, 100, 30])
}

@Test
func fanDutyTrimCompensatesFasterFansWithoutReducingFullSpeed() {
    var settings = AppSettings()
    settings.fanDutyTrim = [0, 0, -10]
    settings.sanitize()
    #expect(settings.fanDuties(base: 50) == [50, 50, 40])
    #expect(settings.fanDuties(base: 35) == [35, 35, 30])
    #expect(settings.fanDuties(base: 100) == [100, 100, 100])
    #expect(settings.fanDuties(base: 120) == [100, 100, 100])

    settings.fanDutyTrim = [-100, 100, 5]
    settings.sanitize()
    #expect(settings.fanDutyTrim == [-30, 30, 5])
}

@Test
func legacySettingsDecodeWithoutFanDutyTrim() throws {
    var object = try #require(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any]
    )
    object.removeValue(forKey: "fanDutyTrim")

    var decoded = try JSONDecoder().decode(
        AppSettings.self,
        from: JSONSerialization.data(withJSONObject: object)
    )
    decoded.sanitize()

    #expect(decoded.fanDutyTrim == [0, 0, 0])
    #expect(decoded.fanDuties(base: 50) == [50, 50, 50])
}

@Test
func olderSettingsDecodeWithoutMenuBarPreference() throws {
    var object = try #require(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any]
    )
    object.removeValue(forKey: "menuBarTemperatureDisplay")

    var decoded = try JSONDecoder().decode(
        AppSettings.self,
        from: JSONSerialization.data(withJSONObject: object)
    )
    decoded.sanitize()

    #expect(decoded.menuBarTemperatureDisplay == .cpu)
    #expect(decoded.presets[.performance] == CoolingPreset(fanDuty: 75, radiatorDuty: 80))
}

@Test @MainActor
func menuBarShowsCPUTemperature() {
    #expect(AppModel.formatMenuBarText(cpuTemperature: 58.2) == "CPU 58°")
}

@Test
func thermalSeverityUsesCPUThresholds() {
    let thresholds = AlertThresholds()
    #expect(ThermalPolicy.instantaneousSeverity(cpu: 79, thresholds: thresholds) == .normal)
    #expect(ThermalPolicy.instantaneousSeverity(cpu: 81, thresholds: thresholds) == .warning)
    #expect(ThermalPolicy.instantaneousSeverity(cpu: 91, thresholds: thresholds) == .critical)
    #expect(ThermalPolicy.instantaneousSeverity(cpu: nil, thresholds: thresholds) == .normal)
}

@Test
func criticalRecoveryUsesHysteresis() {
    let thresholds = AlertThresholds()
    #expect(!ThermalPolicy.isRecovered(cpu: 89, from: .critical, thresholds: thresholds))
    #expect(ThermalPolicy.isRecovered(cpu: 86, from: .critical, thresholds: thresholds))
}

@Test
func smcReadingIsPlausibleWhenAvailable() {
    guard let value = SMCReader()?.cpuTemperature() else { return }
    #expect((0...110).contains(value))
}

@Test @MainActor
func historyRangeAndDownsampling() {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("LiquidBarTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(baseDirectory: directory)
    let snapshot = DeviceSnapshot(
        fanRPM: [800, 700, 600],
        fanDuty: [50, 50, 50],
        connected: true
    )
    for _ in 0..<20 { store.append(cpuTemperature: 55, snapshot: snapshot) }
    #expect(store.samples(in: .oneDay, maximumPoints: 5).count <= 7)
}

@Test
func legacySettingsPreservePreferencesAcrossNewControls() throws {
    var original = AppSettings()
    original.manualFanDuty = [43, 52, 61]
    original.lastPreset = nil
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
    for key in ["fanCurve", "lighting", "display", "motherboardMapping"] { json.removeValue(forKey: key) }
    var decoded = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
    decoded.sanitize()
    #expect(decoded.manualFanDuty == [43, 52, 61])
    #expect(decoded.fanCurve?.enabled != true)
    #expect(decoded.display?.enabled != true)
    #expect(decoded.motherboardMapping?.confirmed != true)
}

@Test
func fanCurveInterpolatesAndFailsToFullSpeed() {
    var curve = FanCurveSettings(enabled: true, coolTemperature: 40, hotTemperature: 80, minimumDuty: 40, maximumDuty: 100)
    curve.plateauTemperature = nil
    #expect(curve.duty(for: 30) == 40)
    #expect(curve.duty(for: 60) == 70)
    #expect(curve.duty(for: 85) == 100)
    #expect(curve.duty(for: nil) == 100)
    #expect(curve.duty(for: .nan) == 100)
    var invalid = FanCurveSettings(enabled: true, coolTemperature: 80, hotTemperature: 30, minimumDuty: 90, maximumDuty: 40)
    invalid.sanitize()
    #expect(invalid.hotTemperature > invalid.coolTemperature)
    #expect(invalid.maximumDuty >= invalid.minimumDuty)
}

@Test
func defaultFanCurveHoldsPlateauThenReachesFullSpeedAtSixtyDegrees() {
    let curve = FanCurveSettings(enabled: true)
    #expect(curve.duty(for: 35) == 50)
    #expect(curve.duty(for: 49) == 65)
    #expect(curve.duty(for: 55) == 75)
    #expect(curve.duty(for: 59.9) == 75)
    #expect(curve.duty(for: 60) == 100)
    #expect(curve.duty(for: 61) == 100)
    // Sanitizing keeps the plateau inside the curve.
    var odd = FanCurveSettings(enabled: true, coolTemperature: 40, hotTemperature: 60, minimumDuty: 50, maximumDuty: 90,
                               plateauTemperature: 70, plateauDuty: 95)
    odd.sanitize()
    #expect(odd.plateauTemperature == 59)
    #expect(odd.plateauDuty == 90)
    var off = FanCurveSettings(enabled: true)
    off.plateauTemperature = nil
    off.sanitize()
    #expect(off.plateauDuty == nil)
    #expect(off.duty(for: 50) == 75)
}

@Test
func fanCurveDamperRampsUpAtOnceAndDownSlowly() {
    var curve = FanCurveSettings(enabled: true)
    curve.plateauTemperature = nil // a straight 40–60°C line makes each step visible
    var damper = FanCurveDamper()
    let start = Date()
    #expect(damper.next(target: curve.duty(for: 50), temperature: 50, now: start) == 75)
    // A Tctl spike ramps up immediately.
    #expect(damper.next(target: curve.duty(for: 62), temperature: 62, now: start.addingTimeInterval(1)) == 100)
    // Falling back by less than 3°C holds full speed.
    #expect(damper.next(target: curve.duty(for: 59.5), temperature: 59.5, now: start.addingTimeInterval(2)) == 100)
    // A 3°C drop from the anchor releases at once.
    #expect(damper.next(target: curve.duty(for: 59), temperature: 59, now: start.addingTimeInterval(3)) == 98)
    // A small dip below the new anchor waits for the 10-second hold.
    #expect(damper.next(target: curve.duty(for: 58), temperature: 58, now: start.addingTimeInterval(4)) == 98)
    #expect(damper.next(target: curve.duty(for: 58), temperature: 58, now: start.addingTimeInterval(13)) == 98)
    #expect(damper.next(target: curve.duty(for: 58), temperature: 58, now: start.addingTimeInterval(14)) == 95)
    // Missing data passes the curve's full-speed fallback through.
    #expect(damper.next(target: curve.duty(for: nil), temperature: nil, now: start.addingTimeInterval(15)) == 100)
    damper.reset()
    #expect(damper.duty == nil)
    #expect(damper.next(target: 50, temperature: 35, now: start.addingTimeInterval(16)) == 50)
}

@Test
func smartOnlyCapabilitiesDoNotInventTelemetry() throws {
    let data = Data(#"{"devices":{"smart":{"connected":true,"capabilities":["fan_control","fan_rpm","lighting"],"channels":["fan1","fan2","fan3"]}},"fan_rpm":[900,1000,0],"fan_duty":[50,50,50],"errors":{}}"#.utf8)
    let result = try JSONDecoder().decode(HelperData.self, from: data)
    let snapshot = DeviceSnapshot(connected: true, devices: result.devices ?? [:])
    #expect(snapshot.hasSmart)
    #expect(snapshot.hasCoolingControl)
    #expect(snapshot.visibleDeviceRoles == ["smart"])
}

@Test
func applyAcknowledgementsDoNotBreakStatusDecoder() throws {
    let data = Data(#"{"applied":true,"devices":{"smart":true},"errors":{}}"#.utf8)
    let result = try JSONDecoder().decode(HelperData.self, from: data)
    #expect(result.applied == true)
    #expect(result.devices == nil)
}

@Test @MainActor
func historyRecordsCPUWhenUSBIsUnavailable() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(baseDirectory: directory)
    store.append(cpuTemperature: 61, snapshot: .unavailable)
    #expect(store.samples.last?.cpuTemperature == 61)
}

private func fakeHelper(_ firstFailure: String) throws -> (URL, URL) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LiquidBarIPC-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let helper = directory.appendingPathComponent("helper.py")
    let source = """
    import sys,json,time,pathlib
    root=pathlib.Path(__file__).parent
    marker=root/'started'
    first=not marker.exists()
    marker.write_text('started')
    for line in sys.stdin:
        request=json.loads(line)
        with (root/'requests').open('a') as f: f.write(request['action']+'\\n')
        if first:
            \(firstFailure)
        print(json.dumps({'id':request['id'],'ok':True,'data':{'devices':{'smart':{'connected':True,'capabilities':['fan_control'],'channels':['fan1','fan2','fan3']}},'fan_rpm':[900,800,700],'fan_duty':[50,50,50]}}),flush=True)
    """
    try source.write(to: helper, atomically: true, encoding: .utf8)
    return (directory, helper)
}

@Test
func wrongRequestIDResetsSessionWithoutReplayingWrite() async throws {
    let (directory, helper) = try fakeHelper("print(json.dumps({'id':-1,'ok':True}),flush=True); time.sleep(5)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = LiquidctlService(executable: URL(fileURLWithPath: "/usr/bin/python3"), helper: helper)
    do {
        try await service.setFan(index: 1, duty: 50)
        Issue.record("Wrong response id must fail the write")
    } catch {}
    let status = try await service.status()
    #expect(status.hasSmart)
    try await service.stop()
    let actions = try String(contentsOf: directory.appendingPathComponent("requests"), encoding: .utf8)
    #expect(actions.split(separator: "\n").map(String.init) == ["set", "status"])
}

@Test
func timeoutDiscardsLateResponseBeforeNextRequest() async throws {
    let (directory, helper) = try fakeHelper("time.sleep(8)")
    defer { try? FileManager.default.removeItem(at: directory) }
    // The request after the timeout spawns a fresh Python helper, so the timeout
    // must also cover interpreter startup on a loaded CI runner.
    let service = LiquidctlService(executable: URL(fileURLWithPath: "/usr/bin/python3"), helper: helper, timeout: 3)
    do {
        _ = try await service.status()
        Issue.record("Delayed response must time out")
    } catch {}
    let status = try await service.status()
    #expect(status.fanRPM == [900, 800, 700])
    try await service.stop()
}

@Test
func staleTelemetryCannotHoldLowFanDutyOrFeedDisplay() {
    let now = Date()
    let stale = ThermalPolicy.freshReading(35, sampledAt: now.addingTimeInterval(-7), now: now)
    #expect(stale == nil)
    #expect(FanCurveSettings().duty(for: stale) == 100)
    #expect(ThermalPolicy.freshReading(55, sampledAt: now.addingTimeInterval(-2), now: now) == 55)
    #expect(ThermalPolicy.freshReading(80, sampledAt: nil, now: now) == nil)
}

@Test
func armedUSBHelperRetirementNeverOverlapsAReplacement() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LiquidBarRetire-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let helper = directory.appendingPathComponent("helper.py")
    let source = """
    import sys,json,time,pathlib
    root=pathlib.Path(__file__).parent
    with (root/'starts').open('a') as f: f.write('start\\n')
    armed=False
    for line in sys.stdin:
        req=json.loads(line)
        if req.get('curve'): armed=True
        print(json.dumps({'id':req['id'],'ok':True,'data':{'applied':True,'devices':{'smart':{'connected':True,'capabilities':['fan_control'],'channels':[]}},'fan_rpm':[1,2,3]}}),flush=True)
    if armed:
        time.sleep(6)
        (root/'safe').write_text('full-speed complete')
    """
    try source.write(to: helper, atomically: true, encoding: .utf8)
    let service = LiquidctlService(executable: URL(fileURLWithPath: "/usr/bin/python3"), helper: helper)
    try await service.apply(fans: [40, 50, 60], curve: true)
    do {
        try await service.stop()
        Issue.record("Blocked safety shutdown must remain pending")
    } catch {}
    do {
        _ = try await service.status()
        Issue.record("A new USB session must not overlap the retiring armed worker")
    } catch {}
    let starts = try String(contentsOf: directory.appendingPathComponent("starts"), encoding: .utf8)
    #expect(starts.split(separator: "\n").count == 1)
    try await Task.sleep(nanoseconds: 2_200_000_000)
    #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("safe").path))
    _ = try await service.status()
    try await service.stop()
}

@Test
func failedArmedUSBFallbackBlocksFurtherControlSessions() async throws {
    let (directory, helper) = try fakeHelper("raise SystemExit(2)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = LiquidctlService(executable: URL(fileURLWithPath: "/usr/bin/python3"), helper: helper)
    do {
        try await service.apply(fans: [40, 50, 60], curve: true)
        Issue.record("Unconfirmed armed fallback must fail")
    } catch {
        #expect(error.localizedDescription.contains("full-speed fallback"))
    }
    do {
        _ = try await service.status()
        Issue.record("Failed armed retirement must not start a replacement")
    } catch {
        #expect(error.localizedDescription.contains("full-speed fallback"))
    }
    let actions = try String(contentsOf: directory.appendingPathComponent("requests"), encoding: .utf8)
    #expect(actions.split(separator: "\n").map(String.init) == ["apply"])
}

@Test @MainActor
func failedMotherboardShutdownCancelsQuitAndKeepsIndependentHistoryLive() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LiquidBarStop-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let helper = directory.appendingPathComponent("board.py")
    try """
    import sys,json,pathlib
    root=pathlib.Path(__file__).parent
    for line in sys.stdin:
        req=json.loads(line)
        with (root/'actions').open('a') as f: f.write(req['action']+'\\n')
        data={'id':req['id']}
        if req['action']=='cpu': data['cpu']={'temperature':55,'powerWatts':70}
        else: data['error']='injected motherboard restoration failure'
        print(json.dumps(data),flush=True)
    raise SystemExit(2)
    """.write(to: helper, atomically: true, encoding: .utf8)
    let board = MotherboardService(helperExecutable: URL(fileURLWithPath: "/usr/bin/python3"), helperArguments: [helper.path])
    _ = try await board.cpuMetrics()
    let history = HistoryStore(baseDirectory: directory)
    let model = AppModel(settingsStore: SettingsStore(baseDirectory: directory), historyStore: history,
                         motherboard: board, fanServiceInstalled: { false })
    let completed = await model.stop()
    #expect(!completed)
    #expect(model.lastError?.contains("injected motherboard restoration failure") == true)
    #expect(model.cpuPower == nil)
    #expect(!model.snapshot.connected)
    let historyDeadline = Date().addingTimeInterval(10)
    while history.samples.count < 2 && Date() < historyDeadline {
        try await Task.sleep(nanoseconds: 200_000_000)
    }
    #expect(history.samples.count >= 2)
    let actions = try String(contentsOf: directory.appendingPathComponent("actions"), encoding: .utf8)
    #expect(actions.split(separator: "\n").map(String.init) == ["cpu", "restoreAll"])
}

@Test
func optionalDeviceVisibilityPreservesIndependentHardware() {
    let smart = DeviceCapability(connected: true, capabilities: ["fan_control", "lighting"], channels: ["fan1", "led1"])
    let aura = DeviceCapability(connected: true, capabilities: ["lighting"], channels: ["led2"])
    let ld = DeviceCapability(connected: true, capabilities: ["display"], channels: ["display"])
    var snapshot = DeviceSnapshot(connected: true, devices: ["smart": smart, "aura": aura, "ld": ld])
    #expect(snapshot.visibleDeviceRoles == ["smart", "aura", "ld"])
    #expect(snapshot.hasSmart)
    #expect(snapshot.supports("aura", "lighting"))
    #expect(snapshot.supports("ld", "display"))
    snapshot.devices["smart"]?.connected = false
    #expect(!snapshot.hasSmart)
    #expect(snapshot.visibleDeviceRoles == ["aura", "ld"])
}

@Test
func disconnectedOptionalDeviceRetainsOnlyUsefulErrorRow() {
    let unavailable = DeviceCapability(connected: false, capabilities: ["lighting"], channels: ["sync"], error: "USB read failed")
    let snapshot = DeviceSnapshot(devices: ["aura": unavailable])
    #expect(snapshot.visibleDeviceRoles == ["aura"])
    #expect(!snapshot.hasSmart)
    #expect(DeviceSnapshot.unavailable.visibleDeviceRoles.isEmpty)
}

@Test
func lightingChannelsMigrateFromSingleSavedCommand() throws {
    var settings = AppSettings()
    settings.lighting = ["smart": LightingSettings(channel: "sync", red: 1)]
    #expect(settings.lightingToRestore(for: "smart") == [LightingSettings(channel: "sync", red: 1)])
    settings.recordLighting(LightingSettings(channel: "led2", red: 0.2), for: "smart")
    #expect(settings.lightingSettings(for: "smart", channel: "led1")?.red == 1)
    #expect(settings.lightingSettings(for: "smart", channel: "led2")?.red == 0.2)
    let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
    #expect(decoded == settings)
    settings.recordLighting(LightingSettings(channel: "sync", red: 0.5), for: "smart")
    #expect(settings.lightingToRestore(for: "smart").map(\.channel) == ["sync"])
    #expect(settings.lightingSettings(for: "smart", channel: "led1")?.red == 0.5)
}

@Test
func lightingDraftKeepsNewerEditsAndFollowsOtherControls() {
    var draft = LightingDraft()
    let original = LightingSettings(brightness: 0.1)
    let sent = LightingSettings(brightness: 0.5)
    let newer = LightingSettings(brightness: 0.8)
    draft.load(original)
    #expect(!draft.hasEdits)
    draft.settings = sent
    #expect(draft.hasEdits)
    draft.begin(sent)
    #expect(!draft.hasEdits)
    draft.settings = newer
    // An unrelated settings change, then the confirmation of the earlier write.
    let unrelated = draft.receive(original)
    let confirmation = draft.receive(sent)
    #expect(!unrelated && !confirmation)
    draft.finish(sent)
    #expect(draft.settings == newer && draft.hasEdits)
    let external = LightingSettings(mode: "off")
    let followed = draft.receive(external)
    #expect(followed)
    #expect(draft.settings == external && !draft.hasEdits)
}

@Test @MainActor
func untouchedLegacyCurveMigratesToNewDefaultsOnce() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("settings.json")
    func write(_ curve: String) throws {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any])
        json["fanCurve"] = try JSONSerialization.jsonObject(with: Data(curve.utf8))
        try JSONSerialization.data(withJSONObject: json).write(to: file)
    }

    try write(#"{"enabled":true,"coolTemperature":40,"hotTemperature":80,"minimumDuty":35,"maximumDuty":100}"#)
    let migrated = try #require(SettingsStore(baseDirectory: directory).value.fanCurve)
    #expect(migrated.enabled)
    #expect(migrated.hotTemperature == 60 && migrated.minimumDuty == 50)
    #expect(migrated.plateauTemperature == 55 && migrated.plateauDuty == 75)
    #expect(migrated.defaultsRevision == FanCurveSettings.currentDefaultsRevision)
    // Saved once, so the next launch reads the new curve as is.
    #expect(SettingsStore(baseDirectory: directory).value.fanCurve == migrated)

    // An edited curve keeps its points and is only marked.
    try write(#"{"enabled":false,"coolTemperature":45,"hotTemperature":70,"minimumDuty":40,"maximumDuty":100}"#)
    let edited = try #require(SettingsStore(baseDirectory: directory).value.fanCurve)
    #expect(edited.hotTemperature == 70 && edited.minimumDuty == 40)
    #expect(edited.plateauTemperature == nil)
    #expect(edited.defaultsRevision == FanCurveSettings.currentDefaultsRevision)

    // After migration, choosing the old values with the plateau off is respected.
    var chosen = FanCurveSettings(enabled: true, coolTemperature: 40, hotTemperature: 80, minimumDuty: 35, maximumDuty: 100)
    chosen.plateauTemperature = nil
    let changed = chosen.migrateLegacyDefaults()
    #expect(!changed)
    #expect(chosen.plateauTemperature == nil)
}
