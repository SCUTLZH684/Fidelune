# Fidelune Phase 3 + Phase 4 功能覆盖、反向验收与测试报告（iOS V1.0 Beta）

- **开发分支**：`P3-P4`（基线 `origin/P2-T4` @ `e15810cf1e48c1a3e7420455c26b16052001754f`）
- **正式工程提交**：`19a6540`（`app/` 全部正式源码、原生桥接与测试）
- **视觉基准**：杉菜水姬艺术版 V3.2（`design/P2-T3/C2-Sugina-V3.2/`，严格冻结；`app/assets/art/` 中 6 张原 AVIF 扩展名 `.png` 资源已无损转码为真 RGBA PNG 以兼容跨平台 Flutter 解码，`design/` 留档未改动）
- **云端 CI 实证**：GitHub Actions Run [`51079203603`](https://github.com/SCUTLZH684/Fidelune/actions/runs/51079203603)（**PASSED**，0 错误）
  - **Linux Job（`ubuntu-latest` · 1m 44s）**：`flutter pub get`（零 `sqlite3_flutter_libs` 断言通过）、`flutter analyze --no-pub`（0 问题）、`flutter test --no-pub`（**97/97 通过**）、`fidelune_output.c` + `test_output.c` C11 `-Wall -Wextra -Werror` 渲染保护门单元测试通过。
  - **macOS iOS Job（`macos-15` · Xcode 26.3 · Flutter 3.44.0 · 11m 47s）**：4 套原生 XCFramework（`Mpv.xcframework`、`Flac.xcframework`、`TagLib.xcframework`、`Uchardet.xcframework`）双架构符号及许可证核验通过、iOS Simulator `RunnerTests` XCTest 通过、未签名 Release Beta IPA 归档及元数据校验通过。
  - **已产出云端可安装产物**：
    - `fidelune-beta-unsigned-ipa-6`（**23.4 MB**，`sha256:a1c830d320cdc090dd77702a678a89dd9851cfe000cb1610689fae60b17a78d8`）
    - `fidelune-beta-dsyms-6`（**38.7 MB**，`sha256:37907c9d9d186e4fa1cfd31bcbfd067bf3541566d223d06b91589d4bf8793790`）

> **诚实口径声明**：本文严格区分「已实现并自动化验证通过」「已通过云端 iOS 编译/模拟器 XCTest 验证」与「待发起人真实 iPhone + 物理外设验收」。当前环境无物理 iPhone、USB DAC 与真实蓝牙/来电环境，**不宣称 G3 真机验收或 Phase 5 G4 已通过**。

---

## 一、Phase 3 与 Phase 4 任务完成矩阵（对照 `PROJECT_PLAN.md`）

| 任务编号 | 任务名称 | 核心实现落点 | 验证状态 |
| --- | --- | --- | --- |
| `P3-T1` | 正式工程、杉菜水姬 V3.2 令牌、Pigeon 与 CI | `app/pubspec.yaml`、`app/lib/app/theme/sugina_{tokens,icons,surfaces}.dart`、`app/pigeons/fidelune_api.dart`、`app/ios/`、`.github/workflows/fidelune-ios-ci.yml`、`codemagic.yaml` | **自动化 + 云端 iOS 构建通过**（0 `sqlite3_flutter_libs`，0 `flutter analyze` 问题，4 套原生 XCFramework 编链通过） |
| `P3-T2` | 本地获取、只读元数据解析、Drift Schema v1 与增量扫描 | `app/lib/data/db/`、`app/lib/domain/{identity,cue,lyrics,log_parser,scanner,cache}/`、`app/ios/Runner/{FileAccess,MetadataBridge}/`、`app/lib/platform/{pigeon_gateways,ffi_metadata_probe}.dart` | **自动化 + iOS 模拟器 XCTest 通过**（Schema v1 28 表 + 视图 + FTS5 trigram + 触发器 + `VACUUM INTO` + Stage A/A.5/B/C 19 项单测 + Swift 沙盒/哈希 XCTest）；真实大曲库与 APFS 跨重启待真机 |
| `P3-T3` | 高保真播放引擎与上下文状态机 | `app/tools/mpv/*`、`app/ios/Runner/Audio/*`、`app/lib/domain/playback/{playback_controller,playback_models}.dart` | **自动化 + C 保护门 + Xcode 编链通过**（4 模式、冻结上下文、`loadSeq` 门控、幂等回执、500 条历史、06A A+C 禁播 20 项单测）；有线 USB DAC 逐采样率与来电中断待真机 |
| `P3-T4` | 四一级导航、资料库联动与双态播放器 | `app/lib/app/{fidelune_app,fidelune_shell,providers,routes}.dart`、`app/lib/features/{welcome,discover,sources,library,album,player}/` | **自动化 Widget E2E（`402×874` 浅/深色）通过**（15 秒欢迎页、4 独立栈、夜景悬浮小播放器、4 视图全屏抽屉、2/3/5 捏合封面墙）；真机安全区与 120 Hz 手感待真机 |
| `P3-T5` | 核心领域测试与内部 G3 检查点 | `app/test/domain/*`、`app/test/widget/fidelune_ui_e2e_test.dart` | **自动化阶段完成（97/97）**；G3 真机试听与冷启动/流畅度验收保留给真机 |
| `P4-T1` | 原生专辑纠错与跨重扫限期恢复闭环 | `app/lib/domain/library/correction_and_recovery_service.dart`、`app/lib/features/correction/{correction_recovery_page,duplicate_albums_page}.dart` | **自动化测试通过**（精确全内容去重、7/30/90/180 天立即重算、恢复原收藏与顺序、文件管理只恢复索引） |
| `P4-T2` | 自设专辑、多维分类、文件管理与无损 CUE | `app/lib/domain/{categories/category_service,file_ops/file_management_service}.dart`、`app/ios/Runner/{FlacBridge,FileAccess/CueTransformEngine.swift}`、`app/lib/features/{categories,file_management}/` | **自动化 + iOS 模拟器 WAV/libFLAC 拆合 XCTest 通过**（自设递归同步与重建冲突、三态批量分类、崩溃日志、BINARY 目录级联、审计 02 缺失清理保护、审计 03 整轨分享）；数百 MB 大整轨切后台待真机 |
| `P4-T3` | 自定义歌单、四宫格封面与批量调序撤销 | `app/lib/domain/playlists/playlist_service.dart`、`app/lib/features/playlist/{playlists_page,playlist_detail_page,play_history_page}.dart` | **自动化测试通过**（系统歌单保护、P12 A 四宫格、编辑态滑选与收束拖拽批调序 + 5 秒防冲突撤销、历史多选/清空与回执分界） |
| `P4-T4` | 搜索、筛选、排序、发现四区、歌词与附属信息 | `app/lib/domain/{search,discover,lyrics}/`、`app/lib/features/{search,discover,sources/local_music_page,info/read_only_info_pages}.dart` | **自动化测试通过**（FTS5 trigram + LIKE 转义回退、共享 20/设置 10 搜索历史、P10 A 四维同曲筛选、发现四区与去重隐藏、更多作品、歌词三级优先级与 4 字节 GB18030、只读曲目/专辑/抓轨 LOG 信息） |
| `P4-T5` | 设置三组七页、缓存清理与异常边界 | `app/lib/features/settings/{settings_page,settings_subpages}.dart`、`app/lib/domain/cache/artwork_cache_manager.dart` | **自动化 + Widget E2E 通过**（默认首页、恢复秒数、只读原生规格优先、恢复期限、256 MB–8 GB LRU 缓存与一键安全清理、深浅色模式、关于页与本地支持弹窗） |
| `P4-T6` | 组织成果便携本地备份与恢复（`.fidelune-backup.json` v1） | `app/lib/domain/backup/portable_backup_service.dart`、`app/lib/features/backup/backup_restore_page.dart` | **自动化测试通过**（规范 JSON、SHA-256 校验、防重、待核整张阻断、跨备份同源分轨占位复用、原子转正、冲突改名与失败回滚）；iOS 系统文档选择器交互待真机 |

---

## 二、全局红线与 G2 审计（01～10 + 06A A+C）反向核查结论

| 核查项 | 核查结果 | 证据 |
| --- | --- | --- |
| **全局红线**（纯客户端/无账号/无 EQ·PEQ·混响/无社交/无独立临时队列/原生元数据只读/不删改原音频/不播 DSD/无 `sqlite3_flutter_libs`） | **全部符合** | 静态扫描 0 违规项；CI 强制断言 `pubspec.lock` 无 `sqlite3_flutter_libs`；播放与音频页只读展示「原生规格优先」 |
| **审计 01**（原生固定单锚、自设按目录同步、取消与同根重建冲突） | **已实现并通过单测** | `playback_library_correction_test.dart`、`scanner_and_db_lifecycle_test.dart` |
| **审计 02**（局部移出歌单 vs 全局清理缺失索引及整张/快照/待核保护） | **已实现并通过单测** | `category_and_playlist_services_test.dart`、`file_ops_and_backup_test.dart` |
| **审计 03**（整轨原件按全文件轨数明示分享、先拆后独立操作、成组移动） | **已实现并通过单测** | `file_ops_and_backup_test.dart`、`context_menus.dart`、`file_management_page.dart` |
| **审计 04**（原生规格优先只读，无质量档位/软音量衰减，保留内部失配保护） | **已实现并通过 Widget E2E + C 门控单测** | `fidelune_ui_e2e_test.dart`、`settings_subpages.dart`、`MpvPlaybackBackend.swift`、`fidelune_output.c` |
| **审计 05**（增量扫描挤出旧身份、换位环、双副本歧义与消歧重试） | **已实现并通过单测** | `scanner_and_db_lifecycle_test.dart`（含同大小同时间戳替换样本） |
| **审计 06 & 06A (A+C)**（原生禁播预取 vs 在播、5 秒继续播放提示、资料库→更多冷启动继续入口） | **已实现并通过单测 + Widget E2E** | `playback_library_correction_test.dart`、`fidelune_ui_e2e_test.dart` |
| **审计 07**（v1 多轨分组、普通末帧 `null`、跨备份分片占位复用与整组原子转正） | **已实现并通过单测** | `file_ops_and_backup_test.dart`、`search_discover_lyrics_backup_edge_test.dart` |
| **审计 08**（短长混合词、LIKE 转义、分页、`querySeq`、完整搜索结果起播） | **已实现并通过单测** | `search_discover_lyrics_backup_edge_test.dart` |
| **审计 09**（三态批量分类差量提交、多歌单去重保序追加与漂移回滚） | **已实现并通过单测** | `category_and_playlist_services_test.dart`、`batch_selection_pages.dart` |
| **审计 10**（扫描指标采集、批事务与后台排空） | **指标与排空已实现**；1 万/5 万首真机压测与索引调优归属 Phase 5 | `scan_runs`、`AppLifecycleBridge.swift`、`FideluneDatabase.checkpointPassive` |

---

## 三、本地与云端自动化测试总览

| 测试套件 | 测试数 | 结果 | 运行环境 |
| --- | --- | --- | --- |
| `test/domain/domain_core_modules_test.dart` | 17 | **17/17 PASS** | Windows + Ubuntu CI |
| `test/domain/category_and_playlist_services_test.dart` | 10 | **10/10 PASS** | Windows + Ubuntu CI |
| `test/domain/file_ops_and_backup_test.dart` | 9 | **9/9 PASS** | Windows + Ubuntu CI |
| `test/domain/scanner_and_db_lifecycle_test.dart` | 19 | **19/19 PASS** | Windows + Ubuntu CI |
| `test/domain/playback_library_correction_test.dart` | 20 | **20/20 PASS** | Windows + Ubuntu CI |
| `test/domain/search_discover_lyrics_backup_edge_test.dart` | 18 | **18/18 PASS** | Windows + Ubuntu CI |
| `test/widget/fidelune_ui_e2e_test.dart` | 4 | **4/4 PASS** | Windows + Ubuntu CI |
| `tools/mpv/fidelune_output.c` + `test_output.c` | C11 suite | **PASS** | Windows gcc + Ubuntu cc |
| `ios/RunnerTests/RunnerTests.swift`（沙盒/路径/哈希/WAV+libFLAC CUE/ABI 锚点） | XCTest suite | **PASS** | macOS 15 / Xcode 26.3 iOS Simulator |
| **Flutter 合计** | **97** | **97/97 PASS（0 analyzer issues）** | 双平台一致通过 |

---

## 四、尚待真机实测与 Phase 5 保留项（严守诚实边界）

1. **G3 / Beta 真机验收（需发起人在实体 iPhone 上完成）**：详见 [IOS_BETA_INSTALL_AND_DEVICE_ACCEPTANCE_GUIDE.md](IOS_BETA_INSTALL_AND_DEVICE_ACCEPTANCE_GUIDE.md)，包括 Sideloadly 侧载覆盖安装、USB DAC 采样率阶梯实测与失配保护、蓝牙协商、真实来电/闹钟中断、APFS 跨重启、锁屏播放与大整轨 CUE 后台转换、杉菜水姬 V3.2 真机安全区与 120 Hz 流畅度实感。
2. **Phase 5 正式全面验收（保留给后续阶段）**：4 小时混合规格长播稳定性、1 万首标准库与 5 万首压力库真机性能剖析与索引校准、热/冷启动与帧时间分位采集、正式发布分发形态及第三方许可证合规清单复审、Tag `v1.0.0` 归档与 `docs/ROADMAP_POST_V1.md`。
