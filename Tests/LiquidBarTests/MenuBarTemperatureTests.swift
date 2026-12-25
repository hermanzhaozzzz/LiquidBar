import Foundation
import AppKit
import SwiftUI
import Testing
@testable import LiquidBar

@Test @MainActor
func closingCurveEditorFlushesOnlyTheLatestPendingEdit() async throws {
    let edit = CurvePointEdit()
    var values: [Int] = []
    let commit: (Int) -> Void = { values.append($0) }
    edit.schedule("6", current: 50, commit: commit)
    edit.schedule("62", current: 50, commit: commit)
    edit.flush(commit)
    edit.flush(commit)
    #expect(values == [62])
    #expect(!edit.isPending)
    for replacement in ["", "50"] {
        edit.schedule("70", current: 50, commit: commit)
        edit.schedule(replacement, current: 50, commit: commit)
        edit.flush(commit)
    }
    #expect(values == [62])
    edit.schedule("65", current: 62, commit: commit)
    // Other AppKit tests can occupy the main actor before the debounce task starts.
    let deadline = ContinuousClock.now + .seconds(5)
    while edit.isPending && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(values == [62, 65])
    edit.flush(commit)
    #expect(values == [62, 65])
}

@Test @MainActor
func popoverRebuildKeepsSelectionAndFitsBeforePresentation() {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SettingsStore(baseDirectory: directory)
    let model = AppModel(settingsStore: store, historyStore: HistoryStore(baseDirectory: directory),
                         fanServiceInstalled: { false })
    model.loadPreviewState()
    let selection = PanelSelection()
    func makeContent() -> NSHostingController<PopoverView> {
        let controller = NSHostingController(rootView: PopoverView(
            model: model, store: store, selection: selection, openSettings: {}, openFanService: {}, quit: {}
        ))
        controller.sizingOptions = .preferredContentSize
        return controller
    }
    let popover = NSPopover()
    popover.contentViewController = makeContent()
    let coolingSize = popover.contentViewController?.view.fittingSize
    #expect(coolingSize?.width == 780)
    selection.tab = .lighting
    model.selectedRange = .oneHour
    popover.contentViewController = nil
    let reopened = makeContent()
    popover.contentViewController = reopened
    #expect(reopened.rootView.selection.tab == .lighting)
    #expect(reopened.rootView.model.selectedRange == .oneHour)
    #expect(reopened.view.fittingSize.width == coolingSize?.width)
    #expect(reopened.view.fittingSize.height > 0)
}

@Test @MainActor
func menuBarUpdatesReadLatestValuesOncePerBurst() async {
    let updates = MenuBarUpdates()
    var value = 0
    var rendered: [Int] = []
    for next in 1...3 {
        updates.schedule { rendered.append(value) }
        value = next
    }
    #expect(rendered.isEmpty)
    await withCheckedContinuation { done in
        DispatchQueue.main.async { done.resume() }
    }
    #expect(rendered == [3])
    await withCheckedContinuation { done in
        updates.schedule {
            rendered.append(4)
            done.resume()
        }
    }
    #expect(rendered == [3, 4])
}

@Test @MainActor
func menuBarSkipsOnlyVisuallyIdenticalUpdates() {
    let updates = MenuBarUpdates()
    func display(_ gpu: Double?, alert: AlertSeverity = .normal,
                 mode: MenuBarTemperatureDisplay = .cpuAndGPU,
                 appearance: NSAppearance.Name = .aqua) -> MenuBarDisplay {
        let items = AppModel.menuBarItems(cpuTemperature: 61, gpuTemperature: gpu, temperatureDisplay: mode)
        return MenuBarDisplay(items: items, alert: alert, appearance: appearance)
    }
    #expect(updates.needsRender(display(69.8)))
    #expect(!updates.needsRender(display(69.9)))
    // Both round to 70°, but the second reading has reached the warning threshold.
    #expect(display(69.9).text == display(70).text)
    #expect(updates.needsRender(display(70)))
    #expect(updates.needsRender(display(71)))
    #expect(updates.needsRender(display(71, alert: .warning)))
    #expect(updates.needsRender(display(71, alert: .critical)))
    #expect(updates.needsRender(display(71, alert: .critical, appearance: .darkAqua)))
    #expect(updates.needsRender(display(71, mode: .gpu)))
    #expect(updates.needsRender(display(nil, mode: .gpu)))
    #expect(!updates.needsRender(display(.nan, mode: .gpu)))
    #expect(updates.needsRender(display(71, mode: .gpu)))
    #expect(updates.needsRender(display(71, mode: .cpu)))
    #expect(!updates.needsRender(display(90, mode: .cpu)))
}

@Test @MainActor
func menuBarSelectsCPUOrGPU() {
    #expect(AppModel.formatMenuBarText(cpuTemperature: 61.2, gpuTemperature: 52.4,
                                      temperatureDisplay: .gpu) == "GPU 52°")
    #expect(AppModel.formatMenuBarText(cpuTemperature: 61.2, gpuTemperature: 52.4,
                                      temperatureDisplay: .cpuAndGPU) == "CPU 61°  GPU 52°")
    #expect(AppModel.formatMenuBarText(cpuTemperature: 61.2, gpuTemperature: 52.4,
                                      temperatureDisplay: .cpu) == "CPU 61°")
}

@Test @MainActor
func menuBarNeverSubstitutesCPUForMissingOrStaleGPU() {
    let now = Date()
    let stale = GPUSnapshot(sampledAt: now.addingTimeInterval(-7),
                            devices: [GPUReading(id: 1, name: "Radeon", temperature: 52)])
    #expect(AppModel.formatMenuBarText(cpuTemperature: 61,
                                      gpuTemperature: stale.primaryReading(now: now)?.temperature,
                                      temperatureDisplay: .gpu) == "GPU --°")
    #expect(AppModel.formatMenuBarText(cpuTemperature: 61,
                                      temperatureDisplay: .cpuAndGPU) == "CPU 61°  GPU --°")
    #expect(AppModel.formatMenuBarText(cpuTemperature: 61, gpuTemperature: .nan,
                                      temperatureDisplay: .gpu) == "GPU --°")
}

@Test @MainActor
func menuBarTemperaturePreferencePersistsWithoutChangingCoolingSettings() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SettingsStore(baseDirectory: directory)
    store.value.manualFanDuty = [42, 53, 61]
    for mode in MenuBarTemperatureDisplay.allCases {
        store.value.menuBarTemperatureDisplay = mode
        let restored = SettingsStore(baseDirectory: directory)
        #expect(restored.value.menuBarTemperatureDisplay == mode)
        #expect(restored.value.manualFanDuty == [42, 53, 61])
    }
}

@Test
func menuBarColorsUseEachSensorAndKeepGPUThresholdsVisualOnly() {
    var thresholds = AlertThresholds()
    thresholds.cpuWarning = 65
    thresholds.cpuCritical = 80
    let cpu = MenuBarTemperatureItem(sensor: .cpu, temperature: 70, thresholds: thresholds)
    let gpu = MenuBarTemperatureItem(sensor: .gpu, temperature: 69.9, thresholds: thresholds)
    #expect(cpu.level == .warning)
    #expect(gpu.level == .normal)
    #expect(MenuBarTemperatureItem(sensor: .gpu, temperature: 70, thresholds: thresholds).level == .warning)
    #expect(MenuBarTemperatureItem(sensor: .gpu, temperature: 85, thresholds: thresholds).level == .critical)
    #expect(MenuBarTemperatureItem(sensor: .gpu, temperature: nil, thresholds: thresholds).level == nil)
    #expect(MenuBarTemperatureItem(sensor: .gpu, temperature: .nan, thresholds: thresholds).formattedTemperature == "--°")
    #expect(ThermalPolicy.instantaneousSeverity(cpu: 60, thresholds: thresholds) == .normal)
}

@Test @MainActor
func menuBarNativeSymbolsKeepIndependentColorsDuringCPUAlarm() throws {
    let items = AppModel.menuBarItems(cpuTemperature: 95, gpuTemperature: 52,
                                      temperatureDisplay: .cpuAndGPU)
    let title = MenuBarTemperatureRenderer.title(items: items, alert: .critical)
    let string = title.string as NSString
    #expect(!title.string.contains("CPU"))
    #expect(!title.string.contains("GPU"))
    let cpuColor = title.attribute(.foregroundColor, at: string.range(of: "95°").location,
                                  effectiveRange: nil) as? NSColor
    let gpuColor = title.attribute(.foregroundColor, at: string.range(of: "52°").location,
                                  effectiveRange: nil) as? NSColor
    #expect(cpuColor?.usingColorSpace(.deviceRGB) == MenuBarTemperatureRenderer.color(for: .critical).usingColorSpace(.deviceRGB))
    #expect(gpuColor?.usingColorSpace(.deviceRGB) == MenuBarTemperatureRenderer.color(for: .normal).usingColorSpace(.deviceRGB))
    var images: [NSImage] = []
    title.enumerateAttribute(.attachment, in: NSRange(location: 0, length: title.length)) { value, _, _ in
        if let attachment = value as? NSTextAttachment,
           let image = (attachment.attachmentCell as? NSTextAttachmentCell)?.image { images.append(image) }
    }
    #expect(images.count == 2)
    #expect(images.allSatisfy { !$0.isTemplate })

    // Optional synthetic strips for visual review, never a live status-bar screenshot.
    guard let directory = ProcessInfo.processInfo.environment["LIQUIDBAR_STATUS_PREVIEW_DIR"] else { return }
    let cases: [(String, Double?, Double?, AlertSeverity)] = [
        ("Normal", 61, 52, .normal), ("CPU hot / GPU normal", 95, 52, .critical),
        ("GPU hot / CPU normal", 61, 86, .normal), ("GPU unavailable", 61, nil, .normal),
    ]
    for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
        let appearance = try #require(NSAppearance(named: appearanceName))
        var png: Data?
        appearance.performAsCurrentDrawingAppearance {
            let image = NSImage(size: NSSize(width: 450, height: 155))
            image.lockFocus()
            NSColor.windowBackgroundColor.setFill()
            NSRect(x: 0, y: 0, width: 450, height: 155).fill()
            NSAttributedString(string: "SYNTHETIC STATUS ITEMS · " + name, attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
            ]).draw(at: NSPoint(x: 16, y: 130))
            for (index, fixture) in cases.enumerated() {
                let y = CGFloat(103 - index * 28)
                NSAttributedString(string: fixture.0, attributes: [
                    .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor,
                ]).draw(at: NSPoint(x: 16, y: y))
                let fixtureItems = AppModel.menuBarItems(cpuTemperature: fixture.1,
                                                        gpuTemperature: fixture.2,
                                                        temperatureDisplay: .cpuAndGPU)
                MenuBarTemperatureRenderer.title(items: fixtureItems, alert: fixture.3)
                    .draw(at: NSPoint(x: 230, y: y))
            }
            image.unlockFocus()
            if let tiff = image.tiffRepresentation {
                png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            }
        }
        let data = try #require(png)
        let destination = URL(fileURLWithPath: directory).appendingPathComponent("synthetic-status-\(name).png")
        try data.write(to: destination)
    }
}
