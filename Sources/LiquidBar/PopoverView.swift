import Foundation
import SwiftUI
import FanControlShared

final class PanelSelection: ObservableObject {
    enum Tab { case cooling, lighting }
    @Published var tab: Tab = .cooling
}

struct PopoverView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SettingsStore
    @ObservedObject var selection: PanelSelection
    let openSettings: () -> Void
    let openFanService: () -> Void
    let quit: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            header
            if let alert = fanServiceAlert {
                FanServiceAlertBanner(
                    title: alert.title,
                    message: alert.message,
                    actionTitle: L10n.text("fixNow"),
                    tint: Theme.hot,
                    action: openFanService
                )
            }
            if !lightingRoles.isEmpty {
                ControlModePicker(
                    options: [
                        ControlModeOption(id: "cooling", title: L10n.text("tabCooling")),
                        ControlModeOption(id: "lighting", title: L10n.text("tabLighting"))
                    ],
                    selection: selection.tab == .cooling ? "cooling" : "lighting",
                    fillsWidth: true
                ) { id in selection.tab = id == "lighting" ? .lighting : .cooling }
            }
            if selection.tab == .lighting && !lightingRoles.isEmpty {
                lightingPage
            } else {
                coolingPage
            }
            if let error = model.lastError {
                NoticeBanner(text: error)
            }
            footer
        }
        .padding(12)
        .frame(width: 780)
        .background(Theme.canvas)
    }

    private var coolingPage: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 10) {
                sensorRow
                chartCard
                if model.snapshot.hasSmart || model.showRadiatorControl {
                    FanCurveEditor(model: model, store: store)
                }
            }
            .frame(width: 372)
            VStack(spacing: 10) {
                if model.snapshot.hasSmart || model.showRadiatorControl { presetRow }
                if model.snapshot.hasSmart { smartCard }
                if model.showRadiatorControl { motherboardCard }
                if let gpu = model.gpuReading { gpuCard(gpu) }
                if !model.snapshot.hasCoolingControl && model.gpuReading == nil { noDevicesCard }
            }
            .frame(width: 372)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var lightingPage: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 10) {
                if lightingRoles.count > 1 {
                    LightingAllView(model: model, store: store)
                }
                if model.snapshot.supports("smart", "lighting") {
                    LightingGroupView(model: model, store: store, role: "smart", title: L10n.text("caseLighting"))
                }
            }
            .frame(width: 372)
            VStack(spacing: 10) {
                if model.snapshot.supports("aura", "lighting") {
                    LightingGroupView(model: model, store: store, role: "aura", title: L10n.text("coolerLighting"))
                }
            }
            .frame(width: 372)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("LiquidBar")
                    .font(Typography.wordmark(15))
                    .foregroundStyle(Theme.ink)
                Text(deviceSubtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1)
            }
            Spacer()
            if model.busy {
                ProgressView().controlSize(.small)
            }
            Pill(
                text: model.snapshot.connected ? L10n.text("connected") : L10n.text("offlineShort"),
                color: model.snapshot.connected ? Theme.cool : Theme.secondaryInk,
                icon: model.snapshot.connected ? "checkmark.circle.fill" : "circle.dashed"
            )
            Button(action: model.refreshNow) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(ClaudeQuietButtonStyle())
            .help(L10n.text("refresh"))
        }
    }

    private var deviceSubtitle: String {
        let names = model.snapshot.visibleDeviceRoles.map(deviceName)
        return names.isEmpty ? L10n.text("noDevices") : names.joined(separator: " · ")
    }

    private func deviceName(_ role: String) -> String {
        switch role {
        case "smart": return "Smart Device V2"
        case "aura": return "ASUS AURA"
        case "ld": return "DeepCool LD"
        default: return role
        }
    }

    private var sensorRow: some View {
        HStack(spacing: 8) {
            SensorTile(
                title: L10n.text("cpu"),
                value: temperature(model.cpuTemperature),
                symbol: "cpu",
                tint: Theme.sensorColor(for: severityForCPU)
            )
            if model.gpuReading != nil {
                SensorTile(
                    title: "GPU",
                    value: temperature(model.gpuReading?.temperature),
                    symbol: "rectangle.on.rectangle",
                    tint: Theme.sensorColor(for: gpuSeverity)
                )
            }
            SensorTile(
                title: L10n.text("cpuPower"),
                value: model.cpuPower.map { String(format: "%.0f", $0) } ?? "--",
                unit: "W",
                symbol: "bolt.fill",
                tint: Theme.accent
            )
        }
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.text("history"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Picker("", selection: $model.selectedRange) {
                    ForEach(ChartRange.allCases) { range in
                        Text(range.label).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .frame(width: 186)
            }
            TemperatureChart(
                samples: model.chartSamples,
                showsGPU: model.gpuReading != nil
            )
            .frame(height: 82)
            ChartLegend(
                showsGPU: model.gpuReading != nil
            )
        }
        .cardSurface(padding: 12)
    }

    private var presetRow: some View {
        HStack(spacing: 6) {
            ForEach(PresetID.allCases) { id in
                let preset = store.value.presets[id] ?? AppSettings.defaultPreset(id)
                PresetChip(
                    title: L10n.preset(id),
                    detail: presetDetail(preset),
                    selected: model.isPresetActive(id)
                ) {
                    model.applyPreset(id)
                }
                .disabled(!model.canApplyPreset)
            }
        }
    }

    private func presetDetail(_ preset: CoolingPreset) -> String {
        var values: [String] = []
        if model.snapshot.hasSmart { values.append("\(preset.fanDuty)%") }
        if model.showRadiatorControl && model.radiatorMappingConfirmed {
            values.append("\(preset.radiatorDuty ?? 55)%")
        }
        return values.isEmpty ? "\(preset.fanDuty)%" : values.joined(separator: " · ")
    }

    private func deviceHeader<Content: View>(
        symbol: String,
        title: String,
        tint: Color = Theme.secondaryInk,
        @ViewBuilder trailing: () -> Content
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 14)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer(minLength: 6)
            trailing()
        }
    }

    private var smartCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            deviceHeader(symbol: "fanblades", title: "NZXT Smart Device V2") {
                if smartFanCount > 1 {
                    Toggle(L10n.text("linkShort"), isOn: linkedFansBinding)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(Theme.accent)
                        .font(.system(size: 10))
                }
            }
            modeRow(title: L10n.text("controlMode")) {
                ControlModePicker(
                    options: [
                        ControlModeOption(id: "curve", title: L10n.text("modeCurve")),
                        ControlModeOption(id: "manual", title: L10n.text("manual")),
                        ControlModeOption(id: "motherboard", title: L10n.text("motherboardAuto"),
                                          enabled: false, help: L10n.text("nzxtNoMotherboard"))
                    ],
                    selection: curveEnabled ? "curve" : "manual",
                    enabled: !model.busy
                ) { id in model.setCurveEnabled(id == "curve") }
            }
            ForEach(0..<3, id: \.self) { index in
                FanControlRow(
                    name: store.value.fanNames[index],
                    symbol: "fan.fill",
                    target: fanBinding(index),
                    minimum: 30,
                    rpm: model.snapshot.fanRPM[index],
                    actualDuty: model.snapshot.fanDuty[index],
                    noTach: model.snapshot.fanModes[index] == nil && model.snapshot.fanRPM[index] == 0,
                    enabled: !model.busy,
                    mode: curveEnabled ? L10n.text("curveShort") : L10n.text("manual"),
                    modeColor: curveEnabled ? Theme.cool : Theme.secondaryInk,
                    valueColor: curveEnabled ? Theme.cool : Theme.accent,
                    onCommit: { model.applyFan(index: index) }
                )
            }
            cardNote(L10n.text(curveEnabled ? "nzxtNoteCurve" : "nzxtNoteManual") + " " + L10n.text("nzxtNoMotherboard"))
        }
        .cardSurface(padding: 11)
    }

    private func modeRow<Content: View>(title: String, @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(Theme.secondaryInk)
            control()
            Spacer(minLength: 0)
        }
    }

    private func cardNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(Theme.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var radiatorModeTitle: String {
        switch model.radiatorMode {
        case .curve: return L10n.text("curveShort")
        case .manual: return L10n.text("manual")
        case .motherboard: return L10n.text("motherboardAuto")
        }
    }

    private var radiatorModeColor: Color {
        switch model.radiatorMode {
        case .curve: return Theme.cool
        case .manual: return Theme.secondaryInk
        case .motherboard: return Theme.pumpLine
        }
    }

    private var radiatorNote: String {
        switch model.radiatorMode {
        case .curve: return L10n.text("radiatorNoteCurve")
        case .manual: return L10n.text("radiatorNoteManual")
        case .motherboard: return L10n.text("radiatorNoteMotherboard")
        }
    }

    private var motherboardCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                deviceHeader(symbol: "cpu", title: "ASUS TUF Gaming X570-PLUS") {
                    radiatorHeaderControl
                }
                Text("DeepCool LS520 WH")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.secondaryInk)
                    .padding(.leading, 20)
            }
            if radiatorPickerAvailable {
                modeRow(title: L10n.text("radiatorControl")) {
                    ControlModePicker(
                        options: [
                            ControlModeOption(id: "curve", title: L10n.text("modeCurve")),
                            ControlModeOption(id: "manual", title: L10n.text("manual")),
                            ControlModeOption(id: "motherboard", title: L10n.text("motherboardAuto"))
                        ],
                        selection: radiatorModeID,
                        enabled: model.canControlRadiator
                    ) { id in
                        switch id {
                        case "curve": model.setRadiatorFollowsCurve()
                        case "manual": Task { await model.takeRadiatorManualControl() }
                        default: Task { await model.restoreRadiatorAutomatic() }
                        }
                    }
                }
            }
            FanControlRow(
                name: L10n.text("radiatorFan"),
                symbol: "wind",
                target: Binding(get: { model.motherboardCPUTarget }, set: model.editRadiatorTarget),
                minimum: 30,
                rpm: model.radiatorFan?.rpm,
                actualDuty: model.radiatorFan?.duty,
                enabled: model.canControlRadiator,
                mode: radiatorPickerAvailable ? radiatorModeTitle : nil,
                modeColor: radiatorModeColor,
                valueColor: model.radiatorMode == .manual ? Theme.accent : radiatorModeColor,
                onCommit: { Task { await model.applyMotherboard(.cpu) } }
            )
            if model.fanServiceHealth == .installed || model.aioPumpRPM != nil {
                HStack(spacing: 6) {
                    Image(systemName: "drop.circle.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.pumpLine)
                        .frame(width: 14)
                    Text(L10n.text("pumpAioReadOnly"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(verbatim: model.aioPumpRPM.map { "\($0) RPM" } ?? "-- RPM")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.secondaryInk)
                        if let duty = model.aioPumpDuty {
                            Text("· \(duty)%")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(Theme.tertiaryInk)
                        }
                        Pill(text: L10n.text("pumpFixedReadOnly"), color: Theme.secondaryInk)
                    }
                }
                .padding(.top, 1)
                .help(L10n.text("pumpAioHelp"))
            }
            if radiatorPickerAvailable {
                cardNote(radiatorNote)
            }
            if model.motherboardBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.text(model.usesTemporaryMotherboardControl ? "motherboardWorking" : "fanServiceWorking"))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.fanServiceHealth == .needsRestart {
                Text(L10n.text("fanServiceRestartHelp"))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.warm)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let reason = model.radiatorControlReason {
                Text(reason)
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.tertiaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = model.motherboardError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.warm)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .cardSurface(padding: 11)
    }

    private var radiatorPickerAvailable: Bool {
        model.fanServiceHealth != .needsRestart && model.fanServiceHealth != .needsUpdate &&
            model.radiatorMappingConfirmed && model.radiatorFan != nil
    }

    private var radiatorModeID: String {
        switch model.radiatorMode {
        case .curve: return "curve"
        case .manual: return "manual"
        case .motherboard: return "motherboard"
        }
    }

    @ViewBuilder
    private var radiatorHeaderControl: some View {
        if model.fanServiceHealth == .needsRestart {
            Button(L10n.text("restartApp")) { model.restartApplication() }
                .buttonStyle(ClaudeQuietButtonStyle())
        } else if model.fanServiceHealth == .needsUpdate {
            Button(L10n.text("updateFanService"), action: openFanService)
                .buttonStyle(ClaudeQuietButtonStyle())
        } else if !model.radiatorMappingConfirmed {
            Button(
                L10n.text(model.usesTemporaryMotherboardControl ? "confirmRadiatorInSettings" : "installFanService"),
                action: openSettings
            )
            .buttonStyle(ClaudeQuietButtonStyle())
        } else if model.radiatorFan == nil {
            Button(action: model.initializeMotherboard) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .medium))
            }
            .buttonStyle(ClaudeQuietButtonStyle())
            .disabled(model.motherboardBusy)
        }
    }

    private func gpuCard(_ gpu: GPUReading) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            deviceHeader(symbol: "rectangle.on.rectangle", title: gpu.name, tint: Theme.gpuLine) {
                EmptyView()
            }
            .help(L10n.text("gpuMonitorOnly"))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(temperature(gpu.temperature) + " °C")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.gpuLine)
                    if let power = gpu.powerWatts {
                        Text(String(format: "%.0f W", power))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.tertiaryInk)
                    }
                }
                Spacer(minLength: 6)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text((gpu.fanRPM.map(String.init) ?? "--") + " RPM")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.secondaryInk)
                    Text(gpu.fanPercent.map { String(format: "· %.0f%%", $0) } ?? "· --%")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Theme.tertiaryInk)
                        .help(L10n.text("gpuPercentHelp"))
                    Pill(text: L10n.text("gpuAutoReadOnly"), color: Theme.pumpLine)
                }
            }
        }
        .cardSurface(padding: 11)
    }

    private var noDevicesCard: some View {
        VStack(alignment: .leading) {
            EmptyHint(text: L10n.text("smartDisconnected"))
        }
        .cardSurface(padding: 11)
    }

    private var fanServiceAlert: (title: String, message: String)? {
        switch model.fanServiceHealth {
        case .needsUpdate:
            return (L10n.text("fanServiceAlertUpdateTitle"), L10n.text("fanServiceAlertUpdateBody"))
        case .needsRestart:
            return (L10n.text("fanServiceAlertRestartTitle"), L10n.text("fanServiceAlertRestartBody"))
        case .installed, .notInstalled:
            return nil
        }
    }

    private var lightingRoles: [String] {
        var result: [String] = []
        if model.snapshot.supports("smart", "lighting") { result.append("smart") }
        if model.snapshot.supports("aura", "lighting") { result.append("aura") }
        return result
    }

    private var curveEnabled: Bool {
        store.value.fanCurve?.enabled == true
    }

    private var smartFanCount: Int {
        (0..<3).filter { index in
            model.snapshot.fanDuty[index] != nil
                || (model.snapshot.fanRPM[index] ?? 0) > 0
                || model.snapshot.fanModes[index] != nil
        }.count
    }

    private var footer: some View {
        HStack(spacing: 4) {
            StatusDot(color: model.snapshot.connected ? Theme.cool : Theme.tertiaryInk)
            Text(model.snapshot.connected ? L10n.text("liveSampling") : L10n.text("offlineShort"))
                .font(.system(size: 10))
                .foregroundStyle(Theme.tertiaryInk)
            Spacer()
            Button(L10n.text("settings"), action: openSettings)
                .buttonStyle(ClaudeQuietButtonStyle())
            Button(L10n.text("quit"), action: quit)
                .buttonStyle(ClaudeQuietButtonStyle())
        }
    }

    private func fanBinding(_ index: Int) -> Binding<Double> {
        Binding(
            get: { model.fanTargets[index] },
            set: { model.editFanTarget(index: index, value: $0) }
        )
    }

    private var linkedFansBinding: Binding<Bool> {
        Binding(
            get: { store.value.linkedFans },
            set: { store.value.linkedFans = $0 }
        )
    }

    private var severityForCPU: AlertSeverity {
        guard let value = model.cpuTemperature else { return .normal }
        let thresholds = store.value.thresholds
        if value >= thresholds.cpuCritical { return .critical }
        if value >= thresholds.cpuWarning { return .warning }
        return .normal
    }

    private var gpuSeverity: AlertSeverity {
        guard let value = model.gpuReading?.temperature else { return .normal }
        if value >= MenuBarTemperatureItem.gpuHot { return .critical }
        if value >= MenuBarTemperatureItem.gpuWarm { return .warning }
        return .normal
    }

    private func temperature(_ value: Double?) -> String {
        guard let value else { return "--" }
        return String(format: "%.1f", value)
    }
}

/// The shared CPU curve: five points dragged on the chart or typed below it,
/// with the live CPU temperature marked on the line.
struct FanCurveEditor: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SettingsStore
    @State private var draft: [FanCurvePoint]?
    @State private var dragging: Int?

    private static let temperatures = 30.0...80.0
    private static let chartHeight: CGFloat = 156
    private static let inset = EdgeInsets(top: 16, leading: 30, bottom: 18, trailing: 10)

    private var curve: FanCurveSettings { store.value.fanCurve ?? FanCurveSettings() }
    private var points: [FanCurvePoint] { draft ?? curve.curvePoints }
    private var shown: FanCurveSettings {
        var value = curve
        value.points = points
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(L10n.text("curveTitle"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(String(format: L10n.text("curveLiveRefresh"), refreshSeconds))
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.tertiaryInk)
                Spacer(minLength: 4)
                Text(followersText)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1)
            }
            GeometryReader { proxy in
                chart(size: proxy.size)
            }
            .frame(height: Self.chartHeight)
            pointFields
            HStack(spacing: 10) {
                Text(L10n.text("curveDragHint"))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.secondaryInk)
                Spacer(minLength: 4)
                Toggle(L10n.text("curveSmooth"), isOn: Binding(
                    get: { curve.isSmooth },
                    set: { model.updateCurvePoints(curve.curvePoints, smooth: $0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Theme.cool)
                .font(.system(size: 10))
                Button(L10n.text("curveReset")) {
                    model.updateCurvePoints(FanCurveSettings.defaultPoints, smooth: true)
                }
                .buttonStyle(ClaudeQuietButtonStyle())
            }
            Text(L10n.text("curveRules"))
                .font(.system(size: 10))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardSurface(padding: 12)
    }

    private var refreshSeconds: Int {
        Int((store.value.samplingProfile?.telemetryInterval ?? 2).rounded())
    }

    private var followersText: String {
        var names: [String] = []
        if curve.enabled && model.snapshot.hasSmart { names.append("Fan 1–3") }
        if curve.drivesRadiator && model.radiatorMappingConfirmed { names.append(L10n.text("curveRadiatorName")) }
        let list = names.isEmpty ? L10n.text("curveFollowersNone") : names.joined(separator: L10n.text("listSeparator"))
        return String(format: L10n.text("curveFollowers"), list)
    }

    // MARK: Chart

    private func plot(_ size: CGSize) -> CGRect {
        CGRect(
            x: Self.inset.leading, y: Self.inset.top,
            width: max(1, size.width - Self.inset.leading - Self.inset.trailing),
            height: max(1, size.height - Self.inset.top - Self.inset.bottom)
        )
    }

    private func x(_ temperature: Double, _ rect: CGRect) -> CGFloat {
        let range = Self.temperatures
        let clamped = min(range.upperBound, max(range.lowerBound, temperature))
        return rect.minX + CGFloat((clamped - range.lowerBound) / (range.upperBound - range.lowerBound)) * rect.width
    }

    private func y(_ duty: Double, _ rect: CGRect) -> CGFloat {
        rect.maxY - CGFloat((min(100, max(30, duty)) - 30) / 70) * rect.height
    }

    private func appliedDuty(_ temperature: Double) -> Double {
        temperature >= FanControlConstants.maximumTemperature ? 100 : shown.exactDuty(for: temperature)
    }

    private func curvePath(_ rect: CGRect, closed: Bool) -> Path {
        Path { path in
            var temperature = Self.temperatures.lowerBound
            path.move(to: CGPoint(x: x(temperature, rect), y: y(appliedDuty(temperature), rect)))
            while temperature < Self.temperatures.upperBound {
                temperature += 0.25
                path.addLine(to: CGPoint(x: x(temperature, rect), y: y(appliedDuty(temperature), rect)))
            }
            if closed {
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }

    private func chart(size: CGSize) -> some View {
        let rect = plot(size)
        return ZStack(alignment: .topLeading) {
            ForEach([40.0, 50, 60, 70], id: \.self) { temperature in
                Path { path in
                    path.move(to: CGPoint(x: x(temperature, rect), y: rect.minY))
                    path.addLine(to: CGPoint(x: x(temperature, rect), y: rect.maxY))
                }
                .stroke(Theme.border.opacity(0.7), lineWidth: 1)
                Text("\(Int(temperature))°")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.tertiaryInk)
                    .position(x: x(temperature, rect), y: rect.maxY + 10)
            }
            ForEach([50.0, 75, 100], id: \.self) { duty in
                Path { path in
                    path.move(to: CGPoint(x: rect.minX, y: y(duty, rect)))
                    path.addLine(to: CGPoint(x: rect.maxX, y: y(duty, rect)))
                }
                .stroke(Theme.border.opacity(0.7), lineWidth: 1)
                Text("\(Int(duty))%")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.tertiaryInk)
                    .position(x: rect.minX - 15, y: y(duty, rect))
            }
            curvePath(rect, closed: true)
                .fill(Theme.cool.opacity(0.12))
            curvePath(rect, closed: false)
                .stroke(Theme.cool, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            liveMarker(rect)
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                handle(index: index, point: point, rect: rect)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in drag(value, rect: rect) }
                .onEnded { _ in endDrag() }
        )
    }

    @ViewBuilder
    private func liveMarker(_ rect: CGRect) -> some View {
        if let temperature = model.cpuTemperature, temperature.isFinite {
            let duty = Double(shown.duty(for: temperature))
            let markerX = x(temperature, rect)
            Path { path in
                path.move(to: CGPoint(x: markerX, y: rect.minY))
                path.addLine(to: CGPoint(x: markerX, y: rect.maxY))
            }
            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            Circle()
                .fill(Theme.accent)
                .frame(width: 8, height: 8)
                .position(x: markerX, y: y(duty, rect))
            Text(String(format: L10n.text("curveCurrent"), temperature, Int(duty)))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .fixedSize()
                .position(x: min(max(markerX, rect.minX + 60), rect.maxX - 60), y: rect.minY - 9)
        }
    }

    private func handle(index: Int, point: FanCurvePoint, rect: CGRect) -> some View {
        let center = CGPoint(x: x(point.temperature, rect), y: y(Double(point.duty), rect))
        return ZStack {
            Circle()
                .fill(Theme.cool.opacity(dragging == index ? 0.25 : 0.08))
                .frame(width: 26, height: 26)
            Circle()
                .fill(Theme.surface)
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(Theme.cool, lineWidth: 2.5))
            Text("\(index + 1)")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Theme.cool)
            if dragging == index {
                Text("\(Int(point.temperature))°C · \(point.duty)%")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.cool)
                    .fixedSize()
                    .offset(y: center.y < rect.minY + 30 ? 22 : -20)
            }
        }
        .position(center)
        .help(String(format: L10n.text("curvePointHelp"), index + 1))
    }

    private func drag(_ value: DragGesture.Value, rect: CGRect) {
        if dragging == nil {
            let nearest = points.enumerated().min { lhs, rhs in
                distance(lhs.element, value.startLocation, rect) < distance(rhs.element, value.startLocation, rect)
            }
            guard let nearest, distance(nearest.element, value.startLocation, rect) <= 16 else { return }
            dragging = nearest.offset
            draft = points
        }
        guard let index = dragging else { return }
        let temperature = Self.temperatures.lowerBound +
            Double((value.location.x - rect.minX) / rect.width) * (Self.temperatures.upperBound - Self.temperatures.lowerBound)
        let duty = 30 + Double((rect.maxY - value.location.y) / rect.height) * 70
        var edited = shown
        edited.movePoint(
            index,
            temperature: min(Self.temperatures.upperBound, max(Self.temperatures.lowerBound, temperature)),
            duty: Int(duty.rounded())
        )
        draft = edited.curvePoints
    }

    private func distance(_ point: FanCurvePoint, _ location: CGPoint, _ rect: CGRect) -> CGFloat {
        hypot(x(point.temperature, rect) - location.x, y(Double(point.duty), rect) - location.y)
    }

    private func endDrag() {
        if let draft { model.updateCurvePoints(draft, smooth: curve.isSmooth) }
        draft = nil
        dragging = nil
    }

    // MARK: Fields

    private var pointFields: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow {
                Text("")
                ForEach(0..<FanCurveSettings.pointCount, id: \.self) { index in
                    Text(String(format: L10n.text("curvePoint"), index + 1))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.cool)
                        .frame(maxWidth: .infinity)
                }
            }
            GridRow {
                Text(L10n.text("curveTemperature"))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.secondaryInk)
                    .gridColumnAlignment(.leading)
                ForEach(0..<FanCurveSettings.pointCount, id: \.self) { index in
                    pointField(
                        value: Int(points[index].temperature), unit: "°C", highlighted: dragging == index
                    ) { value in
                        var edited = curve
                        edited.movePoint(index, temperature: Double(value))
                        model.updateCurvePoints(edited.curvePoints, smooth: curve.isSmooth)
                    }
                }
            }
            GridRow {
                Text(L10n.text("curveDuty"))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.secondaryInk)
                ForEach(0..<FanCurveSettings.pointCount, id: \.self) { index in
                    pointField(value: points[index].duty, unit: "%", highlighted: dragging == index) { value in
                        var edited = curve
                        edited.movePoint(index, duty: value)
                        model.updateCurvePoints(edited.curvePoints, smooth: curve.isSmooth)
                    }
                }
            }
        }
    }

    private func pointField(value: Int, unit: String, highlighted: Bool, commit: @escaping (Int) -> Void) -> some View {
        CurvePointField(value: value, unit: unit, highlighted: highlighted, commit: commit)
    }
}

/// Focus loss and popover dismissal can arrive in either order.
@MainActor
final class CurvePointEdit {
    private var pending: Task<Void, Never>?
    private var typed: Int?

    var isPending: Bool { pending != nil }

    func schedule(_ text: String, current: Int, commit: @escaping (Int) -> Void) {
        pending?.cancel()
        pending = nil
        typed = nil
        guard let number = Int(text.filter(\.isNumber)), number != current else { return }
        typed = number
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.flush(commit)
        }
    }

    func flush(_ commit: (Int) -> Void) {
        pending?.cancel()
        pending = nil
        guard let number = typed else { return }
        typed = nil
        commit(number)
    }
}

/// A number box that applies what was typed shortly after typing stops, on
/// Return, or when focus moves away. The menu-bar popover rarely moves focus,
/// so waiting for that alone would leave typed values unused.
private struct CurvePointField: View {
    let value: Int
    let unit: String
    let highlighted: Bool
    let commit: (Int) -> Void

    @State private var text = ""
    @State private var edit = CurvePointEdit()
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 1) {
            TextField("", text: Binding(
                get: { text },
                set: { input in
                    text = input
                    edit.schedule(input, current: value, commit: commit)
                }
            ))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 11, design: .monospaced))
                .focused($focused)
                .onSubmit { apply() }
            Text(unit)
                .font(.system(size: 9))
                .foregroundStyle(Theme.tertiaryInk)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(highlighted || focused ? Theme.cool : Theme.border, lineWidth: 1)
        )
        .onAppear { text = String(value) }
        .onChange(of: value) { newValue in
            // Follow drags and stored corrections unless the user is mid-typing.
            if !edit.isPending { text = String(newValue) }
        }
        .onChange(of: focused) { isFocused in
            if !isFocused { apply() }
        }
        .onDisappear { edit.flush(commit) }
    }

    private func apply() {
        // Show the stored value now; a change it causes arrives through onChange(of: value),
        // already adjusted for neighbouring points and limits.
        text = String(value)
        edit.flush(commit)
    }

}
