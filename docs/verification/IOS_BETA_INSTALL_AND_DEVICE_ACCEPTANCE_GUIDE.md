# Fidelune V1.0 Beta · iPhone 真机安装与验收指南

本文档面向发起人及真机测试者，说明如何将 Phase 3 + Phase 4 交付的 **Fidelune V1.0 Beta（`io.github.scutlzh684.fidelune`）** 安装至 iPhone，并按 `QUALITY_BENCHMARKS.md` 与 `V1_SCOPE_MATRIX.md` 完成必须在真实 iPhone 与物理音频外设上执行的验收项。

---

## 一、获取最新未签名 Beta IPA

1. 打开 GitHub 仓库 `SCUTLZH684/Fidelune` → **Actions** → **Fidelune iOS CI & Beta IPA**（分支 `P3-P4`）。
2. 选择最新一次绿色通过的构建记录，在底部 **Artifacts** 下载：
   - `fidelune-beta-unsigned-ipa-<run_number>`：内含 `Fidelune-V1.0-Beta-unsigned.ipa`、`build-info.txt`、`xctest-results.log`
   - `fidelune-beta-dsyms-<run_number>`：匹配 UUID 的 `Fidelune-V1.0-Beta-dsyms.zip`（供崩溃符号化诊断）

---

## 二、Windows + USB 侧载安装（延续 G1 已验证路线）

沿用 P1-T1 已验证的免费个人 Apple ID + Sideloadly 路径：

1. 将测试 iPhone（已开启「设置 → 隐私与安全性 → 开发者模式」并信任本机）通过 USB 数据线连接至 Windows 主机。
2. 打开 **Sideloadly**：
   - 将 `Fidelune-V1.0-Beta-unsigned.ipa` 拖入 IPA 栏。
   - 填写个人 Apple ID（如已有旧 Beta 需保留数据，请保持同一 Apple ID 与同包名覆盖安装）。
   - 确认未勾选改包名或注入多余插件；点击 **Start** 完成签名与安装。
3. 首次使用该 Apple ID 签名后，在 iPhone 上进入「设置 → 通用 → VPN 与设备管理」信任开发者证书。
4. 注意免费签名描述文件有效期为 7 天；到期前使用同一 Apple ID 覆盖重签可保留 `Documents/Music/` 原件与私有数据库（参见 P1-T1 / P1-T3 实测结论）。

### 真机日志与崩溃回收

如真机运行遇到音频、路由或崩溃异常，可通过已验证的 `pymobiledevice3` 收集现场：

```powershell
# 实时查看 Fidelune 日志
pymobiledevice3 syslog live --match Fidelune

# 拉取应用崩溃日志（配合对应 build 的 dSYMs.zip 定位符号）
pymobiledevice3 crash pull ./crash-logs
```

---

## 三、导入测试本地音乐

1. 首次启动 Fidelune 会展示 **15 秒强制容器数据风险说明**（区分「删除 App」与「卸载 App」及原件/备份分别导出方法），倒计时结束后点击「进入 Fidelune」默认进入「音源」页。
2. 打开 iPhone 系统 **「文件」App → 我的 iPhone → Fidelune → Music**（应用已自动排除 `Documents/Music/` 的整机 iCloud 备份）。
3. 拷入准备好的无损/有损测试专辑（建议覆盖 16-bit/44.1 kHz、24-bit/48·88.2·96·176.4·192 kHz FLAC/WAV/ALAC、分碟 `CD 1`/`CD 2`、整轨 `.cue` + `.flac`/`.wav`、内嵌/外置 `.lrc`/`.txt`（含 UTF-8 / GB18030 / Shift_JIS）、EAC/XLD `.log` 及损坏样本）。
4. 返回 Fidelune 进入「音源 → 本地」，观察非阻塞增量扫描及完成摘要。

---

## 四、待真机人工验收清单（G3 与 Beta 核心项）

> 以下条目无法由 Windows 桌面测试或 iOS 模拟器替代，**不得由自动化测试推演为真机通过**，需在真实 iPhone 与外接 DAC / 蓝牙 / 扬声器上逐项实测记录。

### 1. 高保真音频输出与系统控制（G1 / QUALITY_BENCHMARKS §§1–3）
- [ ] **有线 USB DAC（如 DX5 II）规格阶梯**：依次播放 44.1 / 48 / 88.2 / 96 / 176.4 / 192 kHz 16/24-bit FLAC/WAV/ALAC，核对 DAC 面板实显采样率与音源一致，无应用主动重采样、无切歌爆音。
- [ ] **兼容规格无缝衔接**：同采样率/同位深/同声道连续音轨自动无缝过渡，零额外静音间隙。
- [ ] **跨规格切换与失配保护**：44.1 → 96 → 192 → 48 kHz 跨规格切换无爆音；若外设/系统异常锁频（如 USB 锁 48 kHz），确认失配保护触发并静音暂停、不静默降质。
- [ ] **输出设备选择与只读策略**：「设置 → 播放与音频」仅展示只读「原生规格优先」（无音质档位、无 EQ、无软音量衰减）；完整播放页「输出设备」正确调用 iOS 原生 `AVRoutePickerView`，不展示输出链路诊断。
- [ ] **后台、锁屏、热插拔与中断**：锁屏/控制中心播控与封面同步；耳机/DAC 拔出立即暂停防外放；真实来电/闹钟中断后仅在中断前处于播放态且系统允许时续播，主动暂停后绝不误续播。
- [ ] **重启恢复与强杀检查点**：默认重开停在曲首且保持暂停；开启「从上次播放秒数恢复」后重开定位准确且保持暂停。

### 2. 杉菜水姬 V3.2 视觉与 iPhone 单手交互（VISUAL_DESIGN_SYSTEM / UX_INTERACTION_SPEC）
- [ ] **深浅色模式与真机安全区**：在「设置 → 外观与交互」切换「跟随系统 / 浅色 / 深色」，核对 4 个一级页页眉水彩插画淡出、刘海/灵动岛与底部 Home Indicator 安全区避让、120 Hz 列表滑动流畅度。
- [ ] **双态播放器手势**：上滑/点击夜景迷你播放器跟手展开全屏抽屉、下滑收回；横划迷你播放器不切歌；菱形进度滑块拖动跟手；歌词同步高亮及手动滚动 5 秒自动恢复跟随。
- [ ] **2 / 3 / 5 列双指捏合封面墙**：在「资料库」与「音源 → 本地 → 专辑」各自双指捏合切换 2/3/5 列，冷启动后各自记忆偏好。
- [ ] **歌单编辑态滑选与收束拖拽批调序**：进入歌单编辑模式，连续滑选多行、长按收束整组拖动插入并验证 5 秒撤销。

### 3. 本地文件、CUE 拆合与便携备份真机验证（DATA_AND_MODULE_DESIGN §§4, 8）
- [ ] **APFS 跨重启与锁屏读取**：切回后台锁屏播放及重启手机后无异常；原音频文件与标签全程未被改写。
- [ ] **原生移除 06A (A+C) 与限期恢复**：播放中移除当前曲原生专辑 → 迷你播放器隐藏 + 5 秒「继续播放」提示 + 「资料库 → 更多 → 继续上次播放范围」（冷启动后同样可用）。
- [ ] **无损 CUE 拆合（WAV / libFLAC / ALAC）**：在文件管理中对整轨执行 1→N 拆分与 N→1 合并，确认逐样值校验通过、原 `track_id` 收藏/歌单关系保留且切后台不损坏原件。
- [ ] **便携备份导出与恢复**：通过 iOS 系统文件选择器导出 `.fidelune-backup.json`，验证预检、重名冲突改名、防重恢复与原子提交。
