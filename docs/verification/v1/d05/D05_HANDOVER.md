# D05 V3.2 样板与共用组件 · 交接记录

**状态　待复核（开发自检与双主题对照已交付，待负责人视觉签收；真机安全区/字体回退待 K1）**　·　基线 `93aca1e`（V1-Implementation）→ 代码交付 `aed1b5b`（CI 规避补丁 `54e323d`/`538c2a9`）　·　下一项 D06

本卡只交付 V3.2 设计系统底座与共用组件，并用仅存在于测试/证据代码中的测试场景拼出「音源」与「带迷你栏的资料库」两屏用于双主题对照。真实页面、真实曲库、空库引导、搜索与设置内容分别由 D06、D21、D23、D27、D33、D35 等卡接入；`app/lib/ui/` 中不含演示数据或假播放逻辑。

## 交付入口与可复用接口

| 范围 | 入口 | 说明 |
| --- | --- | --- |
| 资源对应表 | `app/lib/ui/fidelune_assets.dart`、`app/assets/art/` | 18 项冻结资源：15 项栅格资源与 `design/P2-T3/C2-Sugina-V3.2/art/` 逐字节一致；3 项 SVG（`luna.svg` 120×120、`sprig.svg` 168×34、`paper.svg` 180×180）经 headless Chrome 3× 栅格化为 `luna.png` 360×360、`sprig.png` 504×102、`paper.png` 540×540，保留透明通道与原始比例。表内记录来源、逻辑尺寸、来源类型与消费者卡号。 |
| 浅深令牌与主题 | `app/lib/ui/fidelune_tokens.dart`、`fidelune_theme.dart` | 19 项浅深颜色（V §3 表）、圆角、动效时长/曲线、`--book` / `--roman` / 系统正文回退栈、CSS 角度渐变换算、`FideluneMetrics`（短屏 ≤700 时留白 16、标题 25、根页眉 55）。`FideluneTheme.light()/dark()` 写入 `ThemeExtension`，`FideluneApp` 使用 `ThemeMode.system`。 |
| 图标 | `app/lib/ui/fidelune_icons.dart` | 42 个原型 glyph 路径（含 `discover` 534×400 viewBox 与 1.35 倍宽、实心集），运行时解析 M/L/H/V/C/S/Q/T/A/Z；非实心统一 1.55 线宽、圆头圆角，`IgnorePointer` 不接收触控。 |
| 纸纹渐变与场景 | `app/lib/ui/fidelune_backdrop.dart`、`fidelune_painting.dart`、`fidelune_panel.dart` | `--mist` / `--cardstock` / `--night` / `--rule` 渐变；纸纹 180 逻辑像素平铺；页底 `path.png` / `feathers.jpg` 遮罩混合；页眉 `bluebird` / `sakura` / `dusk` / `night-sakura` 插画按 402 宽 cqw 几何定位与透明遮罩；面板支持纸色玻璃、内嵌环、内阴影。装饰层均忽略触控。 |
| 页眉与页面骨架 | `app/lib/ui/fidelune_header.dart`、`fidelune_page.dart` | 根页眉 66/55 高、标题 30/25、字距 .11em、根分隔线 4% 缩进；子页眉 52 高、返回 24、标题 18/620/1.36 居中、分隔线 12% 缩进；`FidelunePage` 负责安全区、页眉、滚动区底部避让（底栏 + 14）与底栏定位。 |
| 按钮与星标 | `app/lib/ui/fidelune_buttons.dart` | 按压 0.62 / 禁用 0.4、无 Material 水波纹；图标按钮 44×44；主按钮 49 高/圆角 8/夜景底与金线内环；次按钮、链接按钮、标签（视觉 36、触控 44、选中墨色）；星标按钮收藏变色与 290ms 脉冲，减少动态效果时跳过动画。 |
| 行与分组 | `app/lib/ui/fidelune_rows.dart` | 行最小高 54、副标题 14/1.45、金色箭头 16 透明度 .73、行顶分隔线、危险色；分组圆角 10、纸色卡、渐变分隔线、横向内边距 15；`FideluneTileIcon`（圆角 6/圆形/浅染底）。 |
| 锚定菜单 | `app/lib/ui/fidelune_menu.dart` | `showFideluneMenu` / `dismissFideluneMenu`：Overlay + 轻遮罩；宽 min(280, 83%)、最大高 76%、圆角 13、纸色玻璃 + thread 描边 + 阴影；快捷行 51 高（50 + 1px thread 线、flex 1/1.4/1、图标 22/19）；条目 46 高（图标左、文字右、危险/收藏色、条目间 1px 线）；定位公式与原型 `menu()` 一致（左钳 12、顶钳 52、底部留 25、上方空间不足翻到锚点上方）。 |
| 居中确认与输入 | `app/lib/ui/fidelune_dialog.dart` | `showFideluneAskDialog`（可选输入框、去空白、空值「请输入名称」、校验器提示、回车提交）与 `showFideluneConfirmDialog`（布尔）；宽 82%、圆角 13、cardstock + 纸纹 + 4px 玻璃环 + 1px 线环 + thread 外描边；标题 17/620/1.36 墨色；按钮 44 高、确认色 tone/danger；遮罩 `#0d1b2b55`。 |
| 轻提示 | `app/lib/ui/fidelune_toast.dart` | `FideluneToast.show/dismiss`：同屏单条、新替旧；夜景底 + 纸雪图 + `#c7ac79` 描边、圆角 9；普通 2300ms、带操作 5200ms；位置底栏（含迷你栏 109）+ 12；操作按钮 44×44 触控，整体高 52 与原型一致。 |
| 底栏、导航、迷你栏 | `app/lib/ui/fidelune_dock.dart` | `FideluneDock` 渐变透明→bg 66% 且不截触控；导航 52 高/圆角 14/纸色玻璃、选中径向浅染 + 金色菱形与 32×2 金线；迷你栏 52 高/圆角 13/夜景底 + 羽毛 screen 遮罩、封面 37 圆角 4、标题 14/600、艺术家 12、星标 20 收藏色 `#f2ce8f`、播放键 20 `#fff1d1`、无下一首；星标/播放与打开播放页命中区独立。 |
| 音源卡与专辑卡 | `app/lib/ui/fidelune_source_card.dart`、`fidelune_album_card.dart` | 本地音乐主卡 148 高（夜景 + 折纸椭圆遮罩、56 圆形图标底、白字与箭头）；未开放卡 110 高（纸纹 + 内阴影 + 1px 线、不接收点击、`Semantics(enabled:false)`）；专辑卡方形封面圆角 5、标题 15/550→600、艺术家 13/1.32。 |
| 测试场景与证据采集 | `app/test/ui/support/fidelune_scenes.dart`、`app/tools/capture/design_capture_test.dart` | 仅测试/证据代码：音源屏（三卡 + 迷你栏 + 导航选中音源）与资料库屏（分类/歌单行 + 专辑标题花枝 + 4 张样本专辑 + 迷你栏 + 导航选中资料库）；样本封面为复刻原型 `.art.cN` 的测试夹具，不代表正式封面渲染。`design_capture_test.dart` 为本地手动采集入口（不进入默认 `flutter test`）。 |
| 单测 | `app/test/ui/fidelune_tokens_test.dart`(6)、`fidelune_assets_test.dart`(3)、`fidelune_icons_test.dart`(4)、`fidelune_components_test.dart`(20)、`fidelune_scenes_test.dart`(9) | 新增 42 项；合计 64 项。覆盖令牌、资源一致性/比例/透明通道、42 图标解析与 1.55 线宽、页眉/按钮/行/菜单/弹窗/轻提示/底栏几何与交互、场景几何对照原型、短屏、深色、跟随系统、减少动态效果、装饰不截触摸。 |

## 视觉对照证据（同条件原型图 / 正式渲染图 / 差异）

采集条件：

- 逻辑视口 402×874（短屏另采 402×650），模拟安全区顶部 48、底部 24，DPR 2（输出 804×1748 / 804×1300）。
- 浅色与深色分别采集；内容为正常样本（非 `#empty`）；滚动位置顶部；导航选中「音源」或「资料库」；迷你栏 `starred=true`、`playing=false`。
- 原型：`design/P2-T3/C2-Sugina-V3.2/index.html` 在隔离 Chrome 用户目录中打开，跳过扉页后 `render('initial')`，桌面预览模式（视口 600×1000，`#phone` 402×874 居中）裁 `#phone`；菜单/弹窗/轻提示在资料库页上调用原型自身的 `trackMenu`（锚点取手机相对坐标 `{right:350, top:400, height:40}`）、`libraryMenu`、`ask(...,'')`、`danger(...)`、`toast(...)` 触发。
- 正式渲染：`app/tools/capture/design_capture_test.dart` 在 `flutter test` 软件光栅化下渲染 `FideluneTestShell` + 测试场景/组件，经 `RenderRepaintBoundary.toImage(pixelRatio: 2)` 输出；本地加载 Windows 系统字体以模拟 CSS 回退栈：Georgia、Noto Serif SC VF（同时注册为 Songti SC 以规避 flutter_tester 未加载回退族导致个别字形回退异常）、Times New Roman（注册为 Garamond）、Microsoft YaHei（注册为 PingFang SC）。
- 差异图：逐像素 `|原型 − 实现| × 3` 放大显示；对照图每张为 `[原型 | 实现 | 差异]` 三联（1× 逻辑尺寸）。

对照表（`compare/<名称>.jpg`）：

| 场景 | 文件 | 平均通道差（0–255） | 结论 |
| --- | --- | --- | --- |
| 音源浅色 | `compare/source-light.jpg` | 9.52 | 页眉、三卡、迷你栏、导航位置与尺寸一致；差异集中在状态栏/底部指示条与文字光栅 |
| 音源深色 | `compare/source-dark.jpg` | 6.36 | 夜景底、蓝鸟→暮色场景、禁用卡纸纹与内阴影一致 |
| 资料库浅色 | `compare/library-light.jpg` | 10.25 | 两行入口、专辑标题花枝、2 列网格、迷你栏一致 |
| 资料库深色 | `compare/library-dark.jpg` | 6.82 | 夜樱场景、深色令牌、金线与选中态一致 |
| 音源短屏 402×650 | `compare/source-short-light.jpg` | 16.72 | 标题 25、留白 16、卡片 112/276/402 与底栏 517/574 一致 |
| 资料库短屏 402×650 | `compare/library-short-light.jpg` | 12.11 | 行、标题、网格与迷你栏位置一致 |
| 曲目菜单（快捷行 + 4 项）浅/深 | `compare/menu-light.jpg`、`compare/menu-dark.jpg` | 9.44 / 6.20 | 菜单 280×249 @(76,443)、快捷行 51、条目 46 与图标/文字左右布局一致 |
| 资料库更多菜单 浅/深 | `compare/library-more-menu-light.jpg`、`compare/library-more-menu-dark.jpg` | 9.43 / 6.10 | 锚定到页眉更多按钮，单条目 46 高与遮罩一致 |
| 新建歌单输入弹窗 浅/深 | `compare/dialog-input-light.jpg`、`compare/dialog-input-dark.jpg` | 9.03 / 5.66 | 宽 82%、标题/说明/输入框 44/按钮 44 与间距一致 |
| 删除确认弹窗 浅/深 | `compare/dialog-danger-light.jpg`、`compare/dialog-danger-dark.jpg` | 9.89 / 6.53 | 危险色确认、按钮与环线一致 |
| 轻提示 浅/深 | `compare/toast-light.jpg`、`compare/toast-dark.jpg` | 10.53 / 7.12 | 位置、宽高、夜景底与描边一致 |
| 撤销轻提示 浅/深 | `compare/toast-undo-light.jpg`、`compare/toast-undo-dark.jpg` | 10.39 / 6.98 | 高 52、操作按钮 44 触控与文字位置一致 |

### 已知差异与原因（待负责人判断）

1. **系统壳层**：原型在 `#phone` 内模拟 9:41、信号、电池、灵动岛与底部横条；正式实现不绘制 OS 壳层，仅消费 `MediaQuery` 安全区（证据中以 48/24 模拟）。差异图顶部与底部亮区主要来自此项。
2. **字体光栅与任意字重**：原型由 Chrome 渲染，实现由 Flutter 渲染；CSS 550/560/620/650 映射到 Flutter `w500/w600/w700` 百档字重，字宽/基线有 1px 级差异。iOS 真机将使用系统 Songti SC / PingFang SC / SF / Georgia / Garamond / Baskerville / Times New Roman；Windows 证据以 Noto Serif SC VF / Microsoft YaHei / Times New Roman 代替缺失族。真机字体回退待 K1 复核。
3. **可变封面内容**：样本专辑封面为测试夹具对原型 `.art.cN` 演示题字的近似复刻（含迷你栏封面），属可变内容；正式封面由 D16/D21/D23 接入真实音频封面。
4. **玻璃模糊**：原型 `.mini/nav/.menu/.dialog` 含 `backdrop-filter: blur(24px) saturate(1.35)`；实现保留 96% 不透明纸色玻璃、夜景底、纸纹、描边、内环与阴影，未叠加背景模糊（在此不透明度下肉眼与差异图均不可辨）。如负责人要求严格包含该滤镜，可在后续卡补 `BackdropFilter`。
5. **轻提示撤销键**：原型按钮视觉高 32；实现保持整体提示高 52 与文字位置一致，按钮触控区提升至 44×44 以满足 44 触控要求。
6. **标签（pill）**：视觉高 36 与原型一致，点击区提升至 44 高；D05 场景未使用标签，仅组件测试覆盖。
7. **输入弹窗光标**：实现默认 `autofocus` 显示光标，原型截图时刻未聚焦；属状态差异。
8. **空库 `#empty`**：D05 交付清单不含 `.empty` 空状态组件；空库引导由 D06（发现/音源空态）与 D21/D33（资料库/歌单空态）实现并按其证据要求走 `#empty`。

## 验收对照

| 验收项 | 结果 | 证据 |
| --- | --- | --- |
| 18 项资源引用与原始比例 | 通过 | `fidelune_assets_test.dart`：清单 18 项、设计目录与打包目录集合一致、pubspec 声明 `assets/art/`；15 项栅格逐字节一致且解码尺寸等于原图；3 项 SVG viewBox/宽高比例与 3× 栅格尺寸、透明通道校验；`rootBundle` 全部可加载。 |
| 1.55 图标线宽 | 通过 | `FideluneMetrics.iconStroke == 1.55`，`_GlyphPainter` 统一使用；42 图标路径解析、bounds 落在 viewBox、实心集与 discover 1.35 倍宽测试。 |
| 20 水平留白 | 通过 | 场景几何测试：音源卡 x=20/w=362、资料库行与网格 x=20、页眉左 20；短屏切换为 16（x=16/w=370）与原型 402×650 测量一致。 |
| 44 触控 | 通过 | 图标按钮、主/次/链接按钮、标签、星标、导航、菜单快捷与条目、弹窗按钮、轻提示撤销键、迷你栏按钮均 ≥44×44（组件/场景测试断言）。 |
| 导航 14 与迷你 13 圆角 | 通过 | `FidelunePanel.radius == 14`（导航）、迷你容器 `BorderRadius.circular(13)` 断言。 |
| 装饰不截触摸 | 通过 | 底栏底部安全区渐变与 `FideluneBackdrop` 纸纹/场景点击穿透测试；折纸、羽毛、纸纹、页眉插画均包 `IgnorePointer`；迷你栏封面/标题点击、源卡主卡点击正常。 |
| 短屏标题降档 | 通过 | 402×650：标题 25 / 字距 2.75 / 根页眉 55 / 留白 16，卡片与底栏坐标与原型 DOM 测量一致。 |
| 降低动态效果仍可辨状态 | 通过 | `disableAnimations` 下：星标即时变色且无缩放、导航选中金线/墨色即时更新、菜单/弹窗/轻提示立即可见；动效时长经 `FideluneMotion.resolve` 归零。 |
| 双主题首件 UI 对照 | 已交证据，待负责人签收 | 上表 18 张同条件三联图（浅/深、短屏、菜单、输入/危险弹窗、普通/撤销轻提示）；几何断言与原型 DOM 测量逐项对齐。 |

## 可复跑命令

Windows（正式工程根，Flutter 3.44.0 / Dart 3.12.0；本地 SDK 与 `PUB_CACHE` 为临时目录）：

```bash
cd app
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze --no-pub
flutter test --no-pub
# 重新生成正式渲染图（仅本地，需 Windows 字体）：
FIDELUNE_CAPTURE_DIR=<输出目录> flutter test tools/capture/design_capture_test.dart --no-pub
```

原型对照图重取：headless Chrome 打开 `design/P2-T3/C2-Sugina-V3.2/index.html`，隔离用户目录、清 localStorage、移除 `#welcome` 后设 `S.ready=true; theme(); render('initial')`，按上节条件切页/调用原型函数，裁 `#phone`（DPR 2）。

## 实测证据（2026-12-31）

### Windows 本地

- `flutter pub get --enforce-lockfile`：通过（`pubspec.lock` 未变）。
- `dart format --output=none --set-exit-if-changed lib test integration_test`：41 文件 0 变更。
- `flutter analyze --no-pub`：`No issues found!`。
- `flutter test --no-pub`：`+64: All tests passed!`（原 22 项 + D05 新增 42 项）。完整输出见 [windows-test-local.log](windows-test-local.log)。
- 视觉证据：18 张对照图见 `compare/`；原型与渲染均按 402×874（短屏 402×650）、安全区 48/24、DPR 2 采集。几何实测：音源卡 `(20,123,362,148)/(20,287,362,110)/(20,413,362,110)`、迷你 `(12,741,378,52)`、导航 `(12,798,378,52)`；资料库行 `(20,114,362,54)/(20,168,362,54)`、卡片 `(20,290,174,221)/(208,290,174,221)` 等均与原型 DOM 测量一致；弹窗 `x=36.18, w=329.64, y≈336.4`、菜单 `(76,443,280,249)` 与原型一致。

### CI 运行记录

| 运行 | 提交 | 结果 | 关键观测 |
| --- | --- | --- | --- |
| run 11 [52904769216](https://github.com/SCUTLZH684/Fidelune/actions/runs/52904769216) | `24d1532` | **failure**（3 次尝试均在步骤 6 超时取消） | 步骤 5 macOS 宿主通过（`64 tests passed`）；步骤 6 第一个集成测试 `platform_bridge_test.dart` 通过，第二个 `database_test.dart` 在 `Xcode build done` 后无输出直至 60 分钟超时，清理时孤儿进程为 `simctl`。定位为 Flutter 3.44.0 上游竞态 [flutter/flutter#181771](https://github.com/Flutter/Flutter/issues/181771)（`_IOSSimulatorLogReader` 异步 `onListen` 未等待 `log stream` 就绪即启动应用，热模拟器上错过 VM Service 日志行），与本卡代码无关。 |
| run 12 [52925796730](https://github.com/SCUTLZH684/Fidelune/actions/runs/52925796730) | `54e323d` | **failure**（步骤 6 快速失败） | 新增 CI 规避补丁脚本，但 `git -C "$flutter_root" apply` 使用了相对路径导致找不到 patch 文件；属本卡 CI 脚本失误，已在 `538c2a9` 改为绝对路径。 |
| run 13 [52928291422](https://github.com/SCUTLZH684/Fidelune/actions/runs/52928291422) | `538c2a9` | **success** | 步骤 5 `64 tests passed`；步骤 6 补丁生效（`Patched Flutter tool for flutter/flutter#181771`），XCTest 9/9 `** TEST SUCCEEDED **`，集成测试 `3 tests passed`（D02 2 项 + D03 `database_test.dart`）；步骤 7/8 Release 归档校验通过（arm64，`sqlite_lib_archs=arm64`、`sqlite_lib_sha256=ad16d581...`、Runner UUID `93FF5204-...`）；`fidelune-unsigned.ipa` 9,685,295 B、`fidelune-dsyms.zip` 38,680,057 B；artifact `fidelune-ios`（id 18316018581，10,199,450 B）、`fidelune-ios-symbols`（id 18315852631，38,680,207 B）。完整摘要见 [ci-run13-evidence.txt](ci-run13-evidence.txt)。 |

CI 稳定性规避说明：`app/tools/run_ios_simulator_tests.sh` 在运行集成测试前调用 `app/tools/patch_flutter_tools.sh`，对 CI 临时 Flutter SDK 的 `flutter_tools/lib/src/ios/simulators.dart` 应用 `app/tools/patches/flutter_tools_ios_simulator_log_reader.patch`（等待 `simctl spawn log stream` 输出首行或最多 3 秒后再 `simctl launch`，超时 3 分钟报错），随后重建 `flutter_tools` 快照。只影响 CI 模拟器测试启动器，不改变产品代码、依赖锁文件、Flutter 版本或构建产物；脚本带版本校验（已打过则跳过，打不上则明确报错）。升级 Flutter 到包含 #181771 上游修复的版本后应删除该补丁与脚本。

## 遗留与后续接线

- **待复核**：双主题首件视觉对照需负责人/独立审查签收；`backdrop-filter` 是否补做由负责人判断。
- **待真机（K1）**：真实 iPhone 安全区（含灵动岛/底部横条）、系统字体回退与字重表现、真机滚动与动效。
- **后续接线**：D06 用 `FidelunePage`、`FideluneHeader`、`FideluneDock`、`FideluneSourceCard` 接真实四栈/扉页/空库/设置；D21/D23/D27/D33/D35 复用行、分组、菜单、弹窗、轻提示、专辑卡与图标；正式封面由 D16/D21/D23 接入；D04/D17 等卡不受本卡影响。切页/路由变化时由 D06 调用 `FideluneToast.dismiss()`（对齐原型切页隐藏无撤销提示的行为）。
- **工具链建议**：Flutter 3.44.0 的 iOS 模拟器日志竞态（#181771）已由上游修复；建议在后续单开一张工具链升级小卡，升级到含修复的 stable、删除 `app/tools/patch_flutter_tools.sh` 与补丁文件、重跑全量 CI；未升级前补丁长期有效。另建议给 CI 模拟器步骤加有界超时/看门狗，避免任何原因卡住都等到 60 分钟。
- 本卡未改动 `app/pubspec.lock`、iOS 工程配置、CI 工作流与数据库/平台桥代码；仅新增 CI 侧 `flutter_tools` 规避补丁（`app/tools/patch_flutter_tools.sh`、`app/tools/patches/`）及在 `run_ios_simulator_tests.sh` 中调用。
