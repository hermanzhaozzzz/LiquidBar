import AppKit
import Combine
import Foundation
import FanControlShared
import ServiceManagement

enum FanServiceHealth: Equatable {
    case notInstalled
    case installed
    case needsUpdate
    case needsRestart
}

struct PermissionAudit: Equatable {
    var notificationsMissing: Bool
    var loginItemMissing: Bool
    var fanServiceNeedsUpdate: Bool
    var fanServiceNeedsRestart: Bool

    var needsAttention: Bool {
        notificationsMissing || loginItemMissing || fanServiceNeedsUpdate || fanServiceNeedsRestart
    }

    var fingerprint: String {
        let fan = fanServiceNeedsRestart ? 2 : (fanServiceNeedsUpdate ? 1 : 0)
        return [
            "notifications=\(notificationsMissing ? 1 : 0)",
            "login=\(loginItemMissing ? 1 : 0)",
            "fan=\(fan)@\(AppVersion.current)#\(AppVersion.build)",
        ].joined(separator: ";")
    }

    // Only the fan-service component needs its own pane; other shortfalls start at permissions.
    var onboardingStep: Int {
        (fanServiceNeedsUpdate || fanServiceNeedsRestart)
            && !notificationsMissing && !loginItemMissing ? 1 : 2
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var snapshot = DeviceSnapshot.unavailable
    @Published private(set) var cpuTemperature: Double?
    @Published private(set) var cpuPower: Double?
    @Published private(set) var cpuUtilization: Double?
    @Published private(set) var gpuSnapshot = GPUSnapshot.unavailable
    @Published private(set) var displayError: String?
    @Published private(set) var displayLastSent: Date?
    @Published private(set) var motherboardSnapshot: MotherboardFanSnapshot?
    @Published private(set) var motherboardError: String?
    @Published private(set) var motherboardTestResult: String?
    @Published private(set) var aioPumpRPM: Int?
    @Published private(set) var aioPumpDuty: Int?
    @Published private(set) var aioPumpAutomatic: Bool?
    @Published private(set) var fanServiceStatus: FanControlStatus?
    @Published private(set) var fanServiceHealth: FanServiceHealth =
        FanServiceInspector.inspect()
    @Published var motherboardCPUTarget = 50.0
    @Published var motherboardPumpTarget = 100.0
    @Published private(set) var severity: AlertSeverity = .normal
    @Published private(set) var lastError: String?
    @Published private(set) var loginItemStatus: SMAppService.Status = .notRegistered
    @Published var fanTargets = [50.0, 50.0, 50.0]
    @Published private(set) var radiatorAutomaticOverride: Bool?
    @Published var selectedRange: ChartRange = .fifteenMinutes
    @Published var popoverOpen = false
    @Published var busy = false
    @Published var motherboardBusy = false

    let settingsStore: SettingsStore
    let historyStore: HistoryStore
    lazy var notifications = NotificationManager()

    private let liquidctl: LiquidctlService
    private let smc = SMCReader()
    private let motherboard: MotherboardService
    private let privilegedFans = PrivilegedFanService()
    private let fanServiceInstalled: () -> Bool
    // CPU telemetry never shares the actor/process that may await fan-control authorization.
    private let cpuTelemetry = MotherboardService()
    // Read-only pump monitor; separate from CPU telemetry so polling never
    // initializes the SuperIO window unless the user opens the panel.
    private let pumpTelemetry = MotherboardService()
    private let cpuLoad = SystemCPULoad()
    private let gpuReader = GPUReader()
    private var commandError: String?
    private var lastCurveDuty: Int?
    private var curveDamper = FanCurveDamper()
    private var lastRadiatorCurveDuty: Int?
    private var lastRadiatorCurveWrite = Date.distantPast
    private var lastCurveDuties: [Int]?
    private var lastCurveWrite = Date.distantPast
    private var motherboardInitialized = false
    private var persistentSessionPrepared = false
    private var motherboardReadAt: Date?
    private var suspended = false
    private var cpuTask: Task<Void, Never>?
    private var gpuTask: Task<Void, Never>?
    private var powerTask: Task<Void, Never>?
    private var motherboardTask: Task<Void, Never>?
    private var cpuReadAt: Date?
    private var powerReadAt: Date?
    private var boardTemperature: Double?
    private var boardPower: Double?
    private var deviceTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    private var failureStartedAt: Date?
    private var didNotifyDeviceFailure = false
    private var candidateSeverity: AlertSeverity = .normal
    private var candidateStartedAt = Date()
    private var recoveryStartedAt: Date?
    private var emergencyBoostActive = false
    // A poll that started before a radiator command must not overwrite its target.
    private var radiatorCommandGeneration = 0
    // Set while a slider holds a value that has not been applied yet.
    private var radiatorTargetEdited = false
    private var fanTargetsEdited = false
    private var trimTask: Task<Void, Never>?
    private var lightingTask: Task<Bool, Never>?
    private var lastHistoryAt = Date.distantPast
    private var started = false

    init(settingsStore: SettingsStore? = nil, historyStore: HistoryStore? = nil,
         liquidctl: LiquidctlService? = nil, motherboard: MotherboardService? = nil,
         fanServiceInstalled: @escaping () -> Bool = { PrivilegedFanService.isInstalled }) {
        self.liquidctl = liquidctl ?? LiquidctlService()
        self.motherboard = motherboard ?? MotherboardService()
        self.fanServiceInstalled = fanServiceInstalled
        let resolvedSettingsStore = settingsStore ?? SettingsStore()
        let resolvedHistoryStore = historyStore ?? HistoryStore()
        self.settingsStore = resolvedSettingsStore
        self.historyStore = resolvedHistoryStore
        let settings = resolvedSettingsStore.value
        if let presetID = settings.lastPreset, let preset = settings.presets[presetID] {
            fanTargets = Array(repeating: Double(preset.fanDuty), count: 3)
        } else {
            fanTargets = settings.manualFanDuty.map(Double.init)
        }
    }

    deinit {
        cpuTask?.cancel()
        gpuTask?.cancel()
        powerTask?.cancel()
        motherboardTask?.cancel()
        deviceTask?.cancel()
        pumpTask?.cancel()
        trimTask?.cancel()
    }

    var menuBarText: String {
        menuBarItems.map(\.accessibilityText).joined(separator: "  ")
    }

    var menuBarItems: [MenuBarTemperatureItem] {
        Self.menuBarItems(
            cpuTemperature: ThermalPolicy.freshReading(cpuTemperature, sampledAt: cpuReadAt),
            gpuTemperature: gpuReading?.temperature,
            temperatureDisplay: settingsStore.value.menuBarTemperatureDisplay ?? .cpu,
            thresholds: settingsStore.value.thresholds
        )
    }

    static func formatMenuBarText(
        cpuTemperature: Double?,
        gpuTemperature: Double? = nil,
        temperatureDisplay: MenuBarTemperatureDisplay = .cpu
    ) -> String {
        menuBarItems(cpuTemperature: cpuTemperature, gpuTemperature: gpuTemperature,
                     temperatureDisplay: temperatureDisplay)
            .map(\.accessibilityText).joined(separator: "  ")
    }

    static func menuBarItems(cpuTemperature: Double?,
                             gpuTemperature: Double? = nil, temperatureDisplay: MenuBarTemperatureDisplay = .cpu,
                             thresholds: AlertThresholds = AlertThresholds()) -> [MenuBarTemperatureItem] {
        var items: [MenuBarTemperatureItem] = []
        if temperatureDisplay != .gpu {
            items.append(MenuBarTemperatureItem(sensor: .cpu, temperature: cpuTemperature, thresholds: thresholds))
        }
        if temperatureDisplay != .cpu {
            items.append(MenuBarTemperatureItem(sensor: .gpu, temperature: gpuTemperature, thresholds: thresholds))
        }
        return items
    }

    var chartSamples: [HistorySample] {
        historyStore.samples(in: selectedRange)
    }

    var gpuReading: GPUReading? { gpuSnapshot.primaryReading() }

    func start() {
        guard !started else { return }
        started = true
        AppLogger.shared.log("LiquidBar started")
        Task {
            await notifications.refreshAuthorization()
            refreshLoginItemStatus()
            if settingsStore.value.launchAtLogin { configureLaunchAtLogin(enabled: true) }
        }
        startLoops()
        Task {
            await prepareRadiatorControl()
            await refreshDevice()
            await restoreSavedCoolingState()
            await restoreLighting()
        }
    }

    // Runs once per launch: ask only for missing permissions, and re-register a lost
    // login item only when the user still wants it. Never nags for an unchanged shortfall.
    func auditPermissions() async -> PermissionAudit {
        await notifications.refreshAuthorization()
        refreshLoginItemStatus()

        if notifications.authorizationStatus == .notDetermined {
            let granted = await notifications.requestAuthorization()
            settingsStore.value.notificationsEnabled = granted
        }

        if settingsStore.value.launchAtLogin,
           loginItemStatus == .notRegistered || loginItemStatus == .notFound {
            configureLaunchAtLogin(enabled: true)
        }

        if persistentFanServiceInstalled && !usesTemporaryMotherboardControl {
            await prepareRadiatorControl()
        }

        let notificationsMissing = settingsStore.value.notificationsEnabled
            && notifications.authorizationStatus != .authorized
        let loginItemMissing = settingsStore.value.launchAtLogin
            && loginItemStatus != .enabled
        let inspected = FanServiceInspector.inspect()
        return PermissionAudit(
            notificationsMissing: notificationsMissing,
            loginItemMissing: loginItemMissing,
            fanServiceNeedsUpdate: inspected == .needsUpdate,
            fanServiceNeedsRestart: inspected == .needsRestart
        )
    }

    // Used by the --ui-preview development flag so layout work never touches hardware.
    func loadPreviewState() {
        cpuTemperature = 58.4
        cpuPower = 92
        cpuUtilization = 37
        snapshot = DeviceSnapshot(
            timestamp: Date(),
            fanRPM: [980, 1020, nil],
            fanDuty: [50, 50, nil],
            fanModes: ["manual", "manual", nil],
            noiseLevel: nil,
            connected: true,
            devices: [
                "smart": DeviceCapability(
                    connected: true,
                    capabilities: ["fan_control", "lighting"],
                    channels: ["led1", "led2", "sync"]
                ),
                "aura": DeviceCapability(
                    connected: true,
                    capabilities: ["lighting"],
                    channels: ["sync", "led1", "led2", "led3", "led4"]
                ),
            ],
            errors: [:]
        )
        gpuSnapshot = GPUSnapshot(sampledAt: Date(), devices: [
            GPUReading(id: 1, name: "Radeon RX 5700 XT", temperature: 54,
                       fanRPM: 1100, fanPercent: 32, powerWatts: 140),
        ])
        fanTargets = [50, 50, 50]
        fanServiceStatus = FanControlStatus(
            cpuIndex: 1, chipID: 54315, driverVersion: "0.7.2",
            rpm: 1448, duty: 53, automatic: true, temperature: 61.9,
            controlledByThisConnection: false, lastReason: "startup"
        )
        cpuReadAt = Date()
        powerReadAt = Date()
    }

    func stop(ignoringFanService: Bool = false) async -> Bool {
        suspended = true
        cpuTask?.cancel()
        gpuTask?.cancel()
        gpuSnapshot = .unavailable
        powerTask?.cancel()
        motherboardTask?.cancel()
        deviceTask?.cancel()
        pumpTask?.cancel()
        pumpTask = nil
        aioPumpRPM = nil
        aioPumpDuty = nil
        aioPumpAutomatic = nil
        var shutdownErrors: [String] = []
        if !ignoringFanService {
            do { try await privilegedFans.shutdown() }
            catch { shutdownErrors.append("CPU fan service restore: \(error.localizedDescription)") }
        }
        do { try await motherboard.restoreAllOverrides() }
        catch { shutdownErrors.append("Motherboard restore: \(error.localizedDescription)") }
        do { try await motherboard.shutdown() }
        catch { shutdownErrors.append("Motherboard shutdown: \(error.localizedDescription)") }
        do { try await cpuTelemetry.shutdown() }
        catch { AppLogger.shared.log("CPU telemetry shutdown: \(error.localizedDescription)") }
        do { try await pumpTelemetry.shutdown() }
        catch { AppLogger.shared.log("Pump telemetry shutdown: \(error.localizedDescription)") }
        historyStore.flush()
        do { try await liquidctl.stop() }
        catch { shutdownErrors.append("USB shutdown: \(error.localizedDescription)") }
        if !shutdownErrors.isEmpty {
            commandError = shutdownErrors.joined(separator: "\n")
            lastError = commandError
            AppLogger.shared.log("Safety shutdown unconfirmed: \(commandError!)")
            snapshot = .unavailable
            motherboardSnapshot = nil
            boardPower = nil
            boardTemperature = nil
            powerReadAt = nil
            cpuTemperature = nil
            cpuPower = nil
            cpuUtilization = nil
            cpuReadAt = nil
            startCPULoop(allowWhileSuspended: true)
            return false
        }
        AppLogger.shared.log("LiquidBar stopped")
        return true
    }

    func handleSleep() async {
        suspended = true
        stopPumpMonitoring()
        gpuSnapshot = .unavailable
        do { try await privilegedFans.shutdown() }
        catch { motherboardError = error.localizedDescription }
        do { try await motherboard.restoreAllOverrides() }
        catch { motherboardError = error.localizedDescription }
        do { try await liquidctl.stop() }
        catch { commandError = error.localizedDescription; lastError = commandError }
    }

    func setPopoverOpen(_ open: Bool) {
        popoverOpen = open
        if open {
            radiatorTargetEdited = false
            fanTargetsEdited = false
        }
        if open { startPumpMonitoring() } else { stopPumpMonitoring() }
    }

    // Read-only AIO_PUMP telemetry for the panel. Explicitly initializes the
    // motherboard engine only while the panel is open; CPU polling stays pure.
    private func startPumpMonitoring() {
        guard pumpTask == nil, !suspended else { return }
        let index = settingsStore.value.motherboardMapping?.pumpIndex ?? 5
        pumpTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.pumpTelemetry.initializeFans()
            } catch {
                self.clearPumpReading()
                self.pumpTask = nil
                return
            }
            while !Task.isCancelled {
                do {
                    let snapshot = try await self.pumpTelemetry.readFans()
                    if let pump = snapshot.fans.first(where: { $0.index == index }) {
                        self.aioPumpRPM = pump.rpm
                        self.aioPumpDuty = pump.duty
                        self.aioPumpAutomatic = pump.automatic
                    } else {
                        self.clearPumpReading()
                    }
                } catch {
                    self.clearPumpReading()
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
            self.pumpTask = nil
        }
    }

    private func stopPumpMonitoring() {
        pumpTask?.cancel()
        pumpTask = nil
        clearPumpReading()
        Task { try? await pumpTelemetry.shutdown() }
    }

    private func clearPumpReading() {
        aioPumpRPM = nil
        aioPumpDuty = nil
        aioPumpAutomatic = nil
    }

    #if DEBUG
    // Tests drive the curve with a known reading instead of this machine's SMC.
    func injectCPUTemperature(_ value: Double?) {
        cpuTemperature = value
        cpuReadAt = value == nil ? nil : Date()
    }
    #endif

    func refreshNow() {
        Task { await refreshDevice() }
        Task { await prepareRadiatorControl() }
        refreshCPU()
        Task { await refreshGPU() }
    }

    func handleWake() {
        suspended = false
        lastCurveDuty = nil
        curveDamper.reset()
        lastRadiatorCurveDuty = nil
        lastRadiatorCurveWrite = .distantPast
        Task {
            busy = true
            defer { busy = false }
            do {
                try await liquidctl.reconnect()
                await refreshDevice()
                await restoreSavedCoolingState()
                await restoreLighting()
                await prepareRadiatorControl()
            } catch {
                lastError = error.localizedDescription
                AppLogger.shared.log("wake recovery failed: \(error.localizedDescription)")
            }
        }
    }

    func editFanTarget(index: Int, value: Double) {
        fanTargetsEdited = true
        if settingsStore.value.linkedFans {
            fanTargets = Array(repeating: value, count: 3)
        } else {
            fanTargets[index] = value
        }
    }

    func editRadiatorTarget(_ value: Double) {
        guard value != motherboardCPUTarget else { return }
        radiatorTargetEdited = true
        motherboardCPUTarget = value
    }

    func applyFan(index: Int) {
        fanTargetsEdited = false
        guard fanTargets.indices.contains(index), snapshot.hasSmart, !busy else { return }
        emergencyBoostActive = false
        let wasCurve = settingsStore.value.fanCurve?.enabled == true
        let frozenDuties = lastCurveDuties ?? (0..<3).map { channel in
            min(100, max(30, snapshot.fanDuty[channel] ?? Int(fanTargets[channel].rounded())))
        }
        disableNZXTCurve()
        if settingsStore.value.linkedFans {
            fanTargets = Array(repeating: fanTargets[index], count: 3)
            applyManualState()
            return
        }
        let duty = min(100, max(30, Int(fanTargets[index].rounded())))
        if wasCurve {
            fanTargets = frozenDuties.map(Double.init)
        }
        fanTargets[index] = Double(duty)
        let duties = fanTargets.map { Int($0.rounded()) }
        settingsStore.value.lastPreset = nil
        settingsStore.value.manualFanDuty = duties
        Task {
            await performWrite {
                // Leaving the curve freezes the other channels at its compensated
                // output in the same write, without the helper's full-speed override.
                if wasCurve { try await self.liquidctl.apply(fans: duties, curve: false) }
                else { try await self.liquidctl.setFan(index: index + 1, duty: duty) }
            }
        }
    }

    func applyPreset(_ id: PresetID) {
        guard let preset = settingsStore.value.presets[id], !busy, !motherboardBusy else { return }
        let duties = settingsStore.value.fanDuties(base: preset.fanDuty)
        // A preset sets both NZXT and the radiator by hand.
        disableNZXTCurve()
        if radiatorMappingConfirmed { leaveRadiatorCurve() }
        emergencyBoostActive = false
        fanTargetsEdited = false
        fanTargets = Array(repeating: Double(preset.fanDuty), count: 3)
        settingsStore.value.lastPreset = id
        settingsStore.value.manualFanDuty = duties
        // USB and motherboard writes are independent: a slow USB write must not
        // delay the radiator, and telemetry must not replace the chosen duty.
        if snapshot.hasSmart {
            Task { await performWrite { try await self.liquidctl.apply(fans: duties) } }
        }
        if radiatorMappingConfirmed {
            let radiator = min(100, max(30, preset.radiatorDuty ?? 55))
            Task {
                if usesTemporaryMotherboardControl && !motherboardInitialized {
                    await prepareRadiatorControl()
                }
                await writeMotherboard(.cpu, target: Double(radiator), keepsPreset: true)
            }
        }
    }

    var canApplyPreset: Bool {
        !busy && !motherboardBusy && (snapshot.hasSmart || canControlRadiator)
    }

    // A highlighted preset is a claim about both targets. The radiator returns to
    // BIOS control after a restart, wake or thermal fallback, so check its readback.
    func isPresetActive(_ id: PresetID) -> Bool {
        guard settingsStore.value.lastPreset == id else { return false }
        guard radiatorMappingConfirmed, radiatorAutomaticOverride != false else { return true }
        let target = settingsStore.value.presets[id]?.radiatorDuty ?? 55
        guard let fan = radiatorFan else { return false }
        return !fan.automatic && abs(fan.duty - target) <= 1
    }

    func identifyFan(_ index: Int) {
        guard snapshot.hasSmart, !busy else { return }
        Task { await performWrite { try await self.liquidctl.identifyFan(index: index + 1) } }
    }

    func updateNotifications(enabled: Bool) {
        settingsStore.value.notificationsEnabled = enabled
        guard enabled else { return }
        Task {
            if notifications.authorizationStatus == .notDetermined {
                let granted = await notifications.requestAuthorization()
                if !granted { settingsStore.value.notificationsEnabled = false }
            } else {
                await notifications.refreshAuthorization()
                if notifications.authorizationStatus != .authorized {
                    settingsStore.value.notificationsEnabled = false
                }
            }
        }
    }

    func refreshNotificationAuthorization() {
        Task { await notifications.refreshAuthorization() }
    }

    func updateLaunchAtLogin(enabled: Bool) {
        settingsStore.value.launchAtLogin = enabled
        configureLaunchAtLogin(enabled: enabled)
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func copyDiagnostics() {
        let report = """
        LiquidBar \(AppVersion.current)
        macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        CPU: \(cpuTemperature.map { String(format: "%.1f °C", $0) } ?? "unavailable")
        GPU: \(gpuReading?.name ?? "unavailable")
        GPU temperature: \(gpuReading?.temperature.map { String(format: "%.1f °C", $0) } ?? "unavailable")
        GPU fan: \(gpuReading?.fanRPM.map(String.init) ?? "--") rpm (monitoring only)
        Fans: \(snapshot.fanRPM.map { $0.map(String.init) ?? "--" }.joined(separator: ", ")) rpm
        Pump (AIO_PUMP, read-only): \(aioPumpRPM.map(String.init) ?? "--") rpm
        Noise: \(snapshot.noiseLevel.map(String.init) ?? "--") dB
        Connected: \(snapshot.connected)
        Last error: \(lastError ?? "none")

        Recent log:
        \(AppLogger.shared.contents())
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
    }

    func clearLog() {
        AppLogger.shared.clear()
    }

    private func startLoops() {
        startCPULoop()
        gpuTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshGPU()
                let interval = self?.settingsStore.value.samplingProfile?.telemetryInterval ?? 2
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
        startDeviceLoops()
    }

    private func refreshGPU() async {
        guard !suspended else { return }
        let reading = await gpuReader.read()
        guard !suspended, !Task.isCancelled else { return }
        gpuSnapshot = reading
    }

    private func startCPULoop(allowWhileSuspended: Bool = false) {
        cpuTask?.cancel()
        cpuTask = Task { [weak self] in
            while !Task.isCancelled {
                if self?.suspended == false || allowWhileSuspended { self?.refreshCPU() }
                let interval = self?.settingsStore.value.samplingProfile?.telemetryInterval ?? 2
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    private func startDeviceLoops() {
        powerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.suspended {
                    do {
                        let metrics = try await self.cpuTelemetry.cpuMetrics()
                        self.boardPower = metrics.powerWatts
                        self.boardTemperature = metrics.temperature
                        self.powerReadAt = Date()
                    } catch {
                        self.boardPower = nil
                        self.boardTemperature = nil
                        self.powerReadAt = nil
                    }
                }
                let interval = self.settingsStore.value.samplingProfile?.telemetryInterval ?? 2
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
        motherboardTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.suspended && !self.motherboardBusy {
                    if !self.usesTemporaryMotherboardControl && self.persistentFanServiceInstalled {
                        await self.prepareRadiatorControl()
                    } else if self.motherboardInitialized {
                        await self.refreshMotherboard()
                    }
                }
                let interval = self.settingsStore.value.samplingProfile?.telemetryInterval ?? 2
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
        deviceTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.suspended {
                    await self.refreshDevice()
                    await self.updateAutomaticControls()
                }
                let profile = self.settingsStore.value.samplingProfile ?? .balanced
                let seconds = profile.deviceInterval(popoverOpen: self.popoverOpen)
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
        }
    }

    private func refreshCPU() {
        // Never await motherboard control here: its authorization dialog may remain
        // open while independent SMC monitoring and thermal protection must continue.
        cpuTemperature = smc?.cpuTemperature() ?? ThermalPolicy.freshReading(boardTemperature, sampledAt: powerReadAt)
        cpuReadAt = cpuTemperature == nil ? nil : Date()
        cpuPower = ThermalPolicy.freshReading(boardPower, sampledAt: powerReadAt)
        cpuUtilization = cpuLoad.sample()
        if Date().timeIntervalSince(lastHistoryAt) >= 5 {
            let recent = Date().timeIntervalSince(snapshot.timestamp) < 15 ? snapshot : .unavailable
            historyStore.append(cpuTemperature: cpuTemperature, snapshot: recent, gpu: gpuReading)
            lastHistoryAt = Date()
        }
        if !suspended { evaluateThermalState() }
    }

    private func refreshDevice() async {
        do {
            let newSnapshot = try await liquidctl.status()
            snapshot = newSnapshot
            updateErrorSummary()
            failureStartedAt = nil
            didNotifyDeviceFailure = false
            evaluateThermalState()
        } catch {
            snapshot = .unavailable
            lastError = error.localizedDescription
            AppLogger.shared.log("device read failed: \(error.localizedDescription)")
            if failureStartedAt == nil { failureStartedAt = Date() }
            if let failureStartedAt,
               Date().timeIntervalSince(failureStartedAt) >= 60,
               !didNotifyDeviceFailure {
                didNotifyDeviceFailure = true
                if settingsStore.value.notificationsEnabled {
                    notifications.sendDeviceError()
                }
            }
        }
    }

    private func updateErrorSummary() {
        let summary = snapshot.errors.keys.sorted().map { "\($0): \(snapshot.errors[$0]!)" }.joined(separator: "; ")
        lastError = commandError ?? (summary.isEmpty ? nil : summary)
    }

    private func applyManualState() {
        let base = min(100, max(30, Int((fanTargets.first ?? 50).rounded())))
        let fans = settingsStore.value.fanDuties(base: base)
        settingsStore.value.lastPreset = nil
        settingsStore.value.manualFanDuty = fans
        Task { await performWrite { try await self.liquidctl.apply(
            fans: self.snapshot.hasSmart ? fans : nil
        ) } }
    }

    private func restoreSavedCoolingState() async {
        let settings = settingsStore.value
        let fans: [Int]
        if let id = settings.lastPreset, let preset = settings.presets[id] {
            fans = settings.fanDuties(base: preset.fanDuty)
        } else {
            fans = settings.manualFanDuty
        }
        guard snapshot.hasSmart else { return }
        if settings.fanCurve?.enabled != true {
            if settings.manualFanDuty != fans { settingsStore.value.manualFanDuty = fans }
            await performWrite { try await self.liquidctl.apply(fans: fans) }
        }
    }

    @discardableResult
    private func performWrite(_ operation: @escaping () async throws -> Void) async -> Bool {
        busy = true
        defer { busy = false }
        do {
            try await operation()
            commandError = nil
            AppLogger.shared.log("device setting applied")
            await refreshDevice()
            return true
        } catch {
            commandError = error.localizedDescription
            lastError = commandError
            AppLogger.shared.log("device write failed: \(error.localizedDescription)")
            await refreshDevice()
            return false
        }
    }

    private func evaluateThermalState() {
        let thresholds = settingsStore.value.thresholds
        let instant = ThermalPolicy.instantaneousSeverity(
            cpu: cpuTemperature,
            thresholds: thresholds
        )
        let now = Date()

        if instant > severity {
            if candidateSeverity != instant {
                candidateSeverity = instant
                candidateStartedAt = now
            } else if now.timeIntervalSince(candidateStartedAt) >= thresholds.triggerDelay {
                transition(to: instant)
            }
            recoveryStartedAt = nil
            return
        }

        candidateSeverity = instant
        candidateStartedAt = now
        guard severity != .normal,
              ThermalPolicy.isRecovered(
                cpu: cpuTemperature,
                from: severity,
                thresholds: thresholds
              ) else {
            recoveryStartedAt = nil
            return
        }

        if recoveryStartedAt == nil { recoveryStartedAt = now }
        let required = emergencyBoostActive ? thresholds.recoveryDelay : thresholds.triggerDelay
        if let recoveryStartedAt, now.timeIntervalSince(recoveryStartedAt) >= required {
            transition(to: instant)
            self.recoveryStartedAt = nil
        }
    }

    func transition(to newSeverity: AlertSeverity) {
        let old = severity
        severity = newSeverity
        guard newSeverity != old else { return }
        AppLogger.shared.log("thermal severity changed from \(old.rawValue) to \(newSeverity.rawValue)")

        if newSeverity > old,
           settingsStore.value.notificationsEnabled {
            notifications.send(
                severity: newSeverity,
                soundEnabled: settingsStore.value.criticalSoundEnabled
            )
        }

        if newSeverity == .critical,
           settingsStore.value.automaticEmergencyBoost,
           !emergencyBoostActive,
           // An active curve already requests full speed while severity is critical.
           settingsStore.value.fanCurve?.enabled != true {
            emergencyBoostActive = true
            Task { await performWrite { try await self.liquidctl.apply(
                fans: self.snapshot.hasSmart ? [100, 100, 100] : nil
            ) } }
        } else if newSeverity == .normal, emergencyBoostActive {
            // Any later user command cleared the flag, so this never replaces a
            // newer choice. The saved duties already include per-fan compensation.
            emergencyBoostActive = false
            let restore = settingsStore.value.manualFanDuty
            Task {
                if self.snapshot.hasSmart {
                    await self.performWrite {
                        try await self.liquidctl.apply(fans: restore)
                    }
                }
            }
        }
    }

    func setCurveEnabled(_ enabled: Bool) {
        var curve = settingsStore.value.fanCurve ?? FanCurveSettings()
        curve.enabled = enabled
        emergencyBoostActive = false
        settingsStore.value.fanCurve = curve
        objectWillChange.send()
        lastCurveDuty = nil
        // The radiator keeps its own place on the curve when it follows it.
        if !curve.drivesRadiator { curveDamper.reset() }
        if enabled { settingsStore.value.lastPreset = nil }
        Task {
            if enabled {
                await updateAutomaticControls()
            } else {
                // Freeze the current curve output as manual targets. Only fall back
                // to the full-speed failsafe if that write cannot be confirmed.
                let duties = self.lastCurveDuties ?? (0..<3).map { index in
                    let value = self.snapshot.fanDuty[index]
                        ?? Int(self.fanTargets[index].rounded())
                    return min(100, max(30, value))
                }
                self.lastCurveDuties = nil
                let ok = await performWrite {
                    try await self.liquidctl.apply(fans: duties, curve: false)
                }
                if ok {
                    fanTargets = duties.map(Double.init)
                    settingsStore.value.manualFanDuty = duties
                } else {
                    let safe = await performWrite {
                        try await self.liquidctl.disarmCurve()
                    }
                    if safe {
                        fanTargets = [100, 100, 100]
                        settingsStore.value.manualFanDuty = [100, 100, 100]
                    }
                }
            }
        }
    }

    private func disableNZXTCurve() {
        if settingsStore.value.fanCurve?.enabled == true {
            settingsStore.value.fanCurve?.enabled = false
        }
        lastCurveDuty = nil
        lastCurveDuties = nil
        if settingsStore.value.fanCurve?.drivesRadiator != true { curveDamper.reset() }
    }

    // A manual or motherboard command for the radiator takes only the radiator
    // off the curve; the NZXT fans keep their own mode.
    private func leaveRadiatorCurve() {
        guard settingsStore.value.fanCurve?.drivesRadiator == true else { return }
        settingsStore.value.fanCurve?.radiatorFollows = false
        AppLogger.shared.log("radiator leaves the curve")
        lastRadiatorCurveDuty = nil
        lastRadiatorCurveWrite = .distantPast
        if settingsStore.value.fanCurve?.enabled != true { curveDamper.reset() }
    }

    /// Puts the radiator on the curve. The NZXT fans keep their own mode.
    func setRadiatorFollowsCurve() {
        guard radiatorMappingConfirmed, !motherboardBusy else { return }
        var curve = settingsStore.value.fanCurve ?? FanCurveSettings()
        guard !curve.drivesRadiator else { return }
        curve.radiatorFollows = true
        settingsStore.value.fanCurve = curve
        settingsStore.value.lastPreset = nil
        radiatorTargetEdited = false
        lastRadiatorCurveDuty = nil
        lastRadiatorCurveWrite = .distantPast
        AppLogger.shared.log("radiator follows the curve")
        Task { await updateAutomaticControls() }
    }

    /// Saves an edited curve and applies it at once, without waiting for the
    /// ramp-down hold, to every channel that follows it.
    func updateCurvePoints(_ points: [FanCurvePoint], smooth: Bool) {
        var curve = settingsStore.value.fanCurve ?? FanCurveSettings()
        curve.points = FanCurveSettings.sanitized(points)
        curve.smooth = smooth
        guard curve != settingsStore.value.fanCurve else { return }
        settingsStore.value.fanCurve = curve
        lastCurveDuty = nil
        curveDamper.reset()
        guard curve.followsAnything else { return }
        Task { await updateAutomaticControls() }
    }

    func updateAutomaticControls() async {
        guard !busy, !suspended else { return }
        if let curve = settingsStore.value.fanCurve, curve.followsAnything {
            let temperature = ThermalPolicy.freshReading(cpuTemperature, sampledAt: cpuReadAt)
            let target = severity == .critical ? 100 : curve.duty(for: temperature)
            let duty = curveDamper.next(target: target, temperature: temperature)
            if curve.drivesRadiator { await updateCurveRadiator(base: duty, temperature: temperature) }
        }
        if settingsStore.value.fanCurve?.enabled == true, snapshot.hasSmart, let duty = curveDamper.duty {
            // Each successful update renews the helper's 15-second safety lease.
            // Device polling runs every 2–5 seconds, even at a constant target.
            if lastCurveDuty == nil || abs(duty - (lastCurveDuty ?? duty)) >= 2 ||
                Date().timeIntervalSince(lastCurveWrite) >= 4 {
                let duties = settingsStore.value.fanDuties(base: duty)
                do {
                    try await liquidctl.apply(fans: duties, curve: true)
                    if duties != lastCurveDuties {
                        AppLogger.shared.log("curve applied base \(duty) duties \(duties)")
                    }
                    // The user may have left curve mode while this write was pending.
                    guard settingsStore.value.fanCurve?.enabled == true else { return }
                    if !fanTargetsEdited { fanTargets = Array(repeating: Double(duty), count: 3) }
                    lastCurveDuties = duties
                    lastCurveDuty = duty
                    lastCurveWrite = Date()
                } catch {
                    AppLogger.shared.log("curve apply failed: \(error.localizedDescription)")
                    commandError = error.localizedDescription
                    updateErrorSummary()
                }
            }
        }
        if settingsStore.value.display?.enabled == true { await sendDisplay() }
    }

    // Writes when the curve moves by 2% or more, or every 4 seconds while the
    // readback shows another duty or BIOS control (for example after the fan
    // service's overheat restore). Steady duties are not rewritten: telemetry
    // polling already renews the service lease.
    private func updateCurveRadiator(base: Int, temperature: Double?) async {
        // A slider being dragged is the user's; committing it leaves the curve.
        guard settingsStore.value.fanCurve?.drivesRadiator == true, canControlRadiator, !radiatorTargetEdited else { return }
        let duty = FanCurveSettings.radiatorDuty(base: base, temperature: temperature)
        let due = Date().timeIntervalSince(lastRadiatorCurveWrite) >= 4
        // After a failed write (no confirmed duty) retries wait as long as drift does.
        let changed = lastRadiatorCurveDuty.map { abs($0 - duty) >= 2 || (duty == 100 && $0 != 100) } ?? due
        let drifted = radiatorFan.map { $0.automatic || abs($0.duty - duty) > 1 } ?? false
        guard changed || (drifted && due) else { return }
        lastRadiatorCurveWrite = Date()
        let ok = await writeMotherboard(.cpu, target: Double(duty), keepsPreset: true)
        guard settingsStore.value.fanCurve?.drivesRadiator == true else { return }
        if ok {
            if lastRadiatorCurveDuty != duty { AppLogger.shared.log("curve radiator \(duty)") }
            lastRadiatorCurveDuty = duty
        } else {
            AppLogger.shared.log("curve radiator write failed at \(duty)")
        }
    }

    // Waits for a pending write to finish. False means the caller was cancelled.
    private func waitUntilIdle() async -> Bool {
        while busy && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return !Task.isCancelled
    }

    // Re-sends compensated duties after the trim changes without waiting for the
    // next curve tick. Rapid steps collapse into one write of the final values.
    // Explicit per-fan manual values are left untouched.
    func applyFanTrimIfNeeded() {
        trimTask?.cancel()
        trimTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard await waitUntilIdle(), snapshot.hasSmart else { return }
            let settings = settingsStore.value
            if settings.fanCurve?.enabled == true {
                lastCurveDuty = nil
                await updateAutomaticControls()
            } else if settings.lastPreset != nil || settings.linkedFans {
                // The same base with new compensation; the chosen preset stays selected.
                let duties = settings.fanDuties(base: Int((fanTargets.first ?? 50).rounded()))
                settingsStore.value.manualFanDuty = duties
                // During an emergency boost the new duties apply on recovery.
                guard !emergencyBoostActive else { return }
                await performWrite { try await self.liquidctl.apply(fans: duties) }
            }
        }
    }

    @discardableResult
    func applyLighting(_ values: [String: LightingSettings]) async -> Bool {
        // Requests run in the order they were made and wait for other writes
        // instead of being dropped while the device is busy.
        let previous = lightingTask
        let task = Task { () -> Bool in
            _ = await previous?.value
            guard await waitUntilIdle() else { return false }
            let targets = values.filter { snapshot.supports($0.key, "lighting") }
            guard !targets.isEmpty else { return false }
            return await performWrite {
                for (role, settings) in targets.sorted(by: { $0.key < $1.key }) {
                    try await self.liquidctl.setLighting(device: role, settings: settings)
                    self.settingsStore.value.recordLighting(settings, for: role)
                }
            }
        }
        lightingTask = task
        return await task.value
    }

    private func restoreLighting() async {
        let saved = settingsStore.value
        for device in (saved.lighting ?? [:]).keys.sorted() where snapshot.supports(device, "lighting") {
            for settings in saved.lightingToRestore(for: device) {
                do { try await liquidctl.setLighting(device: device, settings: settings) }
                catch { commandError = error.localizedDescription; updateErrorSummary() }
            }
        }
    }

    func setDisplayEnabled(_ enabled: Bool) {
        var display = settingsStore.value.display ?? DisplaySettings()
        display.enabled = enabled
        settingsStore.value.display = display
        Task {
            if enabled { await sendDisplay() }
            else {
                do { try await liquidctl.updateDisplay(enabled: false, temperature: nil, utilization: nil, power: nil, unit: display.unit) }
                catch { displayError = error.localizedDescription }
                displayLastSent = nil
            }
        }
    }

    private func sendDisplay() async {
        guard snapshot.supports("ld", "display") else {
            displayError = L10n.text("displayDisconnected")
            return
        }
        do {
            try await liquidctl.updateDisplay(
                enabled: true, temperature: ThermalPolicy.freshReading(cpuTemperature, sampledAt: cpuReadAt),
                utilization: ThermalPolicy.freshReading(cpuUtilization, sampledAt: cpuReadAt),
                power: ThermalPolicy.freshReading(boardPower, sampledAt: powerReadAt), unit: settingsStore.value.display?.unit ?? "C"
            )
            displayLastSent = Date()
            displayError = nil
        } catch { displayError = error.localizedDescription }
    }

    var radiatorMappingConfirmed: Bool {
        if !usesTemporaryMotherboardControl { return persistentFanServiceInstalled }
        return settingsStore.value.motherboardMapping?.confirmedIndex(for: .cpu) != nil
    }

    var persistentFanServiceInstalled: Bool { fanServiceInstalled() }

    static func fanServiceHealth(for error: Error) -> FanServiceHealth {
        _ = error
        return FanServiceInspector.inspect(force: true)
    }

    func completeFanServiceInstall() {
        FanServiceInspector.invalidate()
        fanServiceStatus = nil
        fanServiceHealth = .installed
        motherboardError = nil
    }

    func restartApplication() {
        Task { @MainActor in
            _ = await stop()
            InAppFanServiceInstaller.relaunchAndExit()
        }
    }
    var usesTemporaryMotherboardControl: Bool {
        settingsStore.value.temporaryMotherboardControl == true && !persistentFanServiceInstalled
    }

    var showRadiatorControl: Bool {
        persistentFanServiceInstalled || settingsStore.value.motherboardMapping?.cpuIndex != nil
    }

    var radiatorControlReason: String? {
        Self.radiatorControlReason(for: fanServiceStatus)
    }

    static func radiatorControlReason(for status: FanControlStatus?) -> String? {
        // A recovery label is a claim about readback, not just the attempted action.
        guard let status, status.automatic, status.error == nil else { return nil }
        let reason = status.lastReason
        let keys = ["client_disconnected": "fanReasonDisconnected",
                    "lease_timeout": "fanReasonTimeout", "overheat": "fanReasonHot", "sleep": "fanReasonSleep", "wake": "fanReasonWake",
                    "automatic_control_recovered": "fanReasonRecovered",
                    "invalid_temperature": "fanReasonTelemetry", "invalid_or_hot_temperature": "fanReasonTelemetry",
                    "telemetry_failed": "fanReasonTelemetry", "fan_feedback_missing": "fanReasonTelemetry",
                    "external_automatic_control": "fanReasonExternal", "write_failed": "fanReasonWrite"]
        return keys[reason].map(L10n.text)
    }

    func setTemporaryMotherboardControl(_ enabled: Bool) async {
        guard !motherboardBusy, !persistentFanServiceInstalled else { return }
        if !enabled {
            do {
                try await motherboard.restoreAllOverrides()
                try await motherboard.shutdown()
                motherboardInitialized = false; motherboardSnapshot = nil; motherboardReadAt = nil
            } catch { motherboardError = error.localizedDescription; return }
        }
        settingsStore.value.temporaryMotherboardControl = enabled
        motherboardError = nil
        if enabled { await prepareRadiatorControl() }
    }

    var radiatorFan: MotherboardFanReading? {
        if !usesTemporaryMotherboardControl {
            guard let value = fanServiceStatus, Date().timeIntervalSince(value.sampledAt) <= 6 else { return nil }
            return MotherboardFanReading(index: value.cpuIndex, name: "CPU_FAN", rpm: value.rpm,
                                         duty: value.duty, automatic: value.automatic,
                                         rawDuty: UInt8(clamping: Int((Double(value.duty) * 255 / 100).rounded())))
        }
        guard let index = settingsStore.value.motherboardMapping?.cpuIndex,
              let motherboardReadAt, Date().timeIntervalSince(motherboardReadAt) <= 6 else { return nil }
        return motherboardSnapshot?.fans.first { $0.index == index }
    }

    enum RadiatorMode { case curve, manual, motherboard }

    /// Who sets CPU_FAN as the user chose it: the curve, a fixed duty, or BIOS.
    var radiatorMode: RadiatorMode {
        if settingsStore.value.fanCurve?.drivesRadiator == true { return .curve }
        return radiatorAutomaticOverride ?? radiatorFan?.automatic ?? true ? .motherboard : .manual
    }

    var canControlRadiator: Bool {
        radiatorMappingConfirmed && radiatorFan != nil && (usesTemporaryMotherboardControl ? motherboardInitialized : true) && !motherboardBusy && !suspended
    }

    // Monitoring a verified header never restores or applies a saved duty.
    // BIOS keeps control after startup until the user moves the slider.
    private func retireTemporaryMotherboardSession() async throws {
        guard !persistentSessionPrepared else { return }
        // An old session's watchdog must not restore after the daemon takes over.
        try await motherboard.restoreAllOverrides()
        try await motherboard.shutdown()
        motherboardInitialized = false; motherboardSnapshot = nil; motherboardReadAt = nil
        persistentSessionPrepared = true
    }

    func prepareRadiatorControl() async {
        if !usesTemporaryMotherboardControl {
            guard !motherboardBusy, !suspended else { return }
            switch FanServiceInspector.inspect() {
            case .notInstalled:
                fanServiceStatus = nil
                fanServiceHealth = .notInstalled
                motherboardError = nil
                return
            case .needsUpdate:
                fanServiceStatus = nil
                fanServiceHealth = .needsUpdate
                motherboardError = nil
                return
            case .needsRestart:
                fanServiceStatus = nil
                fanServiceHealth = .needsRestart
                motherboardError = nil
                return
            case .installed:
                break
            }
            let generation = radiatorCommandGeneration
            do {
                try await retireTemporaryMotherboardSession()
                let wasUnavailable = fanServiceStatus == nil
                let status = try await privilegedFans.status()
                guard generation == radiatorCommandGeneration else { return }
                fanServiceStatus = status
                fanServiceHealth = .installed
                motherboardError = status.error
                if (status.automatic || wasUnavailable) && !radiatorTargetEdited {
                    motherboardCPUTarget = Double(status.duty)
                }
            } catch {
                guard generation == radiatorCommandGeneration else { return }
                let inspected = FanServiceInspector.inspect(force: true)
                fanServiceStatus = nil
                fanServiceHealth = inspected
                motherboardError = inspected == .installed ? error.localizedDescription : nil
            }
            return
        }
        guard radiatorMappingConfirmed, !motherboardBusy, !suspended else { return }
        if motherboardInitialized { await refreshMotherboard() }
        else { await detectMotherboard() }
    }

    func initializeMotherboard() {
        Task {
            if usesTemporaryMotherboardControl { await detectMotherboard() }
            else { await prepareRadiatorControl() }
        }
    }

    private func detectMotherboard() async {
        guard !motherboardBusy else { return }
        motherboardBusy = true
        persistentSessionPrepared = false
        defer { motherboardBusy = false }
        do {
            recordMotherboard(try await motherboard.initializeFans())
            motherboardInitialized = true
            motherboardError = nil
            if let reading = radiatorFan { motherboardCPUTarget = Double(reading.duty) }
        } catch {
            motherboardSnapshot = nil
            motherboardReadAt = nil
            motherboardInitialized = false
            motherboardError = error.localizedDescription
        }
    }

    private func refreshMotherboard() async {
        let generation = radiatorCommandGeneration
        do {
            let updated = try await motherboard.readFans()
            guard generation == radiatorCommandGeneration else { return }
            recordMotherboard(updated)
            if let index = settingsStore.value.motherboardMapping?.confirmedIndex(for: .cpu),
               let reading = updated.fans.first(where: { $0.index == index }),
               reading.automatic, !radiatorTargetEdited {
                motherboardCPUTarget = Double(reading.duty)
            }
        }
        catch {
            motherboardSnapshot = nil
            motherboardReadAt = nil
            motherboardInitialized = false
            motherboardError = error.localizedDescription
        }
    }

    private func recordMotherboard(_ snapshot: MotherboardFanSnapshot) {
        motherboardSnapshot = snapshot
        motherboardReadAt = Date()
    }

    func confirmRadiatorMapping(_ confirmed: Bool) {
        guard var mapping = settingsStore.value.motherboardMapping,
              let index = mapping.cpuIndex, index != mapping.pumpIndex,
              motherboardSnapshot?.fans.contains(where: { $0.index == index }) == true else { return }
        mapping.confirmedCPUIndex = confirmed ? index : nil
        if !confirmed { mapping.confirmed = false }
        settingsStore.value.motherboardMapping = mapping
    }

    func applyMotherboard(_ role: MotherboardFanRole) async {
        if role == .cpu, !motherboardBusy, motherboardCPUTarget.isFinite,
           (30...100).contains(motherboardCPUTarget) {
            leaveRadiatorCurve()
        }
        await writeMotherboard(role, target: role == .cpu ? motherboardCPUTarget : motherboardPumpTarget)
    }

    // The duty is fixed before the first suspension point, so telemetry arriving
    // during the write cannot change what reaches the hardware.
    private func beginRadiatorCommand(target: Double? = nil, keepsPreset: Bool = false) {
        radiatorCommandGeneration += 1
        radiatorTargetEdited = false
        if let target { motherboardCPUTarget = target }
        if !keepsPreset && settingsStore.value.lastPreset != nil { settingsStore.value.lastPreset = nil }
    }

    @discardableResult
    private func writeMotherboard(_ role: MotherboardFanRole, target: Double, keepsPreset: Bool = false) async -> Bool {
        if !usesTemporaryMotherboardControl {
            guard role == .cpu, !motherboardBusy, !suspended, target.isFinite,
                  (30...100).contains(target) else { return false }
            motherboardBusy = true
            beginRadiatorCommand(target: target, keepsPreset: keepsPreset)
            radiatorAutomaticOverride = false
            defer { motherboardBusy = false }
            do {
                try await retireTemporaryMotherboardSession()
                let status = try await privilegedFans.setCPU(percent: Int(target.rounded()))
                fanServiceStatus = status
                fanServiceHealth = .installed
                motherboardError = status.error
                radiatorAutomaticOverride = nil
                return !status.automatic && abs(status.duty - Int(target.rounded())) <= 1
            } catch {
                fanServiceStatus = nil
                motherboardError = error.localizedDescription
                fanServiceHealth = Self.fanServiceHealth(for: error)
                radiatorAutomaticOverride = nil
                return false
            }
        }
        guard let index = settingsStore.value.motherboardMapping?.confirmedIndex(for: role),
              motherboardInitialized, !motherboardBusy else { return false }
        guard !suspended, target.isFinite, (Double(role.minimumDuty)...100).contains(target),
              motherboardSnapshot?.fans.contains(where: { $0.index == index }) == true else { return false }
        let percent = Int(target.rounded())
        motherboardBusy = true
        if role == .cpu {
            beginRadiatorCommand(target: target, keepsPreset: keepsPreset)
            radiatorAutomaticOverride = false
        }
        defer { motherboardBusy = false }
        do {
            let result = try await motherboard.setDuty(index: index, percent: percent, role: role)
            recordMotherboard(result)
            guard let reading = result.fans.first(where: { $0.index == index }),
                  !reading.automatic, abs(reading.duty - percent) <= 1 else {
                motherboardError = L10n.text("motherboardWriteUnconfirmed")
                if role == .cpu { radiatorAutomaticOverride = nil }
                return false
            }
            motherboardError = nil
            if role == .cpu { radiatorAutomaticOverride = nil }
            return true
        } catch {
            if role == .cpu { radiatorAutomaticOverride = nil }
            motherboardSnapshot = nil
            motherboardReadAt = nil
            motherboardInitialized = false
            motherboardError = error.localizedDescription
            return false
        }
    }

    func takeRadiatorManualControl() async {
        if let duty = radiatorFan?.duty, (30...100).contains(duty) {
            motherboardCPUTarget = Double(duty)
        }
        await applyMotherboard(.cpu)
    }

    func restoreRadiatorAutomatic() async {
        if !motherboardBusy { leaveRadiatorCurve() }
        if !usesTemporaryMotherboardControl {
            guard !motherboardBusy else { return }
            motherboardBusy = true
            beginRadiatorCommand()
            radiatorAutomaticOverride = true
            defer { motherboardBusy = false }
            do {
                try await retireTemporaryMotherboardSession()
                let status = try await privilegedFans.restoreCPU()
                fanServiceStatus = status
                fanServiceHealth = .installed
                motherboardCPUTarget = Double(status.duty)
                motherboardError = status.error
                radiatorAutomaticOverride = nil
            } catch {
                fanServiceStatus = nil
                motherboardError = error.localizedDescription
                fanServiceHealth = Self.fanServiceHealth(for: error)
                radiatorAutomaticOverride = nil
            }
            return
        }
        guard let index = settingsStore.value.motherboardMapping?.confirmedIndex(for: .cpu),
              motherboardInitialized, !motherboardBusy else { return }
        motherboardBusy = true
        beginRadiatorCommand()
        radiatorAutomaticOverride = true
        defer { motherboardBusy = false }
        do {
            let result = try await motherboard.restoreAutomatic(index: index)
            recordMotherboard(result)
            guard let reading = result.fans.first(where: { $0.index == index }), reading.automatic else {
                motherboardError = L10n.text("motherboardRestoreUnconfirmed")
                radiatorAutomaticOverride = nil
                return
            }
            motherboardCPUTarget = Double(reading.duty)
            motherboardError = nil
            radiatorAutomaticOverride = nil
        } catch {
            radiatorAutomaticOverride = nil
            motherboardSnapshot = nil
            motherboardReadAt = nil
            motherboardInitialized = false
            motherboardError = error.localizedDescription
        }
    }

    func testMotherboard(_ role: MotherboardFanRole) {
        guard usesTemporaryMotherboardControl, motherboardInitialized, !motherboardBusy else { return }
        let mapping = settingsStore.value.motherboardMapping
        guard let index = role == .cpu ? mapping?.cpuIndex : mapping?.pumpIndex else { return }
        Task {
            motherboardBusy = true
            defer { motherboardBusy = false }
            do {
                let result = try await motherboard.testIncrease(index: index, role: role)
                motherboardTestResult = "#\(index): \(result.before.rpm) → \(result.during.rpm) → \(result.after.rpm) RPM"
                motherboardError = nil
                await refreshMotherboard()
            } catch { motherboardError = error.localizedDescription }
        }
    }

    func restoreMotherboard() {
        Task {
            do {
                try await motherboard.restoreAllOverrides()
                await refreshMotherboard()
                motherboardError = nil
            } catch { motherboardError = error.localizedDescription }
        }
    }

    private func configureLaunchAtLogin(enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status == .notRegistered ||
                    SMAppService.mainApp.status == .notFound {
                    try SMAppService.mainApp.register()
                }
            } else if SMAppService.mainApp.status == .enabled ||
                        SMAppService.mainApp.status == .requiresApproval {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            AppLogger.shared.log("login item update failed: \(error.localizedDescription)")
        }
        refreshLoginItemStatus()
    }

    func refreshLoginItemStatus() {
        loginItemStatus = SMAppService.mainApp.status
    }
}
