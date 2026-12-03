# Fidelune P1-T3 验证工程

基于 Flutter 3.44.0 + iOS 原生 Swift（系统 `libsqlite3`、Foundation/ImageIO/CoreAudio）与 Xiph 官方 `libFLAC 1.5.0`（BSD-3-Clause）静态 XCFramework 构建的 `P1-T3` 最小验证原型。

用于核验 `Documents/Music/` 唯一根目录暴露与 iCloud 备份排除、四维身份两阶段增量扫描、四类文件操作严格边界、歌单/收藏相对路径独立导出、CUE 整轨无损拆分与重新合并（WAV / FLAC / ALAC）、锁屏连续跨曲读取、500 微型文件批量压测与中断恢复，以及覆盖安装 / Offload / Delete / 临时独立 Bundle ID 生命周期。

完整方案见 [P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md](../../docs/verification/P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md)。

## 目录结构

- `ios/Runner/FlacBridge/`：基于 Xiph `libFLAC 1.5.0` 的 C11 流式探测、解码、单遍拆分与合并桥接（常量内存，零重采样）。
- `ios/Runner/FileAccess/`：
  - `SandboxLayoutManager.swift`：四目录隔离落位、`isExcludedFromBackup = true`、`FileProtectionType` 核验、双口径空间快照与一键清缓存。
  - `LibraryStore.swift`：iOS 系统 `libsqlite3`（WAL 模式 + 批事务），落地四维身份表、同名不同专辑隔离、多维分类按专辑聚合查询、四类文件操作边界与 `Music/` 相对路径导出/恢复。
  - `AudioMetadataProbe.swift` & `ArtworkCacheProbe.swift`：只读格式探针与按 `artwork_sha256` 去重的 ImageIO 缩略图缓存。
  - `IncrementalScanner.swift`：Stage A 属性快照 Diff（0 文件打开）→ Stage B 按需解析、歧义升级校验与 5 项原子计数器。
  - `CueParser.swift` & `CueTransformEngine.swift`：多编码 CUE 解析（UTF-8 / UTF-16 / GB18030 / Shift-JIS）、单曲操作前置拦截、空间预检、独立 PCM SHA-256 逐样本校验、互斥删旧与失败回滚。
  - `LockScreenAndMonitorProbe.swift`：`FT-06` 锁屏连续跨曲读取与 `FT-07` `NSFilePresenter` / `DispatchSource` 监听实验。
  - `DiagnosticsReporter.swift`：结构化 JSONL 日志、脱敏验收报告导出（`<CONTAINER>` 替换）与可选合成测试素材灌入器。
- `ios/RunnerTests/RunnerTests.swift`：iOS Simulator 全自动 XCTest 套件（覆盖 `FT-01`～`FT-08` 核心逻辑）。
- `lib/main.dart` & `test/p1_t3_ui_test.dart`：顶部实时空间/计数器摘要条、按 `FT-01`～`FT-10` 编排的引导式验收面板与删除原文件二次确认防线测试。
- `tools/build_libflac_ios.sh`：固定 SHA-256 下载并交叉编译 `libFLAC 1.5.0` 为 `ios-arm64` + `ios-arm64-simulator` `Flac.xcframework`。
- `tools/generate_fixtures.py` & `tools/test_fixtures.py`：确定性免版权测试素材包 `fixtures-p1t3/` 生成器与单元测试。

## 云端构建与制品

工作流：`.github/workflows/p1-t3-ios.yml`（`macos-15` + Xcode 26.3 + Flutter 3.44.0）。

一次运行依次执行：
1. Python 素材生成单元测试与完整 `fixtures-p1t3` 打包；
2. `flutter pub get --enforce-lockfile`、`flutter analyze` 与 Flutter Widget 测试；
3. 校验 SHA-256 并构建/复用 `libFLAC 1.5.0` `Flac.xcframework`；
4. iOS Simulator 运行完整 `RunnerTests`（`FT-01`～`FT-08`）；
5. 归档并校验未签名 Release `Build 1` 与 `Build 2`（同一 Bundle ID `io.github.scutlzh684.fideluneP1t3`）及匹配 dSYM。

## iPhone 17 真机操作指引（`FT-01`～`FT-10`）

> **安全红线**：全程保留手机上已有的 **Build 20** 及桌面 `Fidelune-libmpv-Build20.ipa`，仅操作 `Fidelune P1-T3` 测试包与可丢弃测试素材。

1. **安装 Build 1**：使用 Windows 桌面上的 `Fidelune-P1T3-Build1-unsigned.ipa`，通过 Sideloadly（沿用同一免费 Apple ID + USB）安装到 iPhone 17。
2. **FT-01（文件 App 暴露与双向导入/导出）**：
   - 打开 `Fidelune P1-T3`，在 `FT-01` 卡片点击「FT-01 预检与记录基线哈希」，确认 `musicExcludedFromBackup == true` 且无内部数据库暴露。
   - 打开 iOS「文件」App →「我的 iPhone → Fidelune P1-T3 → Music」，拷入 `fixtures-p1t3/music_batch/`（或点击 App 内「灌入内置合成素材包」）；执行首次全量扫描并校验全部源文件 SHA-256 未改写。
   - 在「文件」App 将 `Music/` 中任一子目录拷出至「我的 iPhone → P1T3-ExportCheck」，核验完整导出无障碍。
3. **FT-02～FT-05（增量扫描、四类操作、相对路径导出、CUE 拆分/合并）**：按面板顺序逐卡片操作并观察 JSON 结果卡片与顶部 5 项计数器；在 `FT-03` 实测「文件」App 外部移动文件后的重绑行为，在 `FT-04` 将 `playlists_export.json` 导出到「我的 iPhone → P1T3-ExportCheck」。
4. **FT-06（锁屏连续读取）**：确保 iPhone 已设锁屏密码；先点击「检查文件保护等级（预检）」，再点击「开始 2×20s 锁屏连续读取测试」后**立即锁屏等待 45 秒**，解锁回 App 点击「读取锁屏遥测结果」，核验 `sqliteQueryDuringLockOk == true` 与 `track2OpenedOk == true`。
5. **FT-07（监听对照与 500 文件压测）**：先做「文件」App 后台增删改名对照，再运行 500 文件 30% 中断 + 续扫 + 无变化重扫（并在播音时复扫确认无卡顿）。
6. **FT-08（空间占用与清缓存）**：运行 5 轮连续无变化重扫回归，对照「设置 → 通用 → iPhone 储存空间 → Fidelune P1-T3」截图记录，再执行一键清缓存并核验音频与索引 100% 完好。
7. **导出报告**：点击右上角分享按钮导出 `p1-t3-acceptance-report.md`、`p1-t3-acceptance-report.json` 与 `p1-t3-diagnostics.jsonl`。
8. **FT-09（覆盖安装与 Offload）**：保留 `Build 1`，用同一免费 Apple ID 通过 Sideloadly 覆盖安装桌面上的 `Fidelune-P1T3-Build2-unsigned.ipa`，打开后不重扫直接点击 `FT-09` 完整性核对；随后前往「设置 → 通用 → iPhone 储存空间 → Fidelune P1-T3」记录是否提供「卸载 App（Offload）」按钮（若侧载无入口请截图如实记录）。
9. **FT-10（独立 Bundle ID 隔离与 Delete App）**：
   - 用同一免费 Apple ID 在 Sideloadly 将 Bundle ID 临时改为 `io.github.scutlzh684.fideluneP1t3Iso` 安装临时隔离包，确认空库互不干扰后立即删除隔离包；
   - 确认容器外 `P1T3-ExportCheck` 导出文件完好后，长按删除 `Fidelune P1-T3`，核验容器清空而外部导出完好；重装 `Build 2` 导入恢复完成闭环。
