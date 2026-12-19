import Foundation
import FanControlShared
import Testing
@testable import LiquidBar

@Test @MainActor func radiatorRecoveryLabelsRequireConfirmedHealthyAutomaticReadback() {
    for reason in ["startup", "telemetry_failed", "overheat", "sleep", "wake", "write_failed", "automatic_control_recovered"] {
        for automatic in [false, true] {
            for error: String? in [nil, "Automatic restoration was not confirmed"] {
                let status = FanControlStatus(cpuIndex: 1, chipID: 54315, driverVersion: "0.7.2",
                                              rpm: 1400, duty: 53, automatic: automatic, temperature: 60,
                                              controlledByThisConnection: false, lastReason: reason, error: error)
                // Startup is already shown by the automatic control, so it gets no recovery label.
                #expect((AppModel.radiatorControlReason(for: status) != nil) == (reason != "startup" && automatic && error == nil))
            }
        }
    }
    #expect(AppModel.radiatorControlReason(for: nil) == nil)
}

@Test func radiatorConfirmationIsBackwardCompatibleAndDoesNotAuthorizePump() throws {
    let old = Data(#"{"cpuIndex":1,"pumpIndex":5,"confirmed":false}"#.utf8)
    var mapping = try JSONDecoder().decode(MotherboardMappingSettings.self, from: old)
    #expect(mapping.confirmedIndex(for: .cpu) == nil)
    #expect(mapping.confirmedIndex(for: .pump) == nil)
    mapping.confirmedCPUIndex = 1
    #expect(mapping.confirmedIndex(for: .cpu) == 1)
    #expect(mapping.confirmedIndex(for: .pump) == nil)
    mapping.cpuIndex = 4
    #expect(mapping.confirmedIndex(for: .cpu) == nil)
    mapping.cpuIndex = 5
    mapping.confirmedCPUIndex = 5
    #expect(mapping.confirmedIndex(for: .cpu) == nil)
    mapping.cpuIndex = 1
    mapping.confirmed = true
    #expect(mapping.confirmedIndex(for: .cpu) == 1)
    #expect(mapping.confirmedIndex(for: .pump) == 5)
    mapping.cpuIndex = 7
    #expect(mapping.confirmedIndex(for: .cpu) == nil)
}

private func radiatorHelper(_ directory: URL, behavior: String = "normal") throws -> MotherboardService {
    let helper = directory.appendingPathComponent("board.py")
    try """
    import json,pathlib,sys
    root=pathlib.Path(__file__).parent
    behavior=sys.argv[1]
    fans=[dict(index=i,name='Header '+str(i),rpm=1400 if i==1 else 3300,
               duty=53 if i==1 else 100,automatic=True,rawDuty=135 if i==1 else 255)
          for i in (1,4,5)]
    for line in sys.stdin:
        req=json.loads(line)
        with (root/'requests').open('a') as f: f.write(json.dumps(req)+'\\n')
        data={'id':req['id']}
        if req['action']=='set':
            if behavior=='denied': data['error']='injected authorization denied'
            elif behavior!='mismatch':
                fan=next(f for f in fans if f['index']==req['index'])
                fan.update(duty=req['percent'],automatic=False,rpm=req['percent']*25)
        elif req['action']=='restore':
            fan=next(f for f in fans if f['index']==req['index'])
            fan.update(duty=53,automatic=True,rpm=1400)
        elif req['action']=='restoreAll':
            for fan in fans: fan['automatic']=True
        data['snapshot']={'driverVersion':'0.7.2','chipID':54315,'fans':fans}
        print(json.dumps(data),flush=True)
    """.write(to: helper, atomically: true, encoding: .utf8)
    return MotherboardService(helperExecutable: URL(fileURLWithPath: "/usr/bin/python3"),
                              helperArguments: [helper.path, behavior], requestTimeout: 3)
}

private func radiatorRequests(_ directory: URL) throws -> [[String: Any]] {
    let path = directory.appendingPathComponent("requests")
    guard FileManager.default.fileExists(atPath: path.path) else { return [] }
    return try String(contentsOf: path, encoding: .utf8).split(separator: "\n").map {
        try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
    }
}

@Test @MainActor func radiatorMonitoringNeverTakesOverAndWritesOnlyConfirmedCPU() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = try radiatorHelper(directory)
    let settings = SettingsStore(baseDirectory: directory)
    settings.value.temporaryMotherboardControl = true
    settings.value.motherboardMapping = MotherboardMappingSettings(cpuIndex: 1, pumpIndex: 5)
    let model = AppModel(settingsStore: settings, historyStore: HistoryStore(baseDirectory: directory),
                         motherboard: service, fanServiceInstalled: { false })
    await model.prepareRadiatorControl()
    #expect(try radiatorRequests(directory).isEmpty)
    settings.value.motherboardMapping?.confirmedCPUIndex = 1
    await model.prepareRadiatorControl()
    #expect(model.radiatorFan?.automatic == true)
    #expect(model.motherboardCPUTarget == 53)
    #expect(try radiatorRequests(directory).map { $0["action"] as! String } == ["initialize"])

    for invalid in [29.0, 101, Double.nan] {
        model.motherboardCPUTarget = invalid
        await model.applyMotherboard(.cpu)
    }
    model.motherboardPumpTarget = 80
    await model.applyMotherboard(.pump)
    #expect(try radiatorRequests(directory).count == 1)

    for valid in [30.0, 100] {
        model.motherboardCPUTarget = valid
        await model.applyMotherboard(.cpu)
        #expect(model.motherboardError == nil)
        #expect(model.radiatorFan?.duty == Int(valid))
        #expect(model.radiatorFan?.automatic == false)
    }
    // A read must not move a target being edited in the panel.
    model.motherboardCPUTarget = 42
    await model.prepareRadiatorControl()
    #expect(model.motherboardCPUTarget == 42)
    await model.restoreRadiatorAutomatic()
    #expect(model.radiatorFan?.automatic == true)
    #expect(model.motherboardCPUTarget == 53)
    let writes = try radiatorRequests(directory).filter { ["set", "restore"].contains($0["action"] as? String ?? "") }
    #expect(writes.count == 3)
    #expect(writes.allSatisfy { $0["index"] as? Int == 1 })
    #expect(writes.filter { $0["action"] as? String == "set" }.allSatisfy { $0["role"] as? String == "cpu" })
    settings.value.motherboardMapping?.cpuIndex = 4
    await model.applyMotherboard(.cpu)
    #expect(try radiatorRequests(directory).filter { $0["action"] as? String == "set" }.count == 2)
    try await service.shutdown()
}

@Test @MainActor func radiatorDeniedAndUnconfirmedWritesRemainVisible() async throws {
    for behavior in ["denied", "mismatch"] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try radiatorHelper(directory, behavior: behavior)
        let settings = SettingsStore(baseDirectory: directory)
        settings.value.temporaryMotherboardControl = true
        settings.value.motherboardMapping = MotherboardMappingSettings(cpuIndex: 1, pumpIndex: 5, confirmedCPUIndex: 1)
        let model = AppModel(settingsStore: settings, historyStore: HistoryStore(baseDirectory: directory),
                             motherboard: service, fanServiceInstalled: { false })
        await model.prepareRadiatorControl()
        model.motherboardCPUTarget = 30
        await model.applyMotherboard(.cpu)
        #expect(model.motherboardError != nil)
        #expect(model.radiatorFan?.automatic != false)
        if behavior == "denied" {
            #expect(model.radiatorFan == nil)
            #expect(!model.canControlRadiator)
        }
        try await service.shutdown()
    }
}

@MainActor
private struct CoolingRig {
    let directory: URL
    let store: SettingsStore
    let model: AppModel
    let usb: LiquidctlService
    let board: MotherboardService

    // Simulated USB controller and motherboard; nothing here reaches hardware.
    init(usbDelay: Double = 0, smart: Bool = true, configure: (inout AppSettings) -> Void = { _ in }) async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("LiquidBarRig-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let helper = directory.appendingPathComponent("usb.py")
        try """
        import json,pathlib,sys,time
        root=pathlib.Path(__file__).parent
        devices={'smart':{'connected':\(smart ? "True" : "False"),'capabilities':['fan_control','lighting'],'channels':[]}}
        for line in sys.stdin:
            req=json.loads(line)
            with (root/'usb').open('a') as f: f.write(json.dumps(req)+'\\n')
            if req['action']!='status': time.sleep(\(usbDelay))
            print(json.dumps({'id':req['id'],'ok':True,'data':{'devices':devices,'fan_rpm':[900,800,700],'fan_duty':[50,50,50]}}),flush=True)
        """.write(to: helper, atomically: true, encoding: .utf8)
        usb = LiquidctlService(executable: URL(fileURLWithPath: "/usr/bin/python3"), helper: helper)
        board = try radiatorHelper(directory)
        store = SettingsStore(baseDirectory: directory)
        store.value.temporaryMotherboardControl = true
        store.value.motherboardMapping = MotherboardMappingSettings(cpuIndex: 1, pumpIndex: 5, confirmedCPUIndex: 1)
        configure(&store.value)
        model = AppModel(settingsStore: store, historyStore: HistoryStore(baseDirectory: directory),
                         liquidctl: usb, motherboard: board, fanServiceInstalled: { false })
        model.refreshNow()
        let ready = model
        try await wait { ready.radiatorFan != nil && ready.snapshot.connected == smart && (!smart || ready.snapshot.hasSmart) }
    }

    func wait(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(condition())
    }

    func usbWrites(_ action: String) throws -> [[String: Any]] {
        let path = directory.appendingPathComponent("usb")
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        return try String(contentsOf: path, encoding: .utf8).split(separator: "\n").map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
        }.filter { $0["action"] as? String == action }
    }

    func applied() throws -> [[Int]] { try usbWrites("apply").map { $0["fans"] as! [Int] } }

    func radiatorWrites() throws -> [Int] {
        try radiatorRequests(directory).filter { $0["action"] as? String == "set" }.map { $0["percent"] as! Int }
    }

    func close() async throws {
        try await usb.stop()
        try await board.shutdown()
        try FileManager.default.removeItem(at: directory)
    }
}

@Test @MainActor func presetRadiatorTargetSurvivesTelemetryDuringSlowUSBWrite() async throws {
    let rig = try await CoolingRig(usbDelay: 1)
    #expect(rig.model.motherboardCPUTarget == 53)
    rig.model.applyPreset(.full)
    for _ in 0..<5 {
        await rig.model.prepareRadiatorControl()
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    try await rig.wait { !rig.model.busy && !rig.model.motherboardBusy && rig.model.radiatorFan?.duty == 100 }
    #expect(try rig.radiatorWrites() == [100])
    #expect(try rig.applied() == [[100, 100, 100]])
    #expect(rig.model.isPresetActive(.full))
    try await rig.close()
}

@Test @MainActor func telemetryDoesNotMoveRadiatorSliderBeingDragged() async throws {
    let rig = try await CoolingRig()
    rig.model.editRadiatorTarget(80)
    await rig.model.prepareRadiatorControl()
    #expect(rig.model.motherboardCPUTarget == 80)
    await rig.model.applyMotherboard(.cpu)
    #expect(try rig.radiatorWrites() == [80])
    try await rig.close()
}

@Test @MainActor func presetHighlightFollowsActualRadiatorControl() async throws {
    let rig = try await CoolingRig { $0.lastPreset = .full }
    // After a restart the BIOS owns the radiator, so the saved preset is not in effect.
    #expect(!rig.model.isPresetActive(.full))
    rig.model.applyPreset(.full)
    try await rig.wait { !rig.model.busy && rig.model.isPresetActive(.full) && rig.model.radiatorFan?.duty == 100 }
    rig.model.editRadiatorTarget(40)
    await rig.model.applyMotherboard(.cpu)
    #expect(rig.store.value.lastPreset == nil)
    try await rig.close()
}

@Test @MainActor func presetsControlRadiatorWithoutSmartDevice() async throws {
    let rig = try await CoolingRig(smart: false)
    #expect(rig.model.canApplyPreset)
    rig.model.applyPreset(.performance)
    try await rig.wait { rig.model.radiatorFan?.duty == 80 }
    #expect(try rig.applied().isEmpty)
    try await rig.close()
}

@Test @MainActor func draggingOneFanOutOfCurveModeKeepsDraggedValue() async throws {
    let rig = try await CoolingRig { $0.fanCurve = FanCurveSettings(enabled: true) }
    rig.model.editFanTarget(index: 0, value: 80)
    rig.model.applyFan(index: 0)
    try await rig.wait { (try? rig.applied().count) == 1 && !rig.model.busy }
    #expect(try rig.applied() == [[80, 50, 50]])
    #expect(rig.store.value.manualFanDuty == [80, 50, 50])
    #expect(rig.store.value.fanCurve?.enabled == false)
    try await rig.close()
}

@Test @MainActor func emergencyRecoveryKeepsTrimAndNewerUserChoice() async throws {
    let rig = try await CoolingRig {
        $0.automaticEmergencyBoost = true
        $0.fanDutyTrim = [0, 0, -10]
    }
    func settle(_ count: Int) async throws {
        try await rig.wait { (try? rig.applied().count) == count && !rig.model.busy && !rig.model.motherboardBusy }
    }
    rig.model.applyPreset(.performance)
    try await settle(1)
    rig.model.transition(to: .critical)
    try await settle(2)
    rig.model.transition(to: .normal)
    try await settle(3)
    #expect(try rig.applied() == [[75, 75, 65], [100, 100, 100], [75, 75, 65]])

    rig.model.transition(to: .critical)
    try await settle(4)
    rig.model.applyPreset(.quiet)
    try await settle(5)
    rig.model.transition(to: .normal)
    try await Task.sleep(nanoseconds: 300_000_000)
    #expect(try rig.applied().count == 5)
    #expect(try rig.applied().last == [35, 35, 30])
    try await rig.close()
}

@Test @MainActor func rapidTrimStepsSendFinalValueAndKeepPreset() async throws {
    let rig = try await CoolingRig(usbDelay: 0.5)
    rig.model.applyPreset(.daily)
    for trim in 1...5 {
        rig.store.value.fanDutyTrim = [0, 0, -trim]
        rig.model.applyFanTrimIfNeeded()
    }
    try await rig.wait { (try? rig.applied().count) == 2 && !rig.model.busy }
    #expect(try rig.applied() == [[50, 50, 50], [50, 50, 45]])
    #expect(rig.store.value.lastPreset == .daily)
    try await rig.close()
}

@Test @MainActor func lightingWaitsForBusyDeviceAndRemembersEachChannel() async throws {
    let rig = try await CoolingRig(usbDelay: 1.2)
    let red = LightingSettings(channel: "led1", red: 1, green: 0, blue: 0)
    let blue = LightingSettings(channel: "led2", red: 0, green: 0, blue: 1)
    rig.model.applyPreset(.daily)
    async let first = rig.model.applyLighting(["smart": red])
    async let second = rig.model.applyLighting(["smart": blue])
    let results = await [first, second]
    #expect(results == [true, true])
    #expect(try rig.usbWrites("lighting").count == 2)
    #expect(rig.store.value.lightingSettings(for: "smart", channel: "led1") == red)
    #expect(rig.store.value.lightingSettings(for: "smart", channel: "led2") == blue)
    #expect(rig.store.value.lightingToRestore(for: "smart") == [red, blue])
    try await rig.close()
}

@Test func radiatorCurveDutyStaysInServiceLimits() {
    #expect(FanCurveSettings.radiatorDuty(base: 50, temperature: 40) == 50)
    #expect(FanCurveSettings.radiatorDuty(base: 20, temperature: 40) == 30)
    // A custom curve below 100% at 75°C would make the fan service restore BIOS control.
    #expect(FanCurveSettings.radiatorDuty(base: 80, temperature: 75) == 100)
    #expect(FanCurveSettings.radiatorDuty(base: 80, temperature: nil) == 100)
    #expect(FanCurveSettings.radiatorDuty(base: 80, temperature: .nan) == 100)
    // A curve saved without the radiator choice does not drive it until migrated.
    var old = try? JSONDecoder().decode(FanCurveSettings.self, from: Data(
        #"{"enabled":true,"coolTemperature":40,"hotTemperature":80,"minimumDuty":35,"maximumDuty":100}"#.utf8))
    #expect(old?.drivesRadiator == false)
    _ = old?.migrateLegacyDefaults()
    #expect(old?.drivesRadiator == true)
    #expect(old?.duty(for: 60) == 100)
}

private func bothFollow(_ settings: inout AppSettings) {
    var curve = FanCurveSettings(enabled: true)
    curve.radiatorFollows = true
    settings.fanCurve = curve
}

@Test @MainActor func curveDrivesRadiatorWithTheSameDampedDuty() async throws {
    let rig = try await CoolingRig(configure: bothFollow)
    rig.model.injectCPUTemperature(55)
    await rig.model.updateAutomaticControls()
    #expect(try rig.radiatorWrites() == [83])
    #expect(try rig.applied() == [[83, 83, 83]])
    #expect(rig.model.radiatorMode == .curve)
    // A steady duty is not rewritten.
    await rig.model.updateAutomaticControls()
    #expect(try rig.radiatorWrites() == [83])
    rig.model.injectCPUTemperature(62)
    await rig.model.updateAutomaticControls()
    #expect(try rig.radiatorWrites() == [83, 100])
    // A small dip holds full speed on the radiator too.
    rig.model.injectCPUTemperature(59.5)
    await rig.model.updateAutomaticControls()
    #expect(try rig.radiatorWrites() == [83, 100])
    #expect(rig.model.radiatorFan?.duty == 100)
    try await rig.close()
}

@Test @MainActor func radiatorStaysOutOfCurveWhenFollowingIsOff() async throws {
    let rig = try await CoolingRig { $0.fanCurve = FanCurveSettings(enabled: true) }
    rig.model.injectCPUTemperature(55)
    await rig.model.updateAutomaticControls()
    #expect(try rig.applied() == [[83, 83, 83]])
    #expect(try rig.radiatorWrites().isEmpty)
    #expect(rig.model.radiatorFan?.automatic == true)
    #expect(rig.model.radiatorMode == .motherboard)
    try await rig.close()
}

@Test @MainActor func radiatorFollowsCurveWhileNZXTStaysManual() async throws {
    let rig = try await CoolingRig {
        var curve = FanCurveSettings()
        curve.radiatorFollows = true
        $0.fanCurve = curve
    }
    let before = try rig.applied().count
    rig.model.injectCPUTemperature(55)
    await rig.model.updateAutomaticControls()
    #expect(try rig.radiatorWrites() == [83])
    #expect(try rig.applied().count == before)
    #expect(rig.store.value.fanCurve?.enabled == false)
    try await rig.close()
}

@Test @MainActor func manualRadiatorCommandLeavesOnlyTheRadiatorCurve() async throws {
    let rig = try await CoolingRig(configure: bothFollow)
    rig.model.injectCPUTemperature(55)
    await rig.model.updateAutomaticControls()
    rig.model.editRadiatorTarget(40)
    // A drag in progress is the user's: the curve does not overwrite it.
    rig.model.injectCPUTemperature(62)
    await rig.model.updateAutomaticControls()
    #expect(try rig.radiatorWrites() == [83])
    #expect(try rig.applied().last == [100, 100, 100])
    await rig.model.applyMotherboard(.cpu)
    #expect(try rig.radiatorWrites() == [83, 40])
    #expect(rig.model.radiatorMode == .manual)
    // The NZXT fans stay on the curve.
    #expect(rig.store.value.fanCurve?.enabled == true)
    #expect(rig.store.value.fanCurve?.drivesRadiator == false)
    await rig.model.updateAutomaticControls()
    #expect(try rig.radiatorWrites() == [83, 40])

    // Choosing the curve again puts only the radiator back on it.
    rig.model.setRadiatorFollowsCurve()
    try await rig.wait { !rig.model.motherboardBusy && (try? rig.radiatorWrites().count) == 3 }
    #expect(try rig.radiatorWrites() == [83, 40, 100])
    #expect(rig.model.radiatorMode == .curve)

    await rig.model.restoreRadiatorAutomatic()
    #expect(rig.model.radiatorFan?.automatic == true)
    #expect(rig.model.radiatorMode == .motherboard)
    #expect(rig.store.value.fanCurve?.enabled == true)
    try await rig.close()
}

@Test @MainActor func presetTakesBothNZXTAndRadiatorOffTheCurve() async throws {
    let rig = try await CoolingRig(configure: bothFollow)
    rig.model.applyPreset(.performance)
    try await rig.wait {
        !rig.model.busy && !rig.model.motherboardBusy && (try? rig.radiatorWrites().count) == 1
    }
    #expect(try rig.radiatorWrites() == [80])
    #expect(rig.store.value.fanCurve?.enabled == false)
    #expect(rig.store.value.fanCurve?.drivesRadiator == false)
    #expect(rig.model.radiatorMode == .manual)
    try await rig.close()
}
