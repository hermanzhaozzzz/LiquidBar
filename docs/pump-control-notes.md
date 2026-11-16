# 水泵控制笔记 — ASUS TUF Gaming X570-PLUS 上的九州风神 LS520 WH

2026-11-16 在开发机实测。原始日志在本地
（`dist/validation/monitor_pump*.log`，已被 gitignore）。

## 说明

### 设备与接口

- 九州风神 LS520 WH（冰堡垒 240）水泵：**3-pin**，12 VDC，0.47 A / 5.64 W，额定
  **3100 RPM ±10%**，官方噪声 19 dB(A)。三针没有 PWM 输入；泵内部控制器会在
  一定电压范围内维持额定转速。
- 冷排风扇：2 × 120 mm，**4-pin PWM**，500–2250 RPM。
- ASUS TUF Gaming X570-PLUS 手册 1-14 页：

| 接口 | 最大电流 | 最大功率 | 默认速度 | 备注 |
|---|---:|---:|---|---|
| CPU_FAN | 1A | 12W | Q-Fan 控制 | 日文版联动控制 = A |
| CPU_OPT | 1A | 12W | Q-Fan 控制 | 与 CPU_FAN 同一联动组（A） |
| CHA_FAN1/2/3 | 1A | 12W | Q-Fan 控制 | 可独立 Q-Fan |
| AIO_PUMP | 1A | 12W | **全速** | 不参与联动 |

手册原文：把一体式水冷的泵接到 AIO_PUMP，冷排风扇接到 CPU_FAN。

### 实测结论

| 接法 / 设置 | 泵 RPM | 稳定性 | 说明 |
|---|---:|---|---|
| AIO_PUMP，PWM/全速 100% | 3325–3383 | 标准差约 14 | 额定全速，稳定 |
| AIO_PUMP，PWM + 曲线 80/90/100% | 3341（duty 读回 93%） | 稳定 | 曲线只改 PWM 信号，泵仍全速 |
| AIO_PUMP，DC + 80% | ~3341 | 稳定 | 80% 电压下泵仍维持额定转速 |
| CPU_OPT，CPU_FAN DC 70% | 3325–3375 | 标准差 12.8 | 已验证的安全下限 |
| CPU_OPT，CPU_FAN DC 60% | 3325–3375，偶发 1011/1610/3470 | 标准差 516.6 | 临界，偶发掉速 |
| CPU_OPT，CPU_FAN DC 50% | 254–2980 | 标准差 814.4 | 不安全，持续寻速 |
| CPU_OPT，CPU_FAN DC 40% | 233–3619 | 标准差 860 | 不安全，最低接近停转 |

关键点：

1. **泵是定速设计**。60–100% 电压下都维持约 3350 RPM；只有降到 50–60% 以下才
   失去调节、反复寻速。没有可用的稳定中间转速。
2. **CPU_OPT 不是独立通道**，它和 CPU_FAN 联动。CPU_FAN 为 DC 时泵跟随 CPU_FAN
   电压；CPU_FAN 为 PWM 时三针泵拿不到 PWM 信号，只能全速。
3. **AIO_PUMP 默认全速**，这是华硕的设计，也是厂商推荐接法。BIOS 的 80–100%
   曲线对该泵只改变占空比读数，不改变转速。
4. **LiquidBar 不控制泵**。持久风扇服务只核验并控制 CPU_FAN（索引 1）；泵转速是
   只读遥测（AIO_PUMP = 索引 5，CPU_OPT = 索引 6）。`motherboardMapping.pumpIndex`
   决定面板“水泵”行读哪一路。

### 推荐配置

- 水泵：接 **AIO_PUMP**，AIO_PUMP 设为 **全速 / 100%**（Control Mode 用 PWM 或
  Auto 均可；三针泵等效全速）。
- 冷排风扇：接 **CPU_FAN**，Control Mode 用 **PWM**（4-pin 风扇），在 LiquidBar
  里把“冷排风扇”设到 **35–40%**。
- 不要把 AIO_PUMP 设成 DC 低占空比，也不要用 50–60% 让泵“降速”；该区间会寻速。
- 若泵噪音不可接受：换支持 PWM 调速或更安静的 AIO/泵；或把泵接到空闲的 CHA_FAN
  试独立 DC 控制（预期仍是定速行为，需实测）。

### 相关证据

- Reddit r/ASUS `eq7yca`：帖子标题“TUF Gaming X570 Plus 的 BIOS 没有独立 CPU_OPT
  控制”——用户报告 BIOS 没有独立 CPU_OPT 控制；回复称 CPU_OPT 与 CPU_FAN 联动
  或始终 100%。
- Reddit r/ASUS `ektwpk`：CPU_OPT 不出现在 BIOS，用户推测使用 CPU_FAN 的值；
  AIO_PUMP 规则不同。
- ASUS TUF Gaming X570-PLUS 手册（E15235 / J15235，1-14 页和 Q-Fan 章节）。
- DeepCool LS520 产品页与 LS520 & LS720 手册：泵 3-pin、3100 RPM ±10%、0.47 A。

### 来源

- <https://www.deepcool.com/products/Cooling/cpuliquidcoolers/LS520-High-Performance-240mm-Liquid-CPU-Cooler-1851-1700-AM5/2024/15827.shtml>
- <https://www.deepcool.com/download/pdf/LS520&720.pdf>
- <https://www.asus.com/us/motherboards-components/motherboards/tuf-gaming/tuf-gaming-x570-plus/>
- <https://dlcdnets.asus.com/pub/ASUS/mb/SocketAM4/TUF_GAMING_X570-PLUS/E15235_TUF_GAMING_X570-PLUS_UM_WEB.pdf>
- <https://dlcdnets.asus.com/pub/ASUS/mb/SocketAM4/TUF_GAMING_X570-PLUS/J15235_TUF_GAMING_X570-PLUS_UM_WEB.pdf>
- <https://www.reddit.com/r/ASUS/comments/eq7yca/tuf_gaming_x570_plus_lack_of_cpu_opt_control_in/>
- <https://www.reddit.com/r/ASUS/comments/ektwpk/best_way_to_control_fans_on_a_x570_tuf_gaming_plus/>
