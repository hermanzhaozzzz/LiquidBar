# 已完成验收与历史记录

更新于 2026-11-16。本文件记录从 [TODO.md](../TODO.md) 移出的已完成工作；
TODO 只保留未完成事项。
水泵细节与实测数据见 [pump-control-notes.md](pump-control-notes.md)。

## 摘要

- **FAN3**：更换线材后恢复 RPM/模式反馈，三路均可调速；同占空比下 Fan3 比
  Fan1/2 高约 10–14%，已用 -10% 占空比补偿处理。
- **水泵**：九州风神 LS520 WH 为 3-pin 定速泵；AIO_PUMP 保持全速；
  CPU_OPT 与 CPU_FAN 联动，CPU_FAN ≥70% 才稳定，50%/40% 会剧烈寻速；
  泵已接回 AIO_PUMP，CPU_FAN 改为 PWM 驱动四针冷排风扇。
- **用户决定**：整机重启/睡眠唤醒/重新登录恢复检查暂无必要；LD 长时间运行和
  USB 异常恢复无明显问题，均不再列为待办。
- 历史 build 9/10/11 等验收记录保留在下方。

## 2026-11-16

### Smart Device V2 的 FAN3

- 用户更换线材后，FAN3 恢复 RPM 和控制模式反馈。
- FAN3 以 **DC** 模式识别：50% 约 975 RPM，100% 约 1408 RPM；提速和恢复均已验证。
- 三通道实测：Fan1 约 796–1255 RPM，Fan2 约 811–1293 RPM，Fan3 约 896–1408 RPM。
  相同占空比下 Fan3 比 Fan1/Fan2 快约 10–14%；这更像是不同型号/个体的风扇，
  而不是通道故障。
- app 增加了每风扇占空比补偿。Fan3 设为 **-10%**；基础目标 35% 时读回为 30%。
- 验收：三路均可控；物理位置/通道映射已按用户接线记录；Fan3 偏差由软件补偿，
  不再当作 FAN3 通道问题。

### 水泵 DC / 通道验收

- 水泵：九州风神 LS520 WH，3-pin 定速泵（12 V / 0.47 A，额定 3100 RPM ±10%）。
- **AIO_PUMP（索引 5）**：PWM/全速 100% 时约 3325–3383 RPM，稳定。
  PWM 曲线 80/90/100% 只改变占空比读回（93%），泵仍保持 3341 RPM；
  DC 80% 也不会降低转速。
- **CPU_OPT（索引 6）** 与 CPU_FAN 联动：CPU_FAN 为 DC 时，70% 约 3325–3375 RPM，
  稳定；60% 偶发 1011/1610/3470 RPM 掉速；50%/40% 在 233–3619 RPM 之间寻速，
  不安全。
- 结论：泵是定速设计，没有可用的稳定中间转速。保持 **AIO_PUMP 全速 100%**。
  泵已接回 AIO_PUMP（索引 5），CPU_FAN 使用 **PWM** 模式驱动 4-pin 冷排风扇。
- LiquidBar 只读显示泵 RPM（`motherboardMapping.pumpIndex`）；持久服务仍只控制
  CPU_FAN。如果泵噪音不可接受，可更换支持 PWM 调速或更安静的 AIO/泵，或试接
  空闲的 CHA_FAN 进行 DC 控制（预期仍是定速行为，需实测）。
- 完整数据与来源：[pump-control-notes.md](pump-control-notes.md)。

### 显卡风扇控制研究

- macOS 没有可实时写入的用户态显卡风扇 API。AMD 驱动只在
  `PerformanceStatistics` 中只读暴露风扇 RPM 和百分比；SMC、AGPM 和 AMD kext
  用户客户端都不提供风扇写入。
- 可行的持久方案是通过 OpenCore 注入 `PP_PhmSoftPowerPlayTable` 设备属性。
  AMD 驱动在启动时应用它，可设置最低风扇转速、目标温度、ZeroRPM 行为和风扇曲线；
  它是启动时读取的表，不是实时滑条。
- 在 Windows 上用 GPU-Z + MorePowerTool 从本卡 VBIOS 生成表（或使用 CMMChris 的
  RX 5700 XT 生成器），把十六进制值作为 Data 注入 `DeviceProperties` 后重启。
  先备份 EFI，并且只改 Fan 字段。
- 完整笔记：[gpu-fan-control-notes.md](gpu-fan-control-notes.md)。

### 水冷 / 显卡灯光说明

- 主板 ASUS TUF X570-PLUS 只有一路 5V ARGB（Addressable Gen 2），水冷 ARGB 与
  显卡 ARGB 输入通过分线器共用这一路；AURA 写入本来就是整路写入，不存在独立的
  显卡 ARGB 通道。
- 面板右侧灯光组标题改为“水冷 + 显卡灯光 — ASUS AURA”，帮助文字说明两者共用
  同一通道；README 中英文同步。若显卡不跟随，优先检查 Windows 中 TriXX/Nitro
  Glow 的 External Source 设置和分线器数据脚，而不是 app 的写入目标。

### 决定

- 显卡风扇曲线注入（`PP_PhmSoftPowerPlayTable`）：研究完成；暂不实施
  （用户决定，2026-11-16）。笔记：
  [gpu-fan-control-notes.md](gpu-fan-control-notes.md)。
- 不需要完整的重启/睡眠唤醒/重新登录恢复检查（用户决定）。
- LD 长时间显示和 USB 恢复认为正常（用户决定），不再保留 TODO。
- 持久风扇服务是账户范围内的受限能力。本机注入负向测试未通过，用户接受；
  同一 UID 下的程序可以使用该能力，因此不声称进程级独占隔离。其他 UID 不得
  获得该能力。

## 历史验收边界

- build 11 增加 CPU 芯片和原生矢量 GPU 图标，按各自传感器着色；未知值为灰色。
  CPU/液温阈值未变；GPU 70°C/85°C 仅作显示参考，没有新增 GPU 告警或控制。
  通过 52 个测试、release/签名检查和浅色/深色渲染检查；用户确认了菜单栏图标
  和颜色。用户原有的 CPU+GPU 偏好和设置被保留；GPU 历史继续，冷排服务正常。
- build 10 增加 CPU / GPU / CPU+GPU 菜单栏温度选择，旧配置默认 CPU。
  通过 50 个 Swift 测试、release/签名检查和一次在 app 内对三个选项的 CUA 切换；
  用户确认 CPU+GPU 并保存为 `cpuAndGPU`。GPU 数据缺失或过期时显示 `--`，
  不回退到 CPU；CPU/液温告警规则未变。
- build 9 增加原生 IORegistry GPU 监控：温度、风扇 RPM 集合、驱动报告的百分比、
  功耗、温度历史和只读 `--gpu-status`。有效 0 RPM 与缺失数据已区分；app 不声称
  三颗物理风扇可分别测量，也不把驱动百分比称为 PWM 占空比。GPU 自身控制仍是
  独立研究项。通过 47 个 Swift 测试、release 构建、签名/清单检查和三次原生 CLI
  与独立 ioreg 的对比；观察到有效 0 RPM 并自然恢复到约 1045 RPM。该构建已安装，
  服务签名已更新；CUA 确认了 GPU 温度/RPM/百分比、仅监控标签和 CPU/GPU 历史图。
  冷排服务正常；未重复物理调速或重启检查。
- 更早的修复：辅助进程 request-ID 异常、多设备发现和可选设备 UI 路径已修复。
  更早的 build 6 软件验收记录了 30 个 Swift 和 34 个 Python 测试；build 7 的
  冷排风扇控制面板单独验收。
- Smart Fan 1/2 的提速与恢复已单独测量；FAN3 问题已在上文解决。
- CPU_FAN 实测 100% 约 2200 RPM、30% 约 920 RPM，随后恢复主板自动控制；
  用户听到底噪变化，但仍存在其他噪声源。请求 0% 仍产生约 550 RPM；这是实测
  硬件下限，不是需要修复的软件 bug。
- NZXT 灯带、冷头 ARGB 和基础 LD 数显已目视确认，无需重做。
- LD 设备只暴露数值字段。任意图片/GIF、AURA/NZXT 动画相位同步和 Developer ID
  公证不在已确认范围内，不会自动加入 TODO。

## 构建历史（原 TODO 开头部分）

- build 7：冷排风扇主面板。
- build 8：可选的持久 CPU 风扇服务。
- build 9：GPU 温度和风扇监控。
- build 10：可选的 CPU/GPU 菜单栏显示。
- build 11：图标和独立温度颜色。
- 0.3.0 build 12：DMG 安装、首次运行设置、Claude 暖色 UI。
- build 26–31：合并设置页、重建灯光自动应用和双栏颜色面板、所有灯光颜色控制、
  分组通道规则、风扇服务签名自检和授权门控。
