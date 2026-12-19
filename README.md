# LiquidBar

[简体中文](README.zh-CN.md)

LiquidBar is a native macOS menu-bar monitor and controller for individually
detected cooling, lighting, and numeric-display devices.

## Device interfaces

| Interface | Available functions | Limits |
| --- | --- | --- |
| NZXT Smart Device V2 (`1e71:2006`) | Three fan channels, RPM/duty, presets, CPU temperature curve, HUE2 lighting | Splitters share a channel. A spinning fan can lack tach feedback. Lighting needs compatible accessories on the RGB ports. |
| ASUS AURA USB (`0b05:18f3`, `1939`, `19af`) | Fixed color, brightness-scaled color, off, breathing, rainbow | `18f3` uses configuration-derived mainboard/ARGB channels. Other models use liquidctl, whose dynamic/off commands may affect all channels. Animation phase is not guaranteed to match NZXT. |
| DeepCool LD-Series (`3633:000a`) | CPU temperature, utilization and power; °C/°F | Numeric fields, not images/GIFs. Requires valid telemetry and ongoing updates. The tested unit goes dark after updates stop; this is its timeout behavior, not a screen power-off command. |
| AMD GPU IORegistry `PerformanceStatistics` | GPU temperature, one aggregate fan RPM/driver-reported percentage, power and temperature history | Read-only; tested with the Sapphire NITRO+ RX 5700 XT SE. Missing metrics stay unavailable and valid zero readings remain zero. No GPU fan-speed writes or per-physical-fan readings. |
| AMDRyzenCPUPowerManagement **0.7.2** | CPU metrics and experimental NCT67xx motherboard fan control | Requires explicit detection, physical header mapping and driver authorization. Generic labels do not prove header locations. |

These are implemented interfaces, not universal hardware validation. The current
development machine is a Ryzen 9 3900X / ASUS TUF Gaming X570-PLUS Hackintosh
with NCT6798D. LiquidBar does not change the BIOS PWM/DC mode.

## Operation

- In Settings, choose CPU, GPU, or CPU + GPU for the menu-bar temperatures.
  Older settings keep CPU-only display. Missing/stale GPU data shows `GPU --°`.
  This display choice does not change fan targets, temperature curves, or CPU
  alert rules.
- Menu-bar temperatures use CPU/graphics-card icons and independent sensor colors.
  Normal values are teal, warm values orange and hot values red; unavailable values
  are neutral. CPU colors use their configured thresholds. GPU colors use
  70°C/85°C as display references only, without adding GPU alerts or fan control.
  Both light and dark appearances have separate palettes.

- CPU sampling and 24-hour history are independent of USB and motherboard
  authorization.
- Settings → General → Update frequency offers Smooth, Balanced (default) and
  Eco: CPU/GPU telemetry every 1, 2 or 4 seconds; USB devices every 1/2/3 seconds
  while the panel is open and 3/5/6 seconds while it is closed. History remains
  at 5 seconds. Eco reduces wakeups but adds menu-bar and alert latency.
- GPU temperature and fan feedback appear in the main fan panel and are sampled
  independently of USB and motherboard authorization. GPU temperature is also
  recorded in history. The GPU fan row is monitoring-only: no macOS fan write
  interface with verified automatic restoration is implemented. The reported
  percentage is not labelled PWM duty, and GPU data does not yet drive Smart curves.
- Targets and measured RPM/duty are separate. Manual presets disable the Smart
  CPU-temperature curve. This software curve is not uploaded to the controller
  as an autonomous curve.
- The panel has two tabs, Cooling and Lighting. On the Cooling tab the left
  column holds the temperature readings, the trend chart and the temperature
  curve; the right column holds presets, NZXT, the motherboard radiator and the GPU.
- The temperature curve has five points. Drag them on the chart, or type each
  point's temperature and duty below it; temperatures rise from point to point
  and no duty is lower than the one before. The defaults are 40°C 30%, 45°C 48%,
  50°C 65%, 55°C 83% and 60°C 100%, an even climb, joined by a smooth curve that never goes
  beyond its neighbouring points; turn Smooth off for straight segments. Below
  point 1 the fans use point 1's duty and above point 5 point 5's; at 75°C or
  without a CPU reading they run at full speed. A dashed line and dot follow the
  live CPU temperature. Speed rises at once; it drops only after the CPU cools
  3°C below the temperature that set the current duty, or after the curve has
  asked for less for 10 seconds, so brief Ryzen Tctl spikes do not toggle the
  fans. On upgrade the 0.5.x default curve becomes these five points; an edited
  curve becomes five points joined by straight segments, keeping its shape.
- NZXT and the radiator each have their own Control choice, independent of each
  other. NZXT offers Temperature curve or Manual; Motherboard auto is shown greyed
  out because the NZXT controller is on USB, out of the motherboard's reach. The
  radiator offers Temperature curve, Manual and Motherboard auto. Dragging a
  slider switches only that channel to manual. Each row's tag names its source:
  Curve, Manual or Motherboard auto. The pump reads "Fixed speed · read only" and
  the GPU fan "GPU auto · read only", because macOS has no verified restorable
  write interface for it.
- An armed Smart curve renews a 15-second helper lease. Lost updates, parent EOF
  or normal termination trigger a best-effort full-speed request on all three
  channels. Explicitly switching the curve off freezes the current curve duty as
  manual targets; only an unconfirmed write falls back to full speed. Manual
  presets instead apply their chosen targets. USB failure, a hung driver or a
  forcibly killed helper can prevent this fallback, so physical verification
  remains necessary.
- Lighting is set on the panel's Lighting tab, and also in Settings. Changes
  apply automatically. The **All lighting** card applies color,
  effect and brightness to every group; each group can then be adjusted
  separately. Selecting a channel shows its saved settings and writes nothing until
  you change them. A group with a single channel does not offer “All channels”.
  The cooler ARGB and the GPU ARGB input share the motherboard's 5 V ARGB
  header; the **Cooler + GPU lighting** group writes that channel. Do not
  connect standard ARGB to a proprietary NZXT lighting connector.
- Motherboard fans remain under existing firmware control by default. The main
  panel has a separate Radiator Fan slider for a confirmed CPU_FAN header
  (30–100%), with measured RPM/duty, automatic/manual state and a button to
  restore motherboard automatic control. Confirming the CPU header does not enable
  AIO_PUMP control. The driver can authorize access for the worker-process lifetime.
  Presets include the verified CPU_FAN radiator target. After a restart or wake the
  motherboard keeps the radiator, and a preset is highlighted only while the
  radiator matches it. With the persistent fan service, a CPU at 75°C or above
  accepts and keeps only 100%; lower manual values return to motherboard control.
  With the radiator on Temperature curve, CPU_FAN uses the same curve within
  30–100%, and 100% at 75°C or without CPU data. Switching the radiator to manual
  or Motherboard auto affects only the radiator; NZXT keeps its own mode. A preset
  switches both to manual. AIO_PUMP is monitoring-only in the panel.
- An independent worker attempts to restore only the motherboard channels it
  overrides after app exit, lost heartbeat or pipe closure. Restoration failures
  are reported, and quitting then asks for confirmation. This cannot cover kernel crashes, power loss or SIGKILL of the
  worker itself.
- Chinese/English UI, login startup, wake recovery and optional thermal alerts
  are available. There is no telemetry or automatic network access.

## Requirements and build

- macOS 13 or later; Swift 5.10 or later.
- Homebrew liquidctl 1.16 or later (`brew install liquidctl`).
- VirtualSMC/SMCAMDProcessor for the tested temperature path. Motherboard control
  requires the exact AMDRyzenCPUPowerManagement ABI listed above.

```bash
swift test
/usr/local/opt/liquidctl/libexec/bin/python -m unittest discover -s Tests/Python
./scripts/build_dmg.sh
```

On Apple Silicon use `/opt/homebrew/opt/liquidctl/libexec/bin/` for Python.
The app locates either prefix and does not install dependencies. The generated
`dist/LiquidBar.app` is ad-hoc signed for local use, not Developer-ID notarized.

`.pre-commit-config.yaml` mirrors the CI job: `swift build`, `swift test`, the
helper syntax checks and the README cross-link check. Install it once with
`prek install` (or `uvx prek install`) so those run before every commit; they
take about 15 seconds against a warm build.

## Install

Open `dist/LiquidBar-<version>.dmg`, drag **LiquidBar.app** to Applications and
launch it. When upgrading, quit the running LiquidBar from its menu first and
wait for its workers to finish. Gatekeeper may require System Settings →
Privacy & Security → “Open Anyway” for the ad-hoc signature.

On first launch the Setup Assistant checks liquidctl, the CPU temperature sensor,
the GPU and connected devices, then requests notification permission and the
login-item registration. It can be reopened from **Settings → Setup Assistant**
at any time. Settings, logs and history live in
`~/Library/Application Support/LiquidBar/`; back that directory up before an
upgrade.

For development, `./scripts/install_app.sh` copies `dist/LiquidBar.app` to
`/Applications` and launches it.

## Optional persistent CPU fan service

A dedicated LaunchDaemon can authorize the radiator slider across app and computer
restarts, without another “Until Process Terminate” prompt. Initial installation
requires administrator access. This build permits only the verified CPU_FAN index 1
on NCT6798D `0xD42B` with driver 0.7.2; it does not control AIO_PUMP or the chipset fan.
AIO_PUMP RPM is monitoring-only in the panel.
It is not a generic motherboard service for unverified header mappings.

Authorization covers the current login account: other programs under the same UID
may also use this limited fan capability. On this machine, a candidate carrying
hardened-runtime flags could still be injected while passing the exact code-hash
check. Static signature verification therefore does not prove process isolation.
Installation requires explicit acceptance of account scope. The service remains
limited to CPU_FAN at 30–100% and restoration of automatic control; it exposes no
arbitrary root command, file-write or driver-selector interface and does not change EFI.

The app carries the matching service package inside its bundle. Install or update
it from **Settings → Motherboard → Install/Update fan service**. LiquidBar quits,
restores automatic fan control, asks macOS for administrator rights, installs the
service and reopens itself. Nothing outside the app has to be run by hand.

For repository development the equivalent CLI remains:

```bash
sudo ./scripts/install_fan_service.sh --account-scoped
```

When LiquidBar is replaced by a different build, the installed service is pinned
to the old code hash and the app shows **Needs update**. The app also compares the
running process and the on-disk bundle against the service requirement: a stale
process after an in-place app replacement shows **Restart required** with a restart
action instead of a raw signature error. The launch permission check asks once;
upgrades are never accepted automatically.

The GUI and daemon retain hardened runtime and exact code-signature checks as
additional constraints. Installation records their signatures, the current login
UID and `authorizationScope: "user-account"` in root-owned configuration. After
an app upgrade changes its signature, run the service installer again; new version
signatures are not accepted automatically. Installed files are:

- `/Library/PrivilegedHelperTools/com.hermanzhaozzzz.LiquidBar.FanControl`
- `/Library/LaunchDaemons/com.hermanzhaozzzz.LiquidBar.FanControl.plist`
- `/Library/Application Support/LiquidBar/FanControl/config.json`
- Log: `/Library/Logs/LiquidBarFanControl.log`

Persistent authorization does not mean a permanent manual duty. Client disconnect,
a 15-second lease expiry or a temperature guard restores motherboard automatic
control. Upgrade and removal wait for verified normal restoration and stop on
failure without forcing termination. Installation, removal and rollback refuse to
proceed while the GUI or its workers are running. Removal retains logs and backups:

```bash
sudo ./scripts/uninstall_fan_service.sh
```

An upgrade prints the root-owned backup directory. For rollback, first restore
the older GUI matching that backup's signature, then pass the directory name to
`sudo ./scripts/rollback_fan_service.sh BACKUP_NAME --account-scoped`.

## Hardware checks

Read GPU telemetry without opening the GUI or changing cooling settings:

```bash
/Applications/LiquidBar.app/Contents/MacOS/LiquidBar --gpu-status
```

The default diagnostic reads status; Smart initialization enables reports:

```bash
/usr/local/opt/liquidctl/libexec/bin/python scripts/hardware_smoke_test.py
```

An attended test raises selected Smart channels by five percentage points, then
restores and checks original duties. Stop other controller-accessing apps first:

```bash
/usr/local/opt/liquidctl/libexec/bin/python scripts/hardware_smoke_test.py --write --channels 1 2
```

A spinning fan without tach feedback requires one explicitly selected channel
and `--observe-missing-tach`; duty readback is not proof of speed change. RGB
color, display content, header mapping and sleep/wake need separate physical
checks. Mock tests and successful builds do not replace those checks.

### Pump control notes

The DeepCool LS520 WH pump on the development machine is a **3-pin, fixed-speed**
unit (3100 RPM ±10%). The ASUS TUF X570-PLUS manual lists AIO_PUMP as **Full Speed**
by default and links CPU_OPT to CPU_FAN. A BIOS AIO_PUMP curve at 80–100% changes
only the duty readback, not the pump RPM; 50–60% makes the pump hunt between roughly
230 and 3600 RPM. LiquidBar monitors pump RPM read-only and the persistent service
controls CPU_FAN only. Keep the pump on **AIO_PUMP at Full Speed**, and use
**CPU_FAN in PWM mode** for the 4-pin radiator fans (35–40% on the panel slider).
Measured data and sources: [docs/pump-control-notes.md](docs/pump-control-notes.md).

## License

Copyright © 2026 Huanan Zhao. [GPL-3.0-or-later](LICENSE).
See [NOTICE.md](NOTICE.md) for third-party sources and notices.
