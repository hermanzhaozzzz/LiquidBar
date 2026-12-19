import FanControlShared
import Foundation

enum AppVersion {
    static let current = Bundle.main.object(
        forInfoDictionaryKey: "CFBundleShortVersionString"
    ) as? String ?? "development"
    static let build = Bundle.main.object(
        forInfoDictionaryKey: "CFBundleVersion"
    ) as? String ?? "development"
}

enum PresetID: String, Codable, CaseIterable, Identifiable {
    case quiet
    case daily
    case performance
    case full

    var id: String { rawValue }
}

struct CoolingPreset: Codable, Equatable {
    var fanDuty: Int
    var radiatorDuty: Int?
}

struct AlertThresholds: Codable, Equatable {
    var cpuWarning: Double = 80
    var cpuCritical: Double = 90
    var triggerDelay: TimeInterval = 15
    var hysteresis: Double = 3
    var recoveryDelay: TimeInterval = 60
}

enum SamplingProfile: String, Codable, CaseIterable, Identifiable {
    case fast
    case balanced
    case eco

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fast: return L10n.text("samplingFast")
        case .balanced: return L10n.text("samplingBalanced")
        case .eco: return L10n.text("samplingEco")
        }
    }

    var telemetryInterval: TimeInterval {
        switch self {
        case .fast: return 1
        case .balanced: return 2
        case .eco: return 4
        }
    }

    func deviceInterval(popoverOpen: Bool) -> TimeInterval {
        switch self {
        case .fast: return popoverOpen ? 1 : 3
        case .balanced: return popoverOpen ? 2 : 5
        case .eco: return popoverOpen ? 3 : 6
        }
    }
}

enum MenuBarTemperatureDisplay: String, Codable, CaseIterable, Identifiable {
    case cpu
    case gpu
    case cpuAndGPU

    var id: String { rawValue }
}

enum MenuBarSensor: String {
    case cpu, gpu

    var symbol: String? {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return nil
        }
    }

    var label: String { rawValue.uppercased() }
}

struct MenuBarTemperatureItem: Identifiable, Equatable {
    var id: MenuBarSensor { sensor }
    let sensor: MenuBarSensor
    let temperature: Double?
    let level: AlertSeverity?

    // Visual reference for the driver's edge-temperature reading only.
    // These values do not participate in notifications or fan-control policies.
    static let gpuWarm = 70.0
    static let gpuHot = 85.0

    init(sensor: MenuBarSensor, temperature: Double?, thresholds: AlertThresholds) {
        self.sensor = sensor
        guard let temperature, temperature.isFinite else {
            self.temperature = nil
            level = nil
            return
        }
        self.temperature = temperature
        let warning: Double
        let critical: Double
        switch sensor {
        case .cpu: (warning, critical) = (thresholds.cpuWarning, thresholds.cpuCritical)
        case .gpu: (warning, critical) = (Self.gpuWarm, Self.gpuHot)
        }
        level = temperature >= critical ? .critical : (temperature >= warning ? .warning : .normal)
    }

    var formattedTemperature: String {
        temperature.map { String(format: "%.0f°", $0) } ?? "--°"
    }

    var accessibilityText: String { "\(sensor.label) \(formattedTemperature)" }
}

struct AppSettings: Codable, Equatable {
    var launchAtLogin = true
    var menuBarTemperatureDisplay: MenuBarTemperatureDisplay? = .cpu
    var samplingProfile: SamplingProfile? = .balanced
    var setupCompleted: Bool? = false
    var lastPermissionPromptFingerprint: String?
    var notificationsEnabled = false
    var criticalSoundEnabled = true
    var automaticEmergencyBoost = false
    var linkedFans = false
    var fanNames = ["Fan 1", "Fan 2", "Fan 3"]
    var presets: [PresetID: CoolingPreset] = [
        .quiet: CoolingPreset(fanDuty: 35, radiatorDuty: 40),
        .daily: CoolingPreset(fanDuty: 50, radiatorDuty: 55),
        .performance: CoolingPreset(fanDuty: 75, radiatorDuty: 80),
        .full: CoolingPreset(fanDuty: 100, radiatorDuty: 100),
    ]
    var thresholds = AlertThresholds()
    var lastPreset: PresetID? = .daily
    var manualFanDuty = [50, 50, 50]
    // Optional for backward-compatible decoding of settings written by older versions.
    var fanDutyTrim: [Int]? = [0, 0, 0]
    var fanCurve: FanCurveSettings?
    // The last command per device; channelLighting remembers each physical channel.
    var lighting: [String: LightingSettings]?
    var channelLighting: [String: [String: LightingSettings]]?
    var showLightingInPanel: Bool? = false
    var display: DisplaySettings?
    var motherboardMapping: MotherboardMappingSettings?
    var temporaryMotherboardControl: Bool?

    mutating func sanitize() {
        menuBarTemperatureDisplay = menuBarTemperatureDisplay ?? .cpu
        samplingProfile = samplingProfile ?? .balanced
        setupCompleted = setupCompleted ?? false
        fanNames = Array((fanNames + ["Fan 1", "Fan 2", "Fan 3"]).prefix(3))
        manualFanDuty = Array((manualFanDuty + [50, 50, 50]).prefix(3)).map {
            min(100, max(30, $0))
        }
        fanDutyTrim = Array(((fanDutyTrim ?? []) + [0, 0, 0]).prefix(3)).map {
            min(30, max(-30, $0))
        }
        showLightingInPanel = showLightingInPanel ?? false
        if var curve = fanCurve { curve.sanitize(); fanCurve = curve }
        for id in PresetID.allCases {
            let fallback = AppSettings.defaultPreset(id)
            let preset = presets[id] ?? fallback
            presets[id] = CoolingPreset(
                fanDuty: min(100, max(30, preset.fanDuty)),
                radiatorDuty: min(100, max(30, preset.radiatorDuty ?? fallback.radiatorDuty ?? 55))
            )
        }
    }

    // Compensates a fan that runs faster than its siblings at the same duty.
    // Full speed is never reduced: 100% stays 100% on every channel.
    func fanDuties(base: Int) -> [Int] {
        let duty = min(100, max(30, base))
        guard duty < 100 else { return [100, 100, 100] }
        let trims = Array(((fanDutyTrim ?? []) + [0, 0, 0]).prefix(3))
        return (0..<3).map { index in
            min(100, max(30, duty + trims[index]))
        }
    }

    mutating func recordLighting(_ settings: LightingSettings, for role: String) {
        var channels = channelLighting?[role] ?? [:]
        func store(_ value: LightingSettings) {
            let targets = value.channel == "sync" ? LightingSettings.channels(for: role) : [value.channel]
            for channel in targets { channels[channel] = value.on(channel) }
        }
        // Settings written by older versions only know the last command.
        if channels.isEmpty, let previous = lighting?[role] { store(previous) }
        store(settings)
        channelLighting = (channelLighting ?? [:]).merging([role: channels]) { _, new in new }
        lighting = (lighting ?? [:]).merging([role: settings]) { _, new in new }
    }

    func lightingSettings(for role: String, channel: String) -> LightingSettings? {
        (channelLighting?[role]?[channel] ?? lighting?[role])?.on(channel)
    }

    func lightingToRestore(for role: String) -> [LightingSettings] {
        guard let last = lighting?[role] else { return [] }
        // A sync command covered every channel and keeps animations in step.
        guard last.channel != "sync", let channels = channelLighting?[role], !channels.isEmpty else { return [last] }
        return channels.sorted { $0.key < $1.key }.map(\.value)
    }

    static func defaultPreset(_ id: PresetID) -> CoolingPreset {
        switch id {
        case .quiet: return CoolingPreset(fanDuty: 35, radiatorDuty: 40)
        case .daily: return CoolingPreset(fanDuty: 50, radiatorDuty: 55)
        case .performance: return CoolingPreset(fanDuty: 75, radiatorDuty: 80)
        case .full: return CoolingPreset(fanDuty: 100, radiatorDuty: 100)
        }
    }
}

struct DeviceSnapshot: Codable, Equatable {
    var timestamp = Date()
    var fanRPM: [Int?] = [nil, nil, nil]
    var fanDuty: [Int?] = [nil, nil, nil]
    var fanModes: [String?] = [nil, nil, nil]
    var noiseLevel: Int?
    var connected = false
    var devices: [String: DeviceCapability] = [:]
    var errors: [String: String] = [:]

    func supports(_ role: String, _ capability: String) -> Bool {
        devices[role]?.connected == true && devices[role]?.capabilities.contains(capability) == true
    }

    var hasSmart: Bool { supports("smart", "fan_control") }
    var hasCoolingControl: Bool { hasSmart }

    // A failed detected device keeps its diagnostic row; absent optional hardware
    // contributes no placeholder. Capability availability separately gates controls.
    var visibleDeviceRoles: [String] {
        ["smart", "aura", "ld"].filter { role in
            devices[role]?.connected == true || devices[role]?.error != nil
        }
    }

    static let unavailable = DeviceSnapshot(connected: false)
}

struct HistorySample: Codable, Identifiable, Equatable {
    var id: Date { timestamp }
    let timestamp: Date
    let cpuTemperature: Double?
    let fanRPM: [Int?]
    // Optional so history written before GPU monitoring still decodes.
    var gpuTemperature: Double?
    var gpuFanRPM: Int?
}

enum AlertSeverity: Int, Codable, Comparable {
    case normal = 0
    case warning = 1
    case critical = 2

    static func < (lhs: AlertSeverity, rhs: AlertSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum ChartRange: TimeInterval, CaseIterable, Identifiable {
    case fifteenMinutes = 900
    case oneHour = 3_600
    case sixHours = 21_600
    case oneDay = 86_400

    var id: TimeInterval { rawValue }
    var label: String {
        switch self {
        case .fifteenMinutes: return "15m"
        case .oneHour: return "1h"
        case .sixHours: return "6h"
        case .oneDay: return "24h"
        }
    }
}

struct DeviceCapability: Codable, Equatable {
    var connected: Bool
    var capabilities: [String]
    var channels: [String]
    var error: String?
}

struct FanCurvePoint: Codable, Equatable {
    var temperature: Double
    var duty: Int
}

struct FanCurveSettings: Codable, Equatable {
    /// The NZXT fans follow the curve.
    var enabled = false
    // The motherboard CPU_FAN radiator follows the curve, independently of the
    // NZXT fans. Optional so curves saved by older versions still decode.
    var radiatorFollows: Bool? = false
    // Five draggable points, joined by a monotone smooth curve unless `smooth`
    // is off. Optional so curves saved before 0.6.0 decode; migrate fills them.
    var points: [FanCurvePoint]? = FanCurveSettings.defaultPoints
    var smooth: Bool? = true
    // The 0.5.x curve, kept only to migrate it into points.
    var coolTemperature = 40.0
    var hotTemperature = 60.0
    var minimumDuty = 50
    var maximumDuty = 100
    var plateauTemperature: Double? = 55
    var plateauDuty: Int? = 75
    // nil for curves saved before 0.5.0; see migrate.
    var defaultsRevision: Int? = FanCurveSettings.currentDefaultsRevision

    static let currentDefaultsRevision = 3
    static let pointCount = 5
    static let temperatureRange = 20.0...95.0
    static let defaultPoints = [
        FanCurvePoint(temperature: 40, duty: 30),
        FanCurvePoint(temperature: 45, duty: 48),
        FanCurvePoint(temperature: 50, duty: 65),
        FanCurvePoint(temperature: 55, duty: 83),
        FanCurvePoint(temperature: 60, duty: 100)
    ]

    var drivesRadiator: Bool { radiatorFollows ?? false }
    var isSmooth: Bool { smooth ?? true }
    var curvePoints: [FanCurvePoint] { points ?? Self.defaultPoints }
    var followsAnything: Bool { enabled || drivesRadiator }

    /// Brings a curve saved by an older version to the current form, once.
    /// Before 0.5.0: an untouched 40°C 35% → 80°C 100% line takes the 0.5.0
    /// defaults. Before 0.6.0: the line becomes five points (the 0.5.0 defaults
    /// become the smooth default points; an edited line keeps its shape with
    /// straight segments), and the radiator follows only if it did so before,
    /// which required the NZXT curve to be on.
    mutating func migrateLegacyDefaults() -> Bool {
        let revision = defaultsRevision ?? 1
        guard revision < Self.currentDefaultsRevision else { return false }
        if revision < 2, coolTemperature == 40, hotTemperature == 80, minimumDuty == 35,
           maximumDuty == 100, plateauTemperature == nil {
            coolTemperature = 40; hotTemperature = 60; minimumDuty = 50; maximumDuty = 100
            plateauTemperature = 55; plateauDuty = 75
        }
        if revision < 3 {
            // 0.5.x saved no value for a radiator that followed by default.
            radiatorFollows = enabled && (radiatorFollows ?? true)
            if isLegacyDefault {
                points = Self.defaultPoints
                smooth = true
            } else {
                points = legacyPoints()
                smooth = false
            }
        }
        defaultsRevision = Self.currentDefaultsRevision
        return true
    }

    private var isLegacyDefault: Bool {
        coolTemperature == 40 && hotTemperature == 60 && minimumDuty == 50 && maximumDuty == 100 &&
            plateauTemperature == 55 && plateauDuty == 75
    }

    private func legacyPoints() -> [FanCurvePoint] {
        let cool = coolTemperature.isFinite ? coolTemperature : 40
        let hot = hotTemperature.isFinite ? max(cool + 4, hotTemperature) : max(cool + 4, 60)
        if let knee = plateauTemperature, knee.isFinite, let kneeDuty = plateauDuty, knee > cool, knee < hot {
            let middle = ((cool + knee) / 2).rounded()
            let hold = max(knee, hot - 1)
            return [
                FanCurvePoint(temperature: cool, duty: minimumDuty),
                FanCurvePoint(temperature: middle, duty: (minimumDuty + kneeDuty) / 2),
                FanCurvePoint(temperature: knee, duty: kneeDuty),
                FanCurvePoint(temperature: hold, duty: kneeDuty),
                FanCurvePoint(temperature: hot, duty: maximumDuty)
            ]
        }
        return (0..<Self.pointCount).map { index in
            let fraction = Double(index) / Double(Self.pointCount - 1)
            return FanCurvePoint(
                temperature: (cool + fraction * (hot - cool)).rounded(),
                duty: Int((Double(minimumDuty) + fraction * Double(maximumDuty - minimumDuty)).rounded())
            )
        }
    }

    mutating func sanitize() {
        points = Self.sanitized(points)
        if smooth == nil { smooth = true }
    }

    /// Five points in rising temperature (at least 1°C apart, 20–95°C) with
    /// non-decreasing duty (30–100%). Anything else falls back to the defaults.
    static func sanitized(_ points: [FanCurvePoint]?) -> [FanCurvePoint] {
        guard let points, points.count == pointCount,
              points.allSatisfy({ $0.temperature.isFinite }) else { return defaultPoints }
        var result = points.sorted { $0.temperature < $1.temperature }
        let low = temperatureRange.lowerBound, high = temperatureRange.upperBound
        for index in result.indices {
            let floor = index == 0 ? low : result[index - 1].temperature + 1
            let ceiling = high - Double(pointCount - 1 - index)
            result[index].temperature = min(ceiling, max(floor, result[index].temperature.rounded()))
            let dutyFloor = index == 0 ? 30 : result[index - 1].duty
            result[index].duty = min(100, max(dutyFloor, result[index].duty))
        }
        return result
    }

    /// Moves one point, kept between its neighbours: its temperature stays at
    /// least 1°C from theirs and its duty between their duties.
    mutating func movePoint(_ index: Int, temperature: Double? = nil, duty: Int? = nil) {
        var result = curvePoints
        guard result.indices.contains(index) else { return }
        let low = index == 0 ? Self.temperatureRange.lowerBound : result[index - 1].temperature + 1
        let high = index == result.count - 1 ? Self.temperatureRange.upperBound : result[index + 1].temperature - 1
        if let temperature, temperature.isFinite {
            result[index].temperature = min(high, max(low, temperature.rounded()))
        }
        if let duty {
            let dutyLow = index == 0 ? 30 : result[index - 1].duty
            let dutyHigh = index == result.count - 1 ? 100 : result[index + 1].duty
            result[index].duty = min(dutyHigh, max(dutyLow, duty))
        }
        points = result
    }

    func duty(for temperature: Double?) -> Int {
        guard let temperature, temperature.isFinite,
              temperature < FanControlConstants.maximumTemperature else { return 100 }
        return Int(exactDuty(for: temperature).rounded())
    }

    /// The curve before rounding, for drawing. Below the first point it holds
    /// the first duty and above the last point the last duty.
    func exactDuty(for temperature: Double) -> Double {
        let points = Self.sanitized(self.points)
        guard let first = points.first, let last = points.last else { return 100 }
        if temperature <= first.temperature { return Double(first.duty) }
        if temperature >= last.temperature { return Double(last.duty) }
        var index = 0
        while temperature > points[index + 1].temperature { index += 1 }
        let start = points[index], end = points[index + 1]
        let width = end.temperature - start.temperature
        let u = (temperature - start.temperature) / width
        let y0 = Double(start.duty), y1 = Double(end.duty)
        guard isSmooth else { return y0 + u * (y1 - y0) }
        let slopes = Self.tangents(points)
        let u2 = u * u, u3 = u2 * u
        let value = (2 * u3 - 3 * u2 + 1) * y0 + (u3 - 2 * u2 + u) * width * slopes[index] +
            (-2 * u3 + 3 * u2) * y1 + (u3 - u2) * width * slopes[index + 1]
        return min(max(value, min(y0, y1)), max(y0, y1))
    }

    // Fritsch–Carlson tangents: the curve never overshoots a point's duty.
    private static func tangents(_ points: [FanCurvePoint]) -> [Double] {
        let count = points.count
        var secants: [Double] = []
        for index in 0..<(count - 1) {
            secants.append(Double(points[index + 1].duty - points[index].duty) /
                (points[index + 1].temperature - points[index].temperature))
        }
        var slopes = Array(repeating: 0.0, count: count)
        slopes[0] = secants[0]
        slopes[count - 1] = secants[count - 2]
        for index in 1..<(count - 1) {
            slopes[index] = secants[index - 1] * secants[index] <= 0 ? 0 : (secants[index - 1] + secants[index]) / 2
        }
        for index in 0..<(count - 1) {
            if secants[index] == 0 {
                slopes[index] = 0
                slopes[index + 1] = 0
                continue
            }
            let a = slopes[index] / secants[index], b = slopes[index + 1] / secants[index]
            let length = a * a + b * b
            if length > 9 {
                let tau = 3 / length.squareRoot()
                slopes[index] = tau * a * secants[index]
                slopes[index + 1] = tau * b * secants[index]
            }
        }
        return slopes
    }
}

extension FanCurveSettings {
    /// The radiator follows the curve within 30–100%. At the fan service's 75°C
    /// limit, or without a CPU reading, it accepts only 100%, so a custom curve that asks for
    /// less there would hand the radiator back to the BIOS instead.
    static func radiatorDuty(base: Int, temperature: Double?) -> Int {
        guard let temperature, temperature.isFinite, temperature < FanControlConstants.maximumTemperature else { return 100 }
        return min(100, max(30, base))
    }
}

/// Ramps up at once and ramps down only after the CPU has cooled by `dropMargin`
/// from the temperature that set the current duty, or after the curve has asked
/// for less for `holdTime`. Ryzen Tctl spikes would otherwise toggle the fans.
struct FanCurveDamper {
    static let dropMargin = 3.0
    static let holdTime: TimeInterval = 10

    private(set) var duty: Int?
    private var anchorTemperature: Double?
    private var lowerSince: Date?

    mutating func reset() {
        duty = nil
        anchorTemperature = nil
        lowerSince = nil
    }

    mutating func next(target: Int, temperature: Double?, now: Date = Date()) -> Int {
        guard let current = duty, let temperature, temperature.isFinite else {
            return accept(target, temperature: temperature)
        }
        if target >= current {
            lowerSince = nil
            duty = target
            anchorTemperature = target > current ? temperature : max(anchorTemperature ?? temperature, temperature)
            return target
        }
        let since = lowerSince ?? now
        lowerSince = since
        let cooled = temperature <= (anchorTemperature ?? temperature) - Self.dropMargin
        guard cooled || now.timeIntervalSince(since) >= Self.holdTime else { return current }
        return accept(target, temperature: temperature)
    }

    private mutating func accept(_ target: Int, temperature: Double?) -> Int {
        duty = target
        anchorTemperature = temperature.flatMap { $0.isFinite ? $0 : nil }
        lowerSince = nil
        return target
    }
}

struct LightingSettings: Codable, Equatable {
    var channel = "sync"
    var mode = "fixed"
    var red = 0.0
    var green = 0.5
    var blue = 1.0
    var brightness = 1.0

    static func channels(for role: String) -> [String] {
        role == "aura" ? ["led2"] : ["led1", "led2"]
    }

    func on(_ channel: String) -> LightingSettings {
        var value = self
        value.channel = channel
        return value
    }

    var rgb: [Int] {
        [red, green, blue].map { value in
            let component = value.isFinite ? min(1, max(0, value)) : 0
            let level = brightness.isFinite ? min(1, max(0, brightness)) : 1
            return Int((component * level * 255).rounded())
        }
    }
}

// Separates what the user is editing from what the device last confirmed, so a
// finished write or an unrelated settings change never reverts a newer edit.
struct LightingDraft: Equatable {
    var settings = LightingSettings()
    // Scheduled but not sent yet.
    var pending: LightingSettings?
    private var applied: LightingSettings?
    private var stored: LightingSettings?
    private var sent: [LightingSettings] = []

    var hasEdits: Bool { settings != (sent.last ?? applied) }

    mutating func load(_ value: LightingSettings) {
        self = LightingDraft()
        settings = value
        applied = value
        stored = value
    }

    mutating func begin(_ value: LightingSettings) {
        pending = nil
        sent.append(value)
    }

    mutating func finish(_ value: LightingSettings) {
        if let index = sent.firstIndex(of: value) { sent.remove(at: index) }
    }

    // Returns true when another control changed this target and the draft follows it.
    mutating func receive(_ value: LightingSettings) -> Bool {
        guard value != stored else { return false }
        stored = value
        applied = value
        guard !sent.contains(value) else { return false }
        settings = value
        pending = nil
        return true
    }
}

struct DisplaySettings: Codable, Equatable {
    var enabled = false
    var unit = "C"
}

struct MotherboardMappingSettings: Codable, Equatable {
    var cpuIndex: Int?
    var pumpIndex: Int?
    var confirmed = false
    // CPU-only confirmation is tied to the physical channel, not pump permission.
    // Older settings retain their explicitly confirmed combined mapping.
    var confirmedCPUIndex: Int?

    func confirmedIndex(for role: MotherboardFanRole) -> Int? {
        guard let index = role == .cpu ? cpuIndex : pumpIndex,
              (0..<7).contains(index), cpuIndex != pumpIndex else { return nil }
        guard confirmed || (role == .cpu && confirmedCPUIndex == index) else { return nil }
        return index
    }
}
