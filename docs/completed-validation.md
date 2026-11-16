# Completed validation and history

Updated 2026-11-16. This file records finished work moved out of
[TODO.md](../TODO.md); TODO keeps open items only.
Pump-specific details and measured data: [pump-control-notes.md](pump-control-notes.md).

## 中文摘要

- **FAN3**：更换线材后恢复 RPM/模式反馈，三路均可调速；同占空比下 Fan3 比
  Fan1/2 高约 10–14%，已用 -10% 占空比补偿处理。
- **水泵**：九州风神 LS520 WH 为 3-pin 定速泵；AIO_PUMP 保持 Full Speed；
  CPU_OPT 与 CPU_FAN 联动，CPU_FAN ≥70% 才稳定，50%/40% 会剧烈寻速；
  泵已接回 AIO_PUMP，CPU_FAN 改为 PWM 驱动四针冷排风扇。
- **用户决定**：整机重启/睡眠唤醒/重新登录恢复检查暂无必要；LD 长时间运行和
  USB 异常恢复无明显问题，均不再列为待办。
- 历史 build 9/10/11 等验收记录保留在下方。

## 2026-11-16

### Smart Device V2 FAN3

- The user replaced the cable; FAN3 recovered RPM and control-mode feedback.
- FAN3 is detected in **DC** mode: 50% ≈ 975 RPM, 100% ≈ 1408 RPM; speed-up and
  restore verified.
- Three-channel measurements: Fan1 ≈ 796–1255 RPM, Fan2 ≈ 811–1293 RPM,
  Fan3 ≈ 896–1408 RPM. At the same duty Fan3 is about 10–14% faster than
  Fan1/Fan2; this looks like a different fan model/unit, not a channel fault.
- Added a per-fan duty trim in the app. Fan3 is set to **-10%**; with a 35% base
  target the readback is 30%.
- Acceptance: all three channels are controllable; the physical position/channel
  mapping is recorded from the user's wiring; the Fan3 offset is handled in
  software and is no longer treated as a FAN3 channel problem.

### Pump DC / channel validation

- Pump: DeepCool LS520 WH, 3-pin fixed-speed unit (12 V / 0.47 A, rated
  3100 RPM ±10%).
- **AIO_PUMP (index 5)**: PWM/Full Speed 100% gives ≈ 3325–3383 RPM, stable.
  A PWM curve of 80/90/100% only changes the duty readback (93%); the pump stays
  at 3341 RPM. DC 80% also does not reduce the speed.
- **CPU_OPT (index 6)** is linked to CPU_FAN: with CPU_FAN in DC mode, 70% gives
  ≈ 3325–3375 RPM and is stable; 60% has occasional 1011/1610/3470 RPM dropouts;
  50%/40% hunt between 233 and 3619 RPM and are unsafe.
- Conclusion: the pump is fixed-speed with no usable stable intermediate speed.
  Keep **AIO_PUMP at Full Speed 100%**. The pump is back on AIO_PUMP (index 5)
  and CPU_FAN is in **PWM** mode for the 4-pin radiator fans.
- LiquidBar shows pump RPM read-only (`motherboardMapping.pumpIndex`); the
  persistent service still controls CPU_FAN only. If pump noise becomes
  unacceptable, replace the AIO/pump with a PWM-controlled or quieter unit, or
  test a free CHA_FAN header in DC mode (expected to retain the fixed-speed
  behavior; needs measurement).
- Full data and sources: [pump-control-notes.md](pump-control-notes.md).

### Decisions

- A full reboot / sleep-wake / re-login recovery check is not needed (user
  decision).
- LD long-running display and USB recovery are considered fine (user decision);
  no further TODO.
- The persistent fan service is an account-scoped limited capability. The local
  injection negative test did not pass and the user accepts this; programs under
  the same UID may use it, so process-exclusive isolation is not claimed. Other
  UIDs must not receive the capability.

## Historical completed boundaries

- build 11 added CPU chip and native vector GPU icons, colored by each sensor;
  unknown values are gray. CPU/liquid thresholds are unchanged; GPU 70°C/85°C
  are display references only, with no new GPU alert or control. Passed 52 tests,
  release/signature checks and light/dark render checks; the user confirmed the
  menu bar icons and colors. The user's CPU+GPU preference and existing settings
  were preserved; GPU history continued and the radiator service stayed normal.
- build 10 added the CPU / GPU / CPU+GPU menu-bar temperature choice, with old
  configurations defaulting to CPU. Passed 50 Swift tests, release/signature
  checks and an in-app CUA switch through all three options; the user confirmed
  CPU+GPU and saved `cpuAndGPU`. Missing or stale GPU data shows `--` rather than
  substituting CPU; CPU/liquid alert rules did not change.
- build 9 added native IORegistry GPU monitoring: temperature, a fan RPM set and
  driver-reported percentage, power, temperature history and read-only
  `--gpu-status`. Valid 0 RPM is distinguished from missing data; the app does
  not claim three physical fans can be measured separately, and does not call the
  driver percentage a PWM duty. GPU self-control remains a separate research
  item. Passed 47 Swift tests, release build, signature/manifest checks and three
  native CLI vs. independent ioreg comparisons; observed a valid 0 RPM with
  natural recovery to ≈ 1045 RPM. The build was installed and the service
  signature updated; CUA confirmed the GPU temperature/RPM/percentage, the
  monitoring-only label and the CPU/GPU history chart. The radiator service was
  normal; no physical speed test or reboot check was repeated.
- Earlier fixes: helper request-ID anomalies, multi-device discovery, and the
  optional-device UI path were fixed. The earlier build 6 software acceptance recorded
  30 Swift and 34 Python tests; the build 7 radiator-fan control panel was
  accepted separately.
- Smart Fan 1/2 speed-up and restore were measured separately; the FAN3 issue is
  resolved above.
- CPU_FAN measured ≈ 2200 RPM at 100% and ≈ 920 RPM at 30%, then restored
  motherboard automatic control; the user heard the noise change but other noise
  sources remained. A 0% request still produced ≈ 550 RPM; this is the observed
  hardware minimum, not a software bug to fix.
- NZXT strips, cooler ARGB and basic LD display were visually confirmed; no
  redevelopment is required.
- The LD device exposes numeric fields only. Arbitrary image/GIF support,
  AURA/NZXT animation phase synchronization and Developer ID notarization are
  outside the confirmed scope and are not automatically added as TODOs.

## Build history (from the earlier TODO intro)

- build 7: radiator fan main panel.
- build 8: optional persistent CPU fan service.
- build 9: GPU temperature and fan monitoring.
- build 10: optional CPU/GPU menu-bar display.
- build 11: icons and independent temperature colors.
- 0.3.0 build 12: DMG install, first-run setup, Claude warm-color UI.
- builds 26–31: merged settings pages, rebuilt lighting auto-apply and the
  two-column color panel, all-lighting color control, grouped channel rules,
  fan-service signature self-check and authorization gating.
