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

private let straightLine = [
    FanCurvePoint(temperature: 40, duty: 50),
    FanCurvePoint(temperature: 45, duty: 62),
    FanCurvePoint(temperature: 50, duty: 75),
    FanCurvePoint(temperature: 55, duty: 87),
    FanCurvePoint(temperature: 60, duty: 100)
]

@Test
func defaultFivePointCurveIsSmoothAndReachesFullSpeedAtSixtyDegrees() {
    let curve = FanCurveSettings(enabled: true)
    #expect(curve.curvePoints == FanCurveSettings.defaultPoints)
    #expect(curve.isSmooth)
    #expect(curve.duty(for: 35) == 30)
    #expect(curve.duty(for: 40) == 30)
    #expect(curve.duty(for: 48) == 58)
    #expect(curve.duty(for: 52) == 72)
    #expect(curve.duty(for: 55) == 83)
    #expect(curve.duty(for: 59) == 97)
    #expect(curve.duty(for: 60) == 100)
    #expect(curve.duty(for: 70) == 100)
    #expect(curve.duty(for: nil) == 100)
    #expect(curve.duty(for: .nan) == 100)
    // The smooth curve rises steadily and stays between neighbouring points.
    var previous = 0.0
    for step in 0...40 {
        let temperature = 40 + Double(step) * 0.5
        let value = curve.exactDuty(for: temperature)
        #expect(value >= previous)
        #expect((30...100).contains(value))
        previous = value
    }
    var straight = curve
    straight.smooth = false
    #expect(straight.duty(for: 52) == 72)
}

@Test
func curveAboveItsLastPointHoldsUntilTheSeventyFiveDegreeGuard() {
    var curve = FanCurveSettings(enabled: true)
    curve.points = [
        FanCurvePoint(temperature: 40, duty: 40),
        FanCurvePoint(temperature: 50, duty: 50),
        FanCurvePoint(temperature: 60, duty: 60),
        FanCurvePoint(temperature: 65, duty: 70),
        FanCurvePoint(temperature: 70, duty: 80)
    ]
    #expect(curve.duty(for: 72) == 80)
    #expect(curve.duty(for: 74.9) == 80)
    #expect(curve.duty(for: 75) == 100)
}

@Test
func curvePointsStayOrderedWhenSanitizedOrMoved() {
    let messy = [
        FanCurvePoint(temperature: 60, duty: 40),
        FanCurvePoint(temperature: 40, duty: 90),
        FanCurvePoint(temperature: 40, duty: 20),
        FanCurvePoint(temperature: 99, duty: 120),
        FanCurvePoint(temperature: 50, duty: 60)
    ]
    let clean = FanCurveSettings.sanitized(messy)
    #expect(clean.map(\.temperature) == [40, 41, 50, 60, 95])
    #expect(clean.map(\.duty) == [90, 90, 90, 90, 100])
    #expect(FanCurveSettings.sanitized(Array(messy.prefix(3))) == FanCurveSettings.defaultPoints)
    #expect(FanCurveSettings.sanitized([FanCurvePoint(temperature: .nan, duty: 50)] + messy.prefix(4)) == FanCurveSettings.defaultPoints)

    var curve = FanCurveSettings()
    curve.movePoint(2, temperature: 70, duty: 99)
    #expect(curve.curvePoints[2] == FanCurvePoint(temperature: 54, duty: 83))
    curve.movePoint(0, temperature: 10, duty: 10)
    #expect(curve.curvePoints[0] == FanCurvePoint(temperature: 20, duty: 30))
    curve.movePoint(4, temperature: 120, duty: 100)
    #expect(curve.curvePoints[4].temperature == 95)
    curve.movePoint(7, duty: 40)
    #expect(curve.curvePoints.count == 5)
}

@Test
func fanCurveDamperRampsUpAtOnceAndDownSlowly() {
    var curve = FanCurveSettings(enabled: true)
    curve.points = straightLine // a straight 40–60°C line makes each step visible
    curve.smooth = false
    var damper = FanCurveDamper()
    let start = Date()
    #expect(damper.next(target: curve.duty(for: 50), temperature: 50, now: start) == 75)
    // A Tctl spike ramps up immediately.
    #expect(damper.next(target: curve.duty(for: 62), temperature: 62, now: start.addingTimeInterval(1)) == 100)
    // Falling back by less than 3°C holds full speed.
    #expect(damper.next(target: curve.duty(for: 59.5), temperature: 59.5, now: start.addingTimeInterval(2)) == 100)
    // A 3°C drop from the anchor releases at once.
    #expect(damper.next(target: curve.duty(for: 59), temperature: 59, now: start.addingTimeInterval(3)) == 97)
    // A small dip below the new anchor waits for the 10-second hold.
    #expect(damper.next(target: curve.duty(for: 58), temperature: 58, now: start.addingTimeInterval(4)) == 97)
    #expect(damper.next(target: curve.duty(for: 58), temperature: 58, now: start.addingTimeInterval(13)) == 97)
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
func savedCurvesMigrateToFivePointsOnce() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("settings.json")
    func load(_ curve: String) throws -> FanCurveSettings {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any])
        json["fanCurve"] = try JSONSerialization.jsonObject(with: Data(curve.utf8))
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        return try #require(SettingsStore(baseDirectory: directory).value.fanCurve)
    }

    // A pre-0.5.0 default curve takes the smooth default points; its radiator
    // followed the curve by default, so it keeps following it.
    let legacy = try load(#"{"enabled":true,"coolTemperature":40,"hotTemperature":80,"minimumDuty":35,"maximumDuty":100}"#)
    #expect(legacy.enabled && legacy.drivesRadiator)
    #expect(legacy.curvePoints == FanCurveSettings.defaultPoints && legacy.isSmooth)
    #expect(legacy.defaultsRevision == FanCurveSettings.currentDefaultsRevision)
    // Saved once, so the next launch reads the new curve as is.
    #expect(SettingsStore(baseDirectory: directory).value.fanCurve == legacy)

    // The 0.5.0 defaults with the NZXT curve off: the radiator did not follow.
    let current = try load(#"{"enabled":false,"coolTemperature":40,"hotTemperature":60,"minimumDuty":50,"maximumDuty":100,"plateauTemperature":55,"plateauDuty":75,"defaultsRevision":2}"#)
    #expect(!current.enabled && !current.drivesRadiator)
    #expect(current.curvePoints == FanCurveSettings.defaultPoints)

    // An edited straight line keeps its shape as five straight segments.
    let line = try load(#"{"enabled":true,"radiatorFollows":false,"coolTemperature":45,"hotTemperature":70,"minimumDuty":40,"maximumDuty":100}"#)
    #expect(line.curvePoints.map(\.temperature) == [45, 51, 58, 64, 70])
    #expect(line.curvePoints.map(\.duty) == [40, 55, 70, 85, 100])
    #expect(!line.isSmooth && !line.drivesRadiator)

    // An edited plateau keeps its level stretch.
    let plateau = try load(#"{"enabled":true,"coolTemperature":40,"hotTemperature":65,"minimumDuty":45,"maximumDuty":100,"plateauTemperature":50,"plateauDuty":70,"defaultsRevision":2}"#)
    #expect(plateau.curvePoints.map(\.temperature) == [40, 45, 50, 64, 65])
    #expect(plateau.curvePoints.map(\.duty) == [45, 57, 70, 70, 100])
    #expect(plateau.drivesRadiator)

    var settled = FanCurveSettings()
    let changed = settled.migrateLegacyDefaults()
    #expect(!changed)
}
