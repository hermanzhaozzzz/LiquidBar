import AppKit
import SwiftUI

struct LightingGroupView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SettingsStore
    let role: String
    let title: String

    @State private var draft = LightingDraft()
    @State private var applyTask: Task<Void, Never>?

    private var realChannels: [String] { LightingSettings.channels(for: role) }

    private var channels: [String] {
        realChannels.count > 1 ? realChannels + ["sync"] : realChannels
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 6)
                Toggle("", isOn: powerBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(Theme.accent)
            }
            if channels.count > 1 {
                SteppedLever(options: channels.map { ($0, channelName($0)) }, selection: channelBinding)
            }
            HStack(spacing: 6) {
                ForEach(effects, id: \.0) { mode, label, symbol in
                    EffectChip(title: label, symbol: symbol, selected: draft.settings.mode == mode) {
                        draft.settings.mode = mode
                        scheduleApply(draft.settings)
                    }
                }
            }
            HStack(spacing: 8) {
                ForEach(Array(LightingPalette.colors.enumerated()), id: \.offset) { _, color in
                    ColorSwatch(color: color, selected: LightingPalette.matches(draft.settings, color), size: 20) {
                        var value = draft.settings
                        LightingPalette.apply(color, to: &value)
                        value.mode = "fixed"
                        draft.settings = value
                        scheduleApply(value)
                    }
                }
                ColorPicker("", selection: colorBinding, supportsOpacity: false)
                    .labelsHidden()
                    .fixedSize()
                    .help(L10n.text("customColor"))
                Text(L10n.text("customColor"))
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.tertiaryInk)
                Spacer()
            }
            .opacity(draft.settings.mode == "off" || draft.settings.mode == "rainbow" ? 0.35 : 1)
            .disabled(draft.settings.mode == "off" || draft.settings.mode == "rainbow")
            HStack(spacing: 8) {
                Text(L10n.text("brightness"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.secondaryInk)
                    .frame(width: 44, alignment: .leading)
                Slider(value: $draft.settings.brightness, in: 0...1)
                    .tint(Theme.accent)
                Text("\(Int((draft.settings.brightness * 100).rounded()))%")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.secondaryInk)
                    .frame(width: 32, alignment: .trailing)
            }
            .opacity(draft.settings.mode == "off" || draft.settings.mode == "rainbow" ? 0.35 : 1)
            .disabled(draft.settings.mode == "off" || draft.settings.mode == "rainbow")
            HStack(spacing: 6) {
                if model.busy {
                    ProgressView().controlSize(.mini)
                    Text(L10n.text("applying"))
                } else {
                    Text(L10n.text("autoApplyHint"))
                }
                Spacer()
            }
            .font(.system(size: 9))
            .foregroundStyle(Theme.tertiaryInk)
        }
        .cardSurface(padding: 11)
        .onAppear(perform: load)
        .onDisappear { flush(role) }
        .onChange(of: draft.settings) { _ in scheduleApply() }
        .onReceive(store.$value) { value in
            guard let stored = value.lightingSettings(for: role, channel: draft.settings.channel) else { return }
            if draft.receive(stored) { applyTask?.cancel() }
        }
    }

    private var powerBinding: Binding<Bool> {
        Binding(
            get: { draft.settings.mode != "off" },
            set: { on in draft.settings.mode = on ? "fixed" : "off" }
        )
    }

    private var channelBinding: Binding<String> {
        Binding(get: { draft.settings.channel }, set: { select(channel: $0) })
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: { Color(red: draft.settings.red, green: draft.settings.green, blue: draft.settings.blue) },
            set: { color in
                var value = draft.settings
                LightingPalette.apply(color, to: &value)
                draft.settings = value
            }
        )
    }

    private var effects: [(String, String, String)] {
        [
            ("fixed", L10n.text("fixed"), "circle.fill"),
            ("off", L10n.text("off"), "power"),
            ("breathing", L10n.text("breathing"), "wind"),
            ("rainbow", L10n.text("rainbow"), "rainbow"),
        ]
    }

    private func channelName(_ channel: String) -> String {
        if role == "aura" && channel == "led2" { return "ARGB 1" }
        switch channel {
        case "led1": return "RGB 1"
        case "led2": return "RGB 2"
        default: return L10n.text("allChannels")
        }
    }

    private func load() {
        let last = store.value.lighting?[role]?.channel ?? ""
        select(channel: channels.contains(last) ? last : channels[0])
    }

    // Choosing a channel shows its own settings; only an edit writes to it.
    private func select(channel: String) {
        flush(role)
        draft.load(store.value.lightingSettings(for: role, channel: channel) ?? LightingSettings(channel: channel))
    }

    private func scheduleApply(_ value: LightingSettings? = nil) {
        let snapshot = value ?? draft.settings
        // An explicit choice (value != nil) is sent even if the panel already shows it.
        guard value != nil || draft.hasEdits else {
            if draft.pending != snapshot {
                applyTask?.cancel()
                draft.pending = nil
            }
            return
        }
        applyTask?.cancel()
        draft.pending = snapshot
        let targetRole = role
        applyTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            applyTask = nil // Sent requests are queued by the model and never cancelled.
            draft.begin(snapshot)
            await model.applyLighting([targetRole: snapshot])
            draft.finish(snapshot)
        }
    }

    // Leaving the view or switching target sends the last edit instead of dropping it.
    private func flush(_ targetRole: String) {
        guard let pending = draft.pending else { return }
        applyTask?.cancel()
        draft.pending = nil
        let values = [targetRole: pending]
        Task { await model.applyLighting(values) }
    }
}
