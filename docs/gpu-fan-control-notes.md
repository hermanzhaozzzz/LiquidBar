# 显卡风扇控制笔记 — macOS 上的 RX 5700 XT

2026-11-16 在开发机实测（Sapphire NITRO+ RX 5700 XT SE，Navi 10，
VBIOS `113-D1990101-X02`，ASUS TUF X570-PLUS Hackintosh）。

**状态（2026-11-16）：** 研究完成；用户决定暂不实施 PowerPlay 表注入。
后续如 GPU 风扇控制成为优先事项，再继续研究。

## 说明

### 本机只读检查

- 已加载 `AMDRadeonX6000` / `AMDRadeonX6000Framebuffer` / `AMDRadeonX6000HWServices`
  / `AMDRadeonServiceManager` / `AGPM` / `SMCRadeonSensors`。
- IORegistry 的 `PerformanceStatistics` 提供 `Fan Speed(RPM)` 和 `Fan Speed(%)`；
  当前空闲为 0（显卡 ZeroRPM）。
- IORegistry 只有驱动自己的 `PP_PhmSoftWTTable`，**没有** 注入的
  `PP_PhmSoftPowerPlayTable`。
- GPU 的 IOKit 用户客户端是 `AppleGraphicsDeviceControlClient` / `AGDPUserClient`，
  没有公开的风扇写方法；`AMDPPTestInterface` 也没有可用的用户客户端。
- 结论：SMC、AGPM、SMCRadeonSensors 都只是读取/功耗管理，不能实时写 GPU 风扇。

### 可行方案：`PP_PhmSoftPowerPlayTable`

macOS AMD 驱动会在启动时读取 GPU 的 Soft PowerPlay Table。把自定义表作为
OpenCore `DeviceProperties` 注入后，驱动按表中的 Fan 参数运行：最低转速、
目标温度、ZeroRPM、风扇曲线。表来自显卡自己的 VBIOS，注入在 config.plist 中，
**每次启动都生效**，不需要每次进 Windows。

Navi 卡已有现成实践：

- RX 5500 XT 指南：用 GPU-Z 保存 ROM → MorePowerTool 载入 ROM → 只改 **Fan**
  标签里的 **PWM Minimum** → Write SPPT → 导出注册表里的
  `PP_PhmSoftPowerPlayTable` → 注入 config.plist；作者明确建议“除了 Fan 里的
  最低转速，不要改别的”。
- RX 5700 XT：CMMChris 的 Excel 生成器可调 GPU/SoC/显存频率、电压、功耗/TDC、
  风扇目标温度、最低 RPM、ZeroRPM、显存 DPM；输出十六进制表。作者警告错误/过高
  数值可能损坏显卡。
- RX 6600 XT 指南也使用同一 `PP_PhmSoftPowerPlayTable` 注入路径，说明方法在
  Navi 上通用。

### 推荐操作顺序（安全优先）

1. **备份 EFI** 到 FAT32 U 盘；确认能从 U 盘启动。
2. **Windows**：
   - GPU-Z 保存本卡 VBIOS ROM。
   - MorePowerTool 载入 ROM；只改 **Fan** 标签的 **PWM Minimum**（例如先设
     30%），不要动频率/电压/功耗；需要完整曲线时再用 CMMChris 的 5700 XT
     生成器。
   - Write SPPT → 导出注册表 → 取出 `PP_PhmSoftPowerPlayTable` 十六进制值，
     去掉空格、逗号、斜杠、换行。
3. **macOS**：
   - Hackintool → PCIe → 选择显卡 → Copy Device Path，得到该卡的
     `PciRoot(...)` 路径（本机 ioreg 路径提示：
     `PCI0@0/AppleACPIPCI/GPP8@3,1/IOPP/X161@0/IOPP/pci-bridge@0/IOPP/GFX0@0`，
     但以 Hackintool 复制结果为准）。
   - OpenCore `config.plist` → `DeviceProperties` → `Add` → 该 PCI 路径 →
     新增 `PP_PhmSoftPowerPlayTable`，类型 **Data**，粘贴十六进制/转换后的数据。
   - 保存，重启。
4. **验证**：LiquidBar 的 GPU 风扇 RPM/百分比应出现非零；GPU 温度稳定；跑一次
   负载，确认无黑屏/重启；再决定是否降低最低转速或做完整曲线。
5. **回退**：删除该属性或恢复备份 EFI 即可，不需要刷 VBIOS。

### 限制与风险

- **非实时**：表在启动时由驱动读取；改曲线要改 config.plist 并重启，不能做成
  LiquidBar 里的滑条。实时写风扇需要内核驱动/SMU 反向工程，风险很高，不建议。
- **ZeroRPM**：设置非零 PWM Minimum 后，空闲时风扇会转起来，噪音可能增加；
  如果需要空闲停转，保留 ZeroRPM 并只调曲线。
- **不要直接使用网上的通用 5700 XT 超频表**（例如 `wuyexiong` 的
  `5700xt.txt`：2300MHz/1000MHz/+70% 功耗），它针对不同卡/BIOS，且非常激进。
  用本卡 ROM 在 MPT 里只改 Fan 字段。
- **错误表可能黑屏/过热/风扇停转**；务必保留 U 盘 EFI，先小幅修改并验证。
- macOS 驱动可能忽略部分字段；以实测 RPM/温度为准。
- 不刷 VBIOS；`PP_PhmSoftPowerPlayTable` 注入是可逆的。

### LiquidBar 能做什么

- 已有 GPU 温度、风扇 RPM/驱动百分比和历史，只读。
- 注入 PowerPlay 表后，GPU 风扇按新表运行，LiquidBar 仍只读显示，不做写入。
- 如果以后要做“实时滑条”，需要另行研究内核驱动/SMU 接口；目前不列为可实现项。

## 来源

- 5T33Z0 / OC-Little-Translated，AMD Radeon 性能调整（PowerPlay 表）：
  <https://github.com/5T33Z0/OC-Little-Translated/blob/main/Content/11_Graphics/AMD/GPU/AMD_Radeon_Tweaks/README.md>
- CMMChris，RX 5700 XT PowerPlay 表生成器：
  <https://www.insanelymac.com/forum/topic/340909-tool-amd-radeon-rx-5700-xt-powerplay-table-generator/>
- 0x676e67，RX 5500 XT 的 PP_PhmSoftPowerPlayTable 参数生成方式
  （GPU-Z + MPT + PWM Minimum）：
  <https://github.com/0x676e67/MSI-MEG-Z490I-Unify-Hackintosh-EFI/blob/main/resources/5500XT/README.md>
- perez987，macOS 下使用 SoftPowerPlayTable 的 RX 6600 XT：
  <https://github.com/perez987/RX6600XT-on-macOS-with-softPowerPlayTable>
- wuyexiong，5700 XT 超频 PP 表（仅作格式参考，**不要直接使用**）：
  <https://github.com/wuyexiong/asus-z390i-hackintosh-opencore/blob/master/patches/5700xt.txt>
- 2026-11-16 本机只读 IORegistry/kext 检查。
