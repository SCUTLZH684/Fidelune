# Fidelune P1-T3 真机验收操作手册（面向非技术测试者）

> **适用对象**：不熟悉 iOS 文件管理操作、不了解开发术语的测试者（在 iPhone 17 上对照本手册一步一步完成真机验收）  
> **对应技术方案**：[P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md](P1_T3_FILE_ACCESS_VERIFICATION_PLAN.md)  
> **适用安装包**：Windows 桌面上的 `Fidelune-P1T3-Build1-unsigned.ipa`（版本 0.1.0 构建 1）与 `Fidelune-P1T3-Build2-unsigned.ipa`（版本 0.1.0 构建 2）  
> **预计总耗时**：约 35～45 分钟（建议按顺序一次性做完，不要跳步）

---

## 0. 开始前必读：安全红线、术语白话表与界面认路

### 0.1 最高安全红线（全流程遵守）

> [!CAUTION]
> 1. **绝对不要卸载、覆盖、清理手机上已经装好的 Build 20**（也不要删除电脑桌面上的 `Fidelune-libmpv-Build20.ipa`）。
> 2. **绝对不要把你自己的真实个人曲库放进本次测试包**，全程只使用可随时丢弃的测试音频。
> 3. **在做到 `FT-09` 之前，不要删除测试 App**；在做到 `FT-09` 覆盖安装前，**一定要先导出并保存好 `FT-01`～`FT-08` 的验收报告**。

### 0.2 角色分工说明（本手册每一步都会标注）

- **【你来操作】**：需要你亲手在手机或电脑上点击、拷贝、锁屏、截图的动作。
- **【App 自动完成】**：你点完按钮后，App 在后台自动跑完的计算、检查或转换（屏幕上方蓝字会先显示 `执行中：…`，跑完变成 `完成：…`）。
- **【仅需查看】**：你不需要点任何东西，只需要看一眼界面上的文字、数字或勾选结果即可。

### 0.3 屏幕常见词白话对照表（不用懂开发）

| 界面或结果里看到的词 | 白话是什么意思 |
| --- | --- |
| `Documents/Music/` 或 `Music` | 测试 App 唯一存放音乐文件的公开文件夹，你可以在苹果自带的「文件」App 里直接打开它。 |
| `Build 1` / `Build 2` | 安装包的构建版本号。`FT-01`～`FT-08` 用 `Build 1`，`FT-09` 用来测“保留数据升级覆盖安装”时再装 `Build 2`。 |
| `Digest`（或 `organization_digest`） | 曲库“体检码”（一串字母和数字）。只要你的歌曲、专辑、歌单、收藏一点没变，这串码就会**完全一样**。 |
| `排除iCloud备份: 是` / `musicExcludedFromBackup: true` | 表示音乐文件夹已设置“不上传到 iCloud 整机备份”，不会把你 5 GB 的 iCloud 空间撑爆。 |
| `SHA-256`（指纹/哈希） | 每个文件的“数字身份证”。哪怕文件只被改动了 1 个字节，这串身份证号都会彻底变样；如果扫描前后完全一致，就证明原音乐**一字节都没被改坏**。 |
| `stat` / `opens` / `meta` / `art` / `dbW` | 扫描时的 5 项计数器：<br>• `stat`：扫了一眼多少个文件信息（不打开文件内容）；<br>• `opens`：真正打开读取了多少个音频文件；<br>• `meta`：解析了多少首歌的歌名/专辑等标签；<br>• `art`：解码了多少张封面图片；<br>• `dbW`：往本地记录表里写了多少条数据。<br>**核心标准**：文件没变时重扫，`opens`、`meta`、`art` 必须全都是 **`0`**！ |
| `tmp` | 临时中转空间。平时和拆分/合并完成后，这里必须回到 **`0 B`**（不留垃圾文件）。 |
| `passed: true` / `passed: false` | App 自己对照通过标准给出的结论：`true` = 通过，`false` = 未通过。 |
| `replaced_conflict` | “同名同大小但内容被换成了另一首歌”的冲突保护标记，防止旧歌的收藏被错套到新歌头上。 |
| `CUE` 整轨 | 把一整张专辑压成「1 个大音频文件 + 1 个 `.cue` 分轨清单文件」的格式。拆开后会变成多首独立单曲；合并后会重新变回 1 个大文件 + `.cue`。 |

### 0.4 认识测试 App 的界面

安装并打开桌面上的 **`Fidelune P1-T3`** 后，整个页面由上到下只有 3 个部分：

1. **顶部蓝色/浅色标题栏**：显示 **`Fidelune P1-T3 验收面板`**，右上角有两个小图标：
   - 左边 **「方框带向上箭头」图标**：点它可以**导出最终验收报告**（3 个文件）。
   - 右边 **「环形箭头」图标**：点它可以**手动刷新**下方的汇总信息。
2. **顶部灰色汇总卡片**（固定不动，随时能看）：
   - 第 1 行：`Build 1 · Digest xxxxxxxxxx`（左）｜`排除iCloud备份: 是`（右）
   - 第 2 行：`空间: Music ... | 额外 ... (...%) | tmp 0 B`
   - 第 3 行：`曲库: 活跃曲目 X | 专辑 Y | 移除 Z | 冲突 W | 缺失 M`
   - 第 4 行：`最近扫描5项计数: stat=..., opens=..., meta=..., art=..., dbW=..., StageA=...ms`
   - 第 5 行（蓝色小字）：提示当前是 `执行中：…`、`完成：…` 还是 `错误 […]：…`。
3. **下方可折叠的 10 张卡片**：从上到下严格排着 `FT-01` 到 `FT-10`。**点一下卡片标题就能展开里面的按钮**，点完按钮后，详细结果会直接显示在该卡片最下方的浅灰色文字框里（文字可以长按复制）。

---

## 1. 准备阶段：安装 Build 1、准备素材与学会用 iOS「文件」App

### 1.1 前置检查（开始前确认 4 件事）

- [ ] iPhone 17 已设置**锁屏密码**（`FT-06` 必须有锁屏密码才能触发系统锁屏保护）。
- [ ] iPhone 17 可用空间 ≥ 2 GB，已开启「开发者模式」。
- [ ] iPhone 17 当前免费侧载只占了 1 个名额（Build 20），剩余 2 个名额可用。
- [ ] 准备一根 USB 数据线连接 Windows 电脑，电脑已安装 Sideloadly。

### 1.2 把 Build 1 安装到 iPhone 17

- **【你来操作】**
  1. 用 USB 数据线把 iPhone 17 连上 Windows 电脑，解锁手机，若弹出「信任此电脑」点「信任」并输入密码。
  2. 在 Windows 电脑打开 **Sideloadly**。
  3. 确认顶部设备下拉框选中了你的 iPhone 17，Apple ID 栏填写你平时签名用的**同一个免费 Apple ID**，不要修改任何高级选项。
  4. 把电脑桌面上的 **`Fidelune-P1T3-Build1-unsigned.ipa`** 拖进 Sideloadly 左侧的 IPA 图标框，点击 **Start**。
  5. 等待进度条显示 **Done**。
  6. 在 iPhone 桌面找到 **`Fidelune P1-T3`** 图标并点击打开（如果首次提示「不受信任的开发者」，前往 iPhone「设置」→「通用」→「VPN与设备管理」→ 点你的 Apple ID → 点「信任」→ 再回桌面打开）。
- **【仅需查看】**
  - 打开 App 后，看顶部灰色汇总卡片第 1 行：显示 **`Build 1`**，右侧显示 **`排除iCloud备份: 是`**。

### 1.3 测试素材准备（两种方式任选其一，推荐方式 A）

测试需要一套可丢弃的测试音频素材。你可以选择以下任意一种方式准备：

#### 方式 A（推荐，最省事：直接用 App 内置生成器，不需要电脑传 500 个文件）
- 本验证 App 已经内置了完整的合成测试素材生成器（包含 20 秒锁屏音频、同封面 2000×2000 大图 FLAC、两个同名「马勒第三交响曲」目录、中/日文与 Emoji 深层路径、损坏与 0 字节文件、WAV 与 FLAC 两套 CUE 整轨、以及 500 个微型 WAV）。
- 你只需要在下面的 `FT-01` 步骤里点一下 **`灌入内置合成素材包`**，以及在 `FT-07` 点一下 **`生成 500 个微型 WAV (Bulk500)`** 即可自动生成。
- **说明**：方式 A 生成的格式为 WAV 与 FLAC（不含 ALAC/MP3/AAC），但已完全覆盖 `FT-01`～`FT-10` 全部按钮和判定逻辑；且后续仍会指导你去「文件」App 亲手做导出、移动、改名、新增和删除。

#### 方式 B（外部传入完整多格式素材包 `fixtures-p1t3.zip`，可选）
如果你想额外测齐 ALAC(`.m4a`) / MP3 / AAC / 24-96 FLAC 从外部「文件」App 导入的体验：
1. 在电脑打开 GitHub Actions 运行页面 [`47253107048`](https://github.com/SCUTLZH684/Fidelune/actions/runs/47253107048)（需登录 GitHub），滑到页面最下方 **Artifacts** 区域，下载 **`p1-t3-fixtures`** 并解压得到 `fixtures-p1t3` 文件夹。
2. 把 `fixtures-p1t3` 文件夹传到手机（例如用桌面上的 **LocalSend** 传到 iPhone，或者用 iTunes/爱思助手/文件共享传到「文件」App 的「我的 iPhone」下），并在「文件」App 的「我的 iPhone」根目录放好，改名为 **`P1T3-Source`**。
3. **重要**：在 `FT-01` 复制时，要把 **`music_batch`** 和 **`cue_kit`**（把 `cue_kit` 改名为 `CueTest`）这两个文件夹整体放进 `我的 iPhone → Fidelune P1-T3 → Music` 里面，让路径保持为 `Music/music_batch/formats/trackC.flac` 和 `Music/music_batch/formats/trackD.wav`，这样 `FT-02` 的一键覆写按钮才能准确找到目标文件。

### 1.4 30 秒学会 iOS「文件」App 必备 4 个操作

在后面步骤里，你会多次用到苹果自带的蓝色文件夹图标 App——**「文件」**。记住这 4 个固定动作就行：

1. **怎么进到“我的 iPhone”**：打开「文件」App → 点屏幕最底部右侧的 **「浏览」**（如果已在某个文件夹里，多点几次左上角蓝色返回箭头 `<`，直到顶部大标题显示「浏览」）→ 点 **「我的 iPhone」**。
2. **怎么新建文件夹**：在目标位置空白处往下拉一点，或点屏幕右上角 **「···」（三个点圆形按钮）** → 点 **「新建文件夹」** → 输入名字后点键盘「完成」。
3. **怎么复制或移动文件/文件夹**：
   - 单个文件/文件夹：**长按**它约 1 秒 → 在弹出菜单里点 **「拷贝」**（复制一份）或 **「移动」**（剪切搬走）。
   - 如果选了「拷贝」：进入目标文件夹 → **长按空白处** → 点 **「粘贴」**。
   - 如果选了「移动」：系统会弹出目标目录选择框，一层一层点进目标文件夹后，点右上角蓝色的 **「移动」** 或 **「拷贝」** 即可。
4. **怎么改名或删除**：**长按**目标文件/文件夹约 1 秒 → 弹出菜单里点 **「重新命名」** 或红色 **「删除」**。

---

## 2. 逐项验收操作步骤（严格按 FT-01 ～ FT-10 顺序）

> **每次点击 App 按钮的小习惯**：点完按钮后，先看顶部灰色卡片最底下的蓝字，等它从 `执行中：…` 变成 `完成：…` 再点下一个按钮，避免手快连点。

---

### FT-01：公开音乐目录暴露、导入/完整导出、排除 iCloud 备份与原文件零改写

**这一项要测什么**：确认你在苹果「文件」App 能直接看到并自由导入/拷出原始音乐、看不到 App 内部数据库、默认不占 iCloud 备份空间，且扫描不会改坏原始音频。

1. **【你来操作】** 打开 **`Fidelune P1-T3`**，点击展开 **`FT-01 · Documents/Music 暴露、排除备份与零改写`** 卡片。
2. **【你来操作】** 点击按钮 **`FT-01 预检与记录基线哈希`**。
   - **【App 自动完成】** 检查 `Documents/Music/` 是否开启排除备份、检查 `Documents/` 下有没有漏出内部数据库文件。
   - **【仅需查看】** 看卡片下方灰框里：
     - `"musicExcludedFromBackup": true`（排除 iCloud 备份已开启）
     - `"documentsLeakedInternalFiles": []`（空方括号，表示零内部文件泄漏）
     - `"passed": true`
3. **【你来操作】** 切到苹果自带的 **「文件」App** → 底部点 **「浏览」** → 点 **「我的 iPhone」** → 查找并点进 **`Fidelune P1-T3`** 文件夹。
   - **【仅需查看】** 你应该只看到 1 个 **`Music`** 文件夹（点进去里面有一个约 200 字节的 `README-Fidelune-Music.txt` 文本说明），**绝对看不到**任何 `.sqlite`、`.log`、`.jsonl` 或 `artwork` 缓存文件。
   - 👉 **在此截第 1 张图**（`Fidelune P1-T3` 文件夹内只暴露 `Music` 的画面）。
4. **【你来操作】** 准备测试音乐进 `Music` 目录（二选一）：
   - **走方式 A（推荐）**：切回 **`Fidelune P1-T3`**，在 `FT-01` 卡片内点击按钮 **`灌入内置合成素材包`**，等蓝字显示 `完成：seedSyntheticFixtures`（App 会自动把素材写进 `Documents/Music/` 并记录全部音频的扫描前指纹）。
   - **走方式 B（用外部素材）**：在「文件」App 把 `我的 iPhone → P1T3-Source` 里的 `music_batch` 文件夹拷贝粘贴到 `我的 iPhone → Fidelune P1-T3 → Music`；再把 `cue_kit` 拷贝到 `Music` 里并改名为 `CueTest`。拷完后**切回 App，再点一次 `FT-01 预检与记录基线哈希`**，让 App 记下扫描前的全部文件指纹。
   - ⚠️ **注意**：从这一步到第 6 步结束，**中间不要把 App 从后台划掉**，以免内存中刚记下的扫描前指纹被清空。
5. **【你来操作】** 点击按钮 **`执行首次全量扫描`**，等待约 2～5 秒直到显示 `完成：runIncrementalScan`。
   - **【App 自动完成】** 扫描 `Music/` 里全部有效音频与 CUE，自动跳过坏文件、0 字节文件和 `notes.txt`。
   - **【仅需查看】** 看顶部灰色卡片：
     - `活跃曲目` 应大于 0（方式 A 约为 `18` 首：12 首单曲 + 2 套各 3 轨 CUE）；
     - 看灰框内 `"errorsCount": 2`（正好安全跳过 1 个截断坏 FLAC 和 1 个 0 字节 FLAC，App 零闪退）。
6. **【你来操作】** 点击按钮 **`校验全部源文件 SHA-256`**。
   - **【仅需查看】** 灰框内必须显示：
     - `"modified_files": []`（0 个文件被改写）
     - `"passed": true`
     - `"verified_count"` 大于 0（方式 A 为 `16`）。
7. **【你来操作】** **验证“完整导出原始音乐”**：
   - 切到苹果 **「文件」App** → 进入 **`我的 iPhone`** → 点右上角 `···` → **`新建文件夹`**，起名为 **`P1T3-ExportCheck`**（后面 `FT-04` 和 `FT-10` 也要用这个文件夹）。
   - 回到 **`我的 iPhone → Fidelune P1-T3 → Music → music_batch`** → **长按 `same_title_albums` 文件夹** → 点 **「拷贝」**。
   - 回到 **`我的 iPhone → P1T3-ExportCheck`** → **长按空白处** → 点 **「粘贴」**。
   - 点进刚粘贴过来的 `same_title_albums`，确认里面两个子目录和音频文件都在、长按任一文件点「显示简介」能看到完整文件大小（不是 0 字节）。

- **判断标准**：
  - ✅ **成功**：`文件` App 可见且仅见 `Music/`；`musicExcludedFromBackup: true`；扫描跳过坏文件零崩溃；`modified_files: []` 且 `passed: true`；能顺畅把原始音乐拷出到 `P1T3-ExportCheck`。
  - ⛔ **失败何时停下**：如果「文件」App 看不到 `Fidelune P1-T3` 目录、看到了 `.sqlite` 文件、或 `modified_files` 不为空，**立即截图并停止后续测试**，记录具体报错。
- **本项记录与截图**：
  - 截图 1：「文件」App 中 `我的 iPhone → Fidelune P1-T3` 目录画面；
  - 截图 2：App 中 `FT-01` 点完 `校验全部源文件 SHA-256` 后的结果画面。

---

### FT-02：四维身份增量扫描、同名不同专辑独立与同字节覆写防误关联

**这一项要测什么**：确认同名「马勒第三交响曲」的两个文件夹不会被错合并成一张专辑；文件没变时重扫 0 次打开音频；改标签保留曲目身份；但同样大小被换成另一首歌时能识破并隔离保护。

1. **【你来操作】** 点开 **`FT-02 · 四维身份增量扫描、同名专辑独立与同字节覆写防误关联`** 卡片，点击 **`核验同名专辑独立性与多维分类`**。
   - **【App 自动完成】** 查找所有标题为「马勒第三交响曲」的专辑，给两张专辑里各自的第 1 首歌打上演示分类标签，并按专辑聚合查询。
   - **【仅需查看】** 看灰框结果：
     - `"mahler_album_count": 2`（两个目录各自独立，**绝没合并成 1 张**）
     - `"category_groups"` 里有 2 组专辑，且每组里的 `"matchingTrackIds"` 都只有 **1 首**（只展示符合条件的曲目，未打散成散曲列表）
     - `"exact_byte_samples"` 里的 `"bytes"` 是精确到个位数的整数（如 `352844`，而不是模糊的 MB）
     - `"passed": true`
2. **【你来操作】** 点击 **`无变化重扫（期望 opens=0）`**。
   - **【仅需查看】** 立刻看顶部灰色汇总卡片第 4 行，确认：
     - `opens=0, meta=0, art=0`（0 次打开文件、0 次重解析、0 次重解码封面）。
3. **【你来操作】** **验证冷重启后依然零重复识别**：
   - 从屏幕底部向上滑停顿进入后台卡片，**把 `Fidelune P1-T3` 向上划掉彻底关闭**。
   - 回到手机桌面重新打开 **`Fidelune P1-T3`** → 展开 `FT-02` → 再点一次 **`无变化重扫（期望 opens=0）`**。
   - **【仅需查看】** 顶部灰色卡片第 4 行依然必须是 **`opens=0, meta=0, art=0`**。
4. **【你来操作】** **验证同路径改标签（同一首歌，仅文字信息变长）**：
   - 点击 **`应用曲目C重打标签覆写`**，等待显示 `完成：ft02ApplyRetagC`。
   - 点击 **`覆写后增量扫描`**。
   - **【仅需查看】** 看灰框中 `result.run` 字段：
     - `"metadataParseCount": 1`（只重解析了改动的这一首歌）
     - `"filesModified": 1`
     - `"filesConflicts": 0`（同一首歌，未误报冲突）。
5. **【你来操作】** **验证严格同字节数覆写为另一首歌（防误关联保护）**：
   - 点击 **`应用曲目D严格同字节覆写`**。
   - **【仅需查看】** 先看这一步灰框：确认 `"exact_same_size": true`（新旧两首歌字节数**分毫不差**，例如同为 `352938` 字节）。
   - 再点击 **`覆写后增量扫描`**。
   - **【仅需查看】** 看顶部灰色卡片第 3 行变为 **`冲突 1`**，且灰框中显示：
     - `"filesConflicts": 1`
     - `"conflictPaths": ["music_batch/formats/trackD.wav"]`
     - 同时顺带记录灰框 `sampleResourceKeys` 中显示的 `fs_resource_id`、`document_id`、`generation_id` 是否非空（供分析真机 APFS 行为 `R-02`）。

> [!NOTE]
> **诚实边界说明**：技术方案原步骤中还提到“先在界面中手动单独把曲目 D 设为收藏，再做同字节覆写看旧收藏不受污染”。**当前 App 界面未提供单独为某首指定曲目点“收藏”的开关，因此该交互步骤「当前无法执行」**（其底层数据库与旧收藏隔离逻辑已通过 iOS Simulator 自动化测试 `testFT02` 验证，真机这里以检出 `filesConflicts: 1` 及 `replaced_conflict` 为判定依据）。

- **判断标准**：
  - ✅ **成功**：`mahler_album_count == 2`；两次无变化重扫（含冷重启后）严格 `opens=0, meta=0, art=0`；曲目 C 改标签 `meta=1, filesModified=1`；曲目 D 同字节覆写检出 `filesConflicts=1`。
  - ⛔ **失败何时停下**：如果同名专辑被合并成 1 个、无变化重扫出现 `opens > 0` 或 `meta > 0`，截图记录后再决定是否继续。
- **本项记录与截图**：
  - 截图 1：点完 `核验同名专辑独立性与多维分类` 的结果；
  - 截图 2：冷重启后无变化重扫的顶部 `opens=0, meta=0, art=0` 画面；
  - 截图 3：曲目 D 同字节覆写后增量扫描出现 `filesConflicts: 1` 的画面。

---

### FT-03：四类文件操作语义边界验证

**这一项要测什么**：严格区分 4 种容易混淆的操作——「搬动物理文件」「改曲库归属不搬文件」「从曲库移除但留着原文件」「二次确认彻底删除原文件」。

> [!WARNING]
> **选歌避坑提醒**：在 `FT-03` 的下拉列表里选测试曲目时，**千万不要删除**以下用于后续测试的歌曲：
> - 不要删 `Lock Screen Track 1` / `Lock Screen Track 2`（`FT-06` 锁屏播放要用）
> - 不要删 `Shared Art Track 1` / `2` / `3`（`FT-08` 封面去重要用）
> - 不要删 `Movement I/II/III (CUE#...)`（`FT-05` 整轨拆合要用）
>
> 建议按下面指定的曲目操作，最安全、绝不撞车！

1. **【你来操作】** **操作 1A（在「文件」App 外部物理移动/改名文件）**：
   - 切到苹果 **「文件」App** → 进入 **`我的 iPhone → Fidelune P1-T3 → Music`** → 新建一个文件夹叫 **`ExternalMoveTest`**。
   - 进入 **`Music → music_batch → nested → L1 → L2 → L3`** → **长按 `夜想曲 第1番 🎵 (Live).wav`** → 点 **「移动」** → 选中刚才新建的 **`ExternalMoveTest`** → 点右上角 **「移动」**。
   - 切回 **`Fidelune P1-T3`** → 展开 `FT-02` 点一次 **`无变化重扫（期望 opens=0）`**。
   - **【仅需查看】** 看灰框里的 `result`：
     - `"filesRebound": 1`（App 认出了这首歌只是搬了家，自动更新了路径）
     - `"metadataParseCount": 0`（**0 次重解析**，原曲目和专辑归属保持不变）
     - 顺便记录 `rebinds[0].method` 显示的是 `"fs_resource_id"`、`"document_id"` 还是 `"partial_hash"`（这就是真机 `R-02` 的宝贵实测数据！）。
2. **【你来操作】** **操作 1B（在 App 内测试移动物理文件）**：
   - 展开 **`FT-03 · 四类文件操作语义边界`** 卡片。
   - 点开下拉选择框，选 **`Movement 1 (Abbado) [active]`** → 点击 **`1. 移动物理文件`**。
   - **【仅需查看】** 灰框显示 `"operation": "move_physical_file"` 且新路径变为 `UserOrganized/Sub1/moved_...`，原 `track_id` 与 `album_id` 不变。
3. **【你来操作】** **操作 2（移动逻辑索引：只改曲库归属，绝不动物理文件）**：
   - 在 `FT-03` 下拉框选 **`Movement 2 (Abbado) [active]`** → 点击 **`2. 移动逻辑索引（0物理改动）`**。
   - **【仅需查看】** 灰框显示 `"physical_touched": false`，`new_album_id` 与 `old_album_id` 不同（已逻辑归入「自定义逻辑专辑」）。
   - 切到「文件」App 进 `Music → music_batch → same_title_albums → Mahler_3_VersionA` 看一眼：`02_movement.flac` 依然原封不动躺在老位置。
4. **【你来操作】** **操作 3（从曲库移除：原文件 100% 留着，重扫不回流，但能手动加回来）**：
   - 在 `FT-03` 下拉框选 **`Movement 1 (Bernstein) [active]`** → 点击 **`3a. 从曲库移除（保留原文件）`**。
   - **【仅需查看】** 灰框显示 `"physical_file_preserved": true`；顶部灰色卡片变为 **`移除 1`**。
   - 切到「文件」App 进 `Music → music_batch → same_title_albums → Mahler_3_VersionB`，亲眼确认 `01_movement.flac` **还完整留着**。
   - 回 App 到 `FT-02` 点一次 **`无变化重扫（期望 opens=0）`** → 顶部卡片依然是 **`移除 1`**（没有擅自把你移除的歌又扫回来！）。
   - 回到 `FT-03` 下拉框，选中 **`Movement 1 (Bernstein) [removed_from_library]`** → 点击 **`3b. 重新加入曲库`** → 确认顶部变回 **`移除 0`**，灰框显示 `"status": "active"`。
5. **【你来操作】** **操作 4（删除原始文件：必须弹出显眼风险提示和二次确认）**：
   - 在 `FT-03` 下拉框选 **`Movement 2 (Bernstein) [active]`**（专门用来测试删除的可丢弃样本）。
   - 点击红色按钮 **`4. 删除原始文件（需二次确认）`**。
   - **【仅需查看】** 屏幕必须弹出带红色警告图标的弹窗，标题为 **`危险操作：永久删除原始音频文件`**。
   - **先测“取消”**：点击 **`取消（保留文件）`** → 弹窗关闭，去「文件」App 确认 `02_movement.flac` 还在，顶部 `活跃曲目` 没少。
   - **再测“确认删除”**：再次点击红色按钮 **`4. 删除原始文件（需二次确认）`** → 这次点击红色 **`确认永久删除原始文件`**。
   - **【仅需查看】** 灰框显示 `"physical_exists_after": false`；切到「文件」App 进 `Mahler_3_VersionB` 确认 `02_movement.flac` 确实已被物理删除。

- **判断标准**：
  - ✅ **成功**：4 类操作语义 100% 独立不越界；「文件」App 外部移动 0 重解析；从曲库移除不删原文件且重扫不回流；删原文件必须二次确认，取消则保留、确认才物理删除。
  - ⛔ **失败何时停下**：如果「从曲库移除」把文件真删了，或者点红色删除按钮**没弹窗就直接删了**，立即截图记录为 **FAIL**。
- **本项记录与截图**：
  - 记录外部移动重绑的 `rebinds[0].method` 实测值；
  - 截图 1：红色弹窗 `危险操作：永久删除原始音频文件` 画面；
  - 截图 2：确认删除后灰框 `physical_exists_after: false` 画面。

---

### FT-04：歌单与收藏按 `Music/` 相对路径独立导出、恢复与外部改路径失效边界

**这一项要测什么**：确认导出的歌单/收藏文件里只有干净的 `Music/` 相对路径（不带手机私有容器乱码前缀），同目录结构能 100% 恢复，而文件在外部被改名移走后会老实报错跳过、不会张冠李戴。

1. **【你来操作】** 展开 **`FT-04 · 歌单与收藏按 Music/ 相对路径独立导出与恢复`** 卡片，点击 **`写入模拟收藏与歌单`**。
   - **【App 自动完成】** 自动把当前曲库前 2 首歌加入「收藏」、前 4 首歌加入「P1-T3 验收歌单」。
   - **【仅需查看】** 灰框显示 `"favorites_seeded": 2, "playlist_items_seeded": 4`。
2. **【你来操作】** 点击 **`执行导出与清库回环恢复校验`**。
   - **【App 自动完成】** 自动导出 JSON → 检查有没有泄漏手机容器绝对路径 → 清空本地收藏和歌单 → 再按导出文件原样恢复回来。
   - **【仅需查看】** 看灰框结果：
     - `"has_absolute_path": false`（没有泄漏容器绝对路径）
     - `"rootAnchor": "Music/"`
     - `restore` 下 `"favoritesUnmatched": 0`、`"playlistItemsUnmatched": 0`
     - `"passed": true`
   - 👉 **记下 1 个文件名**：在灰框 `export_payload.playlists[0].items` 中随便记下 **第 1 首不是 `Lock Screen Track` 的歌**的 `relativePath`（例如 `music_batch/formats/trackC.flac`），第 4 步要用它来测“外部改名失效边界”。
3. **【你来操作】** **导出到「文件」App（容器外部永久保存，`FT-10` 也要用！）**：
   - 点击 **`导出 playlists_export.json 到文件 App`** → 屏幕底部弹出苹果系统分享菜单。
   - 向上滑找到并点击 **「存储到“文件”」** → 点进 **`我的 iPhone → P1T3-ExportCheck`** → 点右上角蓝色 **「存储」**。
4. **【你来操作】** **测试“外部把文件改名移走后的恢复边界”**：
   - 切到苹果 **「文件」App** → 进入 `我的 iPhone → Fidelune P1-T3 → Music`，找到第 2 步记下的那 1 首歌曲（例如 `music_batch/formats/trackC.flac`）。
   - **长按该文件** → 点 **「重新命名」** → 改成一个临时名字（例如 `trackC_renamed_test.flac`）并点完成。
   - 切回 **`Fidelune P1-T3`** → 展开 `FT-02` 点一次 **`无变化重扫（期望 opens=0）`**（让 App 感知到原路径已失效）。
   - 回到 `FT-04` 点击 **`从文件 App 导入恢复`** → 系统弹出文件选择器 → 点进 **`我的 iPhone → P1T3-ExportCheck`** → 点击 **`playlists_export.json`**。
   - **【仅需查看】** 灰框内必须清晰列出：
     - `"playlistItemsUnmatched": 1`（如果那首歌也在收藏里，`"favoritesUnmatched": 1`）
     - `"mismatches"` 数组里明确写出被改名那首歌的 `relativePath` 和 `"reason": "path_not_found_in_music_root"`，**没有张冠李戴错连到别的歌**，其余 3 首正常匹配。
5. **【你来操作】** **还原刚才临时改名的文件**：
   - 切回「文件」App 把 `trackC_renamed_test.flac` 改回原名 `trackC.flac` → 回 App 展开 `FT-02` 点一次 `无变化重扫（期望 opens=0）` → 回 `FT-04` 再点 `从文件 App 导入恢复` 选 `playlists_export.json`，确认全部重新变回 `Unmatched: 0`！

- **判断标准**：
  - ✅ **成功**：`has_absolute_path: false`；同结构恢复 0 未命中；外部改名后准确报 `path_not_found_in_music_root` 且 0 误关联；`P1T3-ExportCheck/playlists_export.json` 成功保存。
  - ⛔ **失败何时停下**：如果导出的路径里出现了 `/var/mobile/` 或乱码容器路径，或改名后系统错把别的歌连了上去，截图记录为 **FAIL**。
- **本项记录与截图**：
  - 截图 1：`执行导出与清库回环恢复校验` 显示 `passed: true`；
  - 截图 2：外部改名后导入恢复显示 `mismatches` 的画面。

---

### FT-05：CUE 整轨拆分与重新合并（WAV 与 FLAC 双无损实测）

**这一项要测什么**：确认 1 个大整轨文件映射出 3 首逻辑曲目；未拆分前系统会拦住对单曲的物理删/移操作；失败回滚不伤原文件；真实拆分与重新合并做到 **0 帧误差、逐样本完全一致、拆完删旧整轨、合完删旧单曲、临时区归 `0 B`**。

1. **【你来操作】** **先测“未拆分整轨禁止单曲独立文件操作”门禁**：
   - 展开 **`FT-03`** 的下拉框，找到带 **`(CUE#2)`** 字样的曲目（例如 `Movement II [active] (CUE#2)`）。
   - 点击 **`1. 移动物理文件`**。
   - **【仅需查看】** 顶部蓝字与 `FT-03` 灰框必须弹出拦截错误：**`错误 [CUE_SPLIT_REQUIRED]: ... Split the CUE image before ...`**（禁止对整轨单曲直接做物理移动；点红色删除并确认也会同样被 `CUE_SPLIT_REQUIRED` 拦截，绝不会误删整轨）。
2. **【你来操作】** 展开 **`FT-05 · CUE 整轨拆分与重新合并（WAV / FLAC / ALAC）`** 卡片，先测试 **WAV 整轨（`CueTest/image_44100_16.wav`）**：
   - **步骤 2A（模拟失败回滚）**：点击 **`模拟校验失败回滚 (wav)`**。
     - **【仅需查看】** 灰框显示报错 `Injected checksum verification failure (rollback verified)`；看顶部灰色卡片 **`tmp 0 B`**；切到「文件」App 进 `Music → CueTest`，确认 `image_44100_16.wav` 和 `image_44100_16.cue` **完好无损，没有任何残缺文件**。
   - **步骤 2B（真实拆分 WAV 整轨）**：点击 **`真实拆分整轨 (CueTest/image_44100_16.wav)`**，等蓝字显示 `完成：ft05SplitCue`。
     - **【App 自动完成】** 流式拆成 3 首独立 WAV → 独立解码对比逐样本 PCM 指纹 → 原子更新曲库 → 删除旧整轨与 `.cue` → 清空临时目录。
     - **【仅需查看】** 看灰框结果：
       - `"pcmExactMatch": true`（逐样本 100% 一致）
       - `"frameDelta": 0`（0 丢帧、0 重复帧、0 静音间隙）
       - `"oldImageDeleted": true` 且 `"oldCueDeleted": true`（旧整轨与 `.cue` 已删除，互斥无双份占用）
       - `"tmpBytesAfter": 0`
       - 记下 `"originalPcmSha256"` 前 8 位，以及 `"preservedTrackIds"` 的 3 个 ID。
     - 切到「文件」App 进 `Music → CueTest` 亲眼核对：原来的 `image_44100_16.wav` 和 `.cue` 消失了，变成了 `01 - Movement I.wav`、`02 - Movement II.wav`、`03 - Movement III.wav` 共 3 个独立文件！
   - **步骤 2C（重新合并 WAV 为整轨 + CUE）**：回到 App，点击卡片最下方新出现的按钮 **`重新合并 3 首拆分单轨为整轨 + CUE`**。
     - **【仅需查看】** 看灰框结果：
       - `"pcmExactMatch": true` 且 `"frameDelta": 0`
       - `"mergedImagePcmSha256"` 与步骤 2B 记下的 `"originalPcmSha256"` **完全一字不差**！
       - `"oldSplitsDeleted": true` 且 `"tmpBytesAfter": 0`
       - `"preservedTrackIds"` 的 3 个曲目 ID 与拆分前完全一致。
     - 切到「文件」App 进 `Music → CueTest` 核对：3 个拆分 `.wav` 已删除，只剩合并后的 `remerged_image.wav` 与 `remerged_image.cue`。
3. **【你来操作】** **接着测试 FLAC 整轨（`CueTest/image_flac.flac`，验证官方 `libFLAC 1.5.0` 无损真机编解码！）**：
   - ⚠️ **先防重名提示**：由于重新合并的默认文件名固定为 `remerged_image`，在合并 FLAC 之前，建议切到「文件」App 进 `Music → CueTest`，新建一个子文件夹 `WAV_Done`，把刚才合并好的 `remerged_image.wav` 和 `remerged_image.cue` 移动进去，避免后面 FLAC 合并生成的 `remerged_image.cue` 与之重名覆盖。
   - 回到 App `FT-05` 卡片，按同样三步测试 FLAC：
     1. 点击 **`模拟校验失败回滚 (flac)`** → 确认报错回滚、原 FLAC 完好、`tmp 0 B`；
     2. 点击 **`真实拆分整轨 (CueTest/image_flac.flac)`** → 确认 `pcmExactMatch: true`、`frameDelta: 0`、`oldImageDeleted: true`、`oldCueDeleted: true`、`tmpBytesAfter: 0`；
     3. 点击 **`重新合并 3 首拆分单轨为整轨 + CUE`** → 确认 `pcmExactMatch: true`、`frameDelta: 0`、`mergedImagePcmSha256` 与拆分前 `originalPcmSha256` 完全一致、`oldSplitsDeleted: true`、`tmpBytesAfter: 0`！

> [!NOTE]
> **诚实边界说明**：
> 1. 技术方案提到的“注入**空间不足**模拟”目前在 `FT-05` 界面**没有单独按钮（「当前无法执行」）**，仅提供了「模拟校验失败回滚」按钮（空间不足回滚已在 iOS Simulator 自动化测试 `testFT05` 中验证通过）。
> 2. 方案提到的“先手动将 CUE 第 2 轨加入收藏再验证拆分合并后收藏保留”：**当前 App 界面未提供手动挑选指定单曲加入收藏的按钮（「当前无法执行」）**，真机以 `preservedTrackIds` 拆分合并前后 100% 保持不变作为曲目身份连续性证据（收藏/歌单关联保持已在 `testFT05` 自动化验证通过）。

- **判断标准**：
  - ✅ **成功**：未拆分整轨拦截 `CUE_SPLIT_REQUIRED`；模拟失败原文件完好且 `tmp=0 B`；WAV 与 FLAC 拆分和重新合并全部 `pcmExactMatch: true`、`frameDelta: 0`、`mergedImagePcmSha256 == originalPcmSha256`、旧文件互斥删净、`tmpBytesAfter: 0`。
  - ⛔ **失败何时停下**：只要 `frameDelta != 0` 或 `pcmExactMatch: false`，或失败回滚误删了原文件，**立即判定阻断性 FAIL 并截图**。
- **本项记录与截图**：
  - 截图 1：`FT-03` 拦截整轨单曲操作的 `CUE_SPLIT_REQUIRED` 画面；
  - 截图 2：FLAC 拆分通过结果画面；
  - 截图 3：FLAC 重新合并通过结果画面（看清 `mergedImagePcmSha256` 与 `frameDelta: 0`）。

---

### FT-06：容器内锁屏连续读取与跨曲新开验证（真机关键必测）

**这一项要测什么**：验证 iPhone 锁屏超过 15 秒（系统锁住高保护级别文件密钥）后，App 能否在黑屏状态下正常查本地数据库、新打开下一首音频文件并继续完整播放不报错。

1. **【你来操作】** 展开 **`FT-06 · 容器内锁屏连续读取与跨曲新开验证`** 卡片，点击 **`检查文件保护等级（预检）`**。
   - **【仅需查看】** 灰框会列出 `music_dir_protection`、`database_protection`、`database_wal_protection` 及 `sample_audio_files` 各自的 `file_protection` 字符串。👉 **截 1 张图留档**（这是 `R-06` 的关键实测证据）。
2. **【你来操作】** 确认手机**已开启锁屏密码**，把媒体音量调到很小（1～2 格，方便听出有声音又不吵）。
3. **【你来操作】** 点击 **`开始 2×20s 锁屏连续读取测试`**。
   - **【App 自动完成】** 开始播放第 1 首 20 秒纯音测试音频，20 秒后自动在锁屏态查 SQLite 并新打开第 2 首 20 秒音频播放。
4. **【你来操作】** 点完按钮听到声音（或看到蓝字变成 `完成：ft06StartLockScreenTest`）后，**立刻按 iPhone 右侧电源键锁屏！**
   - **严格等待至少 45 秒**（可以用电脑或手表看时间，**期间绝对不要点亮屏幕或面容解锁**）。
   - 如果开着一点点音量，你在第 20 秒左右会听到音调变化（从 440 Hz 变成 523 Hz，说明成功切到了第 2 首），到第 40 秒左右声音自然结束。
5. **【你来操作】** 等满 45 秒后，解锁手机回到 **`Fidelune P1-T3`**，点击 **`读取锁屏遥测结果`**。
   - **【仅需查看】** 核对灰框内全部 6 个关键字段：
     - `"track1Completed": true`
     - `"lockElapsedAtTrack2OpenSec"`：大于 `15`（例如 `18.5`）
     - `"sqliteQueryDuringLockOk": true`（锁屏查数据库成功）
     - `"track2OpenedOk": true`（锁屏超过 15 秒后**新打开第 2 首文件成功**）
     - `"track2Completed": true`（第 2 首完整读完）
     - `"track2OpenError"` 与 `"sqliteQueryDuringLockError"` 为空（无报错）。
6. **【你来操作】** 若还在播放，点击 **`停止播放`**。

- **判断标准**：
  - ✅ **成功**：锁屏超 15 秒后 `sqliteQueryDuringLockOk: true` 且 `track2OpenedOk: true` 且 `track2Completed: true`，0 报错。
  - ⛔ **失败何时停下**：如果出现 `NSFileReadNoPermissionError` 或 `track2OpenedOk: false`，**立刻截图并重点标记为阻断性 FAIL（`R-06` 命中）**！
- **本项记录与截图**：
  - 截图 1：`检查文件保护等级（预检）` 画面；
  - 截图 2：解锁后点 `读取锁屏遥测结果` 的完整结果画面。

---

### FT-07：前台目录监听对照 + 500 微型文件批量压测与中断恢复

**这一项要测什么**：对比系统目录监听与“切回前台增量快照”谁更可靠；验证 500 首歌曲扫到 30% 中断不会搞坏曲库或误标缺失，且支持接着续扫；以及边播歌边扫描不卡顿。

#### 子步骤 A：目录监听 vs 前台增量快照对照（实测 `R-07`）
1. **【你来操作】** 展开 **`FT-07 · 前台监听对照 + 500 微型文件压测与 30% 中断恢复`** 卡片，点击 **`开启目录监听实验`**，确认灰框显示 `"monitoring_active": true`。
2. **【你来操作】** 不要划掉 App，直接切到苹果 **「文件」App** → 进入 **`我的 iPhone → Fidelune P1-T3 → Music`**，在里面完成 3 个小改动：
   - **新增 1 个文件**：进入 `music_batch → formats`，**长按 `trackC.flac`** → 点 **「复制」**（系统会在同目录生成一份副本 `trackC 2.flac`）。
   - **改名 1 个文件**：进入 `ExternalMoveTest`，**长按 `夜想曲 第1番 🎵 (Live).wav`** → 点 **「重新命名」** → 改成 `夜想曲_改名测试.wav`。
   - **删除 1 个文件**：进入 `music_batch → nested → L1 → L2 → L3`，如果还有任意文件就删 1 个；如果没有，就把刚才在 `Music` 里复制一个新副本再删掉，或者删掉 `UserOrganized/Sub1/` 里我们在 `FT-03` 移过去的那 1 个 `moved_...flac` 文件。
3. **【你来操作】** 做完这 3 个动作后，在「文件」App 停留 **10 秒**，再切回 **`Fidelune P1-T3`**。
4. **【你来操作】** 点击 **`停止监听并执行前台快照对比`**。
   - **【仅需查看】** 看灰框结果：
     - 记录 `"file_presenter_events"` 捕获了几次、`"dispatch_source_events"` 捕获了几次（即使这两个是 `0` 也不算失败，这正是我们要采集的 iOS 实测数据 `R-07`！）；
     - 核对 `"snapshot_scan"` 中 `"filesAdded": 1`、`"filesRebound": 1`、`"filesMissing": 1`（前台增量快照必须 100% 全部检出！）。

#### 子步骤 B：500 微型文件批量压测与 30% 中断恢复
5. **【你来操作】** 点击 **`生成 500 个微型 WAV (Bulk500)`**（如果走外部素材，也可以在「文件」App 把 `bulk_500` 拷进 `Music/` 并改名为 `Bulk500`），等待约 2～3 秒直到显示 `"bulk_files_created": 500`。
6. **【你来操作】** 点击 **`执行 500 文件 30% 中断 + 续扫 + 无变化重扫`**，等待约 3～8 秒。
   - **【App 自动完成】** 自动连贯跑完 3 轮：第 1 轮扫到 150 首（30%）强制中断 → 检查缺失数 → 第 2 轮续扫补齐剩 350 首 → 第 3 轮对全部 500+ 首做无变化重扫并计时。
   - **【仅需查看】** 看灰框结果：
     - `part1_interrupt.cancelled`: `true`，`mid_counts.tracks_missing`: `0`（中断未造成任何误标缺失）；
     - `part2_resume.filesAdded`: `350`（前 150 首未重复解析）；
     - `part3_unchanged.fileContentOpens`: `0`、`metadataParseCount`: `0`、`artworkDecodeCount`: `0`；
     - 记下 `part3_unchanged.stageAEnumMs` 的毫秒数（500 文件增量枚举耗时）；
     - 最底下 `"passed": true`。

#### 子步骤 C：播放与 500 文件扫描并发回归
> [!NOTE]
> **诚实边界说明**：当前 `FT-07` 卡片内**没有单独设置“起播 30 秒音频”按钮**，但你可以用 `FT-06` 的播放按钮完成完全真实的真机并发测试：

7. **【你来操作】** 向上滑到 **`FT-06`** 卡片，点 **`开始 2×20s 锁屏连续读取测试`**（把音量调到能听清，**这次不要锁屏**）。
8. **【你来操作】** 音频正在播放时，立刻滑到 **`FT-02`** 点 **`无变化重扫（期望 opens=0）`**，连续点 2 次，用耳朵听声音是否全程平顺、无卡顿、无爆音、无中断。
9. **【你来操作】** 回到 **`FT-06`** 点击 **`停止播放`**。

- **判断标准**：
  - ✅ **成功**：前台增量快照增/删/改名检出率 100%；500 文件中断 0 误标缺失、续扫 0 重解析、无变化重扫 `opens=0, meta=0`；并发播放 0 卡顿。
  - ⛔ **失败何时停下**：如果快照漏检、中断后 `tracks_missing > 0`、或 500 文件无变化重扫 `opens > 0`，截图记录为 **FAIL**。
- **本项记录与截图**：
  - 截图 1：`停止监听并执行前台快照对比` 画面（留存 `R-07` 对比数据）；
  - 截图 2：`执行 500 文件 30% 中断 + 续扫 + 无变化重扫` 画面（留存 `stageAEnumMs`）；
  - 文字记录并发播放听感（是否全程无卡顿）。

---

### FT-08：手机额外存储占用、封面去重、5 轮重扫防膨胀与一键清缓存

**这一项要测什么**：确认重复的大封面只存 1 张缩略图、反复扫描空间不会越滚越大、一键清缓存能把临时缓存归零且绝对不伤原始音乐和曲库记录。

1. **【你来操作】** 展开 **`FT-08 · 额外存储占用、5 轮重扫膨胀回归与一键清缓存`** 卡片，点击 **`执行 5 轮连续无变化重扫回归`**。
   - **【App 自动完成】** 连续执行 5 轮无变化重扫并记录每轮空间占用。
   - **【仅需查看】** 看灰框结果：
     - `"passed": true`
     - `"delta_extra_bytes"` ≤ `65536`（5 轮扫描额外增长不超过 64 KB）
     - `storage.dupAudioBytes`: `0`（0 字节重复音频拷贝）
     - `storage.tmpWork.logicalBytes`: `0`（临时区严格 `0 B`）
     - `storage.artworkCacheFileCount`: `1`（3 首共享同一张大封面的 FLAC，缓存区**只有 1 张缩略图**！）
     - `storage.caches.logicalBytes` ≤ `307200`（≤ 300 KB，相比几 MB 原图节省超过 95%）。
2. **【你来操作】** **对照 iPhone 系统储存空间页面**：
   - 打开 iPhone 自带的 **「设置」** → 点 **「通用」** → 点 **「iPhone 储存空间」** → 等待列表加载完，向下找并点进 **`Fidelune P1-T3`**。
   - 👉 **在此截 1 张图**，记下系统显示的 **「App 大小」** 和 **「文稿与数据」** 两个数字。
3. **【你来操作】** 切回 **`Fidelune P1-T3`**，在 `FT-08` 卡片点击 **`一键清理临时缓存并核验隔离性`**。
   - **【App 自动完成】** 只清空 `Library/Caches/Fidelune/` 和 `tmp/fidelune-work/`，然后核对原始音乐与数据库条目数，并立即按需重新生成 1 张封面缩略图验证“可重建”。
   - **【仅需查看】** 看灰框结果：
     - `clear_result.after_caches_bytes`: `0` 且 `after_tmp_bytes`: `0`
     - `counts.tracks_active` 与清缓存之前**完全一样**（未伤及 1 首曲库记录）
     - `rebuilt_thumbnail_bytes` > `0`（缩略图可按需干净重建）。

- **判断标准**：
  - ✅ **成功**：5 轮重扫全部 `opens=0, meta=0, art=0`、`passed: true`、封面缓存仅 1 个且 ≤ 300 KB；清缓存后缓存归零、音频与曲库 100% 完好、缩略图可重建。
  - ⛔ **失败何时停下**：如果清缓存后 `tracks_active` 变少、或 `dupAudioBytes > 0`，截图记录为 **FAIL**。
- **本项记录与截图**：
  - 截图 1：5 轮回归结果画面；
  - 截图 2：iPhone「设置 → 通用 → iPhone 储存空间 → Fidelune P1-T3」画面；
  - 截图 3：一键清理临时缓存结果画面。

---

### ★ 关键节点：在进入 FT-09 之前，立即导出 FT-01～FT-08 完整验收报告！

- **【你来操作】**
  1. 在 **`Fidelune P1-T3`** 页面最右上角，点击 **「方框带向上箭头」分享图标**（导出验收报告）。
  2. 系统底部弹出分享菜单（会自动打包 `p1-t3-acceptance-report.md`、`p1-t3-acceptance-report.json`、`p1-t3-diagnostics.jsonl` 共 3 个文件）。
  3. 向上滑点击 **「存储到“文件”」** → 点进 **`我的 iPhone → P1T3-ExportCheck`** → 点右上角蓝色 **「存储」**。
  4. 切到「文件」App 进 `P1T3-ExportCheck` 确认这 3 个报告文件、导出的音乐文件夹 `same_title_albums` 和 `playlists_export.json` **全都在里面**！

---

### FT-09：覆盖安装（Build 1 → Build 2）与系统「卸载 App」（Offload）核验

**这一项要测什么**：确认升级新版本（覆盖安装）后，你的原始音乐、曲库索引、歌单收藏 100% 保留；并实测免费侧载包在 iOS 里有没有系统「卸载 App（保留数据）」按钮（验证 `R-01`）。

> [!WARNING]
> **操作警告**：这一步是**覆盖安装**，**绝对不要先从手机桌面删除 Build 1**！直接保留手机上的 Build 1，用电脑 Sideloadly 把 Build 2 装上去覆盖它。

1. **【你来操作】** 先在当前 **Build 1** 里展开 **`FT-09 · 覆盖安装（Build 1 → Build 2）与系统卸载（Offload）核验`**，点击 **`执行覆盖安装 / Offload 完整性核对`**。
   - 👉 **截第 1 张图（升级前基线）**，记下这 4 个值：
     - `build_number`: `"1"`
     - `organization_digest`: `____________`（记下完整一串或前 12 位）
     - `music_audio_count`: `______`
     - `counts.tracks_active`: `______`
2. **【你来操作】** **执行同身份覆盖安装（Build 1 → Build 2）**：
   - 把 iPhone 17 用 USB 连上 Windows 电脑，打开 **Sideloadly**。
   - **保持手机上的 `Fidelune P1-T3`（Build 1）不要删**！
   - 使用**同一个免费 Apple ID**、不改任何高级设置，把电脑桌面上的 **`Fidelune-P1T3-Build2-unsigned.ipa`** 拖入 Sideloadly → 点 **Start** → 等待 **Done**。
3. **【你来操作】** 在手机打开刚升级好的 **`Fidelune P1-T3`**。
   - ⚠️ **不要先点任何扫描按钮！**
   - 直接展开 **`FT-09`** 卡片，点击 **`执行覆盖安装 / Offload 完整性核对`**。
   - **【仅需查看】** 对照第 1 步的截图：
     - `build_number` 已变成 **`"2"`**；
     - `organization_digest`、`music_audio_count`、`counts.tracks_active` 与 Build 1 **一字不差完全相同**！
   - 👉 **截第 2 张图（覆盖安装 Build 2 后核对画面）**。
4. **【你来操作】** **核查系统「卸载 App」（Offload）入口（实测 `R-01`）**：
   - 打开 iPhone **「设置」→「通用」→「iPhone 储存空间」→「Fidelune P1-T3」**。
   - 查看页面里有没有蓝色的 **「卸载 App」** 按钮：
     - **情况 A（能看到蓝色「卸载 App」）**：点击「卸载 App」并确认 → 图标变带云朵状 → 用电脑 Sideloadly 同一个免费 Apple ID 重装 `Fidelune-P1T3-Build2-unsigned.ipa` → 打开 App 直接点 `FT-09` 的 `执行覆盖安装 / Offload 完整性核对`，核对 `organization_digest` 和 `music_audio_count` 是否 100% 保留，并截图。
     - **情况 B（只有红色「删除 App」，根本没有「卸载 App」按钮）**：**千万不要点删除！** 直接截图留证，记为「免费侧载环境无系统 Offload 入口（iOS 平台限制，非缺陷）」，直接进入 `FT-10`。
5. **【你来操作】** 再次点一次 App 右上角的分享图标，把更新了 `FT-09` 记录的验收报告再存一份到 `我的 iPhone → P1T3-ExportCheck`（如提示重名选「替换」）。

- **判断标准**：
  - ✅ **成功**：Build 1 → Build 2 覆盖安装后构建号变 2、音频与 `organization_digest` 100% 一致；Offload 入口按实际情况如实记录并留截图。
  - ⛔ **失败何时停下**：如果同账号覆盖安装导致音频消失或 `organization_digest` 变化/归零，截图记录为 **FAIL**。

---

### FT-10：临时独立 Bundle ID 容器隔离与「删除 App」（Delete）销毁验证

> [!CAUTION]
> **最高安全警告——执行前逐条确认！**
> 1. **严禁触碰 Build 20**（手机上不要动它，桌面 `Fidelune-libmpv-Build20.ipa` 不要动它）！
> 2. **只操作可丢弃的 `Fidelune P1-T3` 测试包**！
> 3. 删除 `Fidelune P1-T3` 会**永久清空**它容器里的所有测试音乐和数据库——动手前务必先去「文件」App 确认 `我的 iPhone → P1T3-ExportCheck` 里已经有：导出的音乐文件夹 `same_title_albums`、`playlists_export.json` 以及刚导出的 3 个验收报告文件！

#### 子步骤 A：临时独立 Bundle ID 容器隔离测试（验证两个 App 容器绝不串数据）
1. **【你来操作】** 保持手机上已有全部数据的 **`Fidelune P1-T3`**（Build 2）不动。
2. **【你来操作】** 在电脑 **Sideloadly** 中：
   - 拖入 **`Fidelune-P1T3-Build2-unsigned.ipa`**，仍用**同一个免费 Apple ID**；
   - 点击 Sideloadly 界面上的 **Advanced Options**（展开高级选项）；
   - 找到 **Bundle ID** 输入框，取消勾选「Use automatic bundle ID」（或直接修改 Bundle ID 栏），填入 **`io.github.scutlzh684.fideluneP1t3Iso`**；
   - 点击 **Start** 等待 **Done**（此时手机会短暂占用第 3 个免费名额，桌面会出现第 2 个 `Fidelune P1-T3` 图标）。
3. **【你来操作】** 打开这个**新安装的隔离包**：
   - **【仅需查看】** 看顶部灰色卡片：`活跃曲目 0 | 专辑 0`，完全读不到原包里的 500 多首歌！
   - 切到「文件」App →「我的 iPhone」，你会看到两个彼此独立的 `Fidelune P1-T3` 文件夹，新包的 `Music` 里是空的，而旧包的 `Music` 数据丝毫未受影响。
   - 👉 **截 1 张图**（隔离包空库画面）。
4. **【你来操作】** **立即删除这个临时隔离包（释放第 3 个侧载名额）**：
   - 回到手机桌面，找到刚才新装的**空库隔离包**图标 → 长按 → 点红色 **「移除 App」** → 点 **「删除 App」** → 点 **「删除」**。
   - 打开原来的 `Fidelune P1-T3` 确认原包数据依然 100% 完好。

#### 子步骤 B：「删除 App」（Delete）销毁容器与靠外部导出恢复闭环（实测 `R-08`）
5. **【你来操作】** 先打开「文件」App → 进入 **`我的 iPhone → P1T3-ExportCheck`**，再次确认 `same_title_albums`、`playlists_export.json`、`p1-t3-acceptance-report.md/.json/.jsonl` 都在容器外面安全存着。
6. **【你来操作】** 回到手机桌面，**长按 `Fidelune P1-T3` 图标** → 点红色 **「移除 App」** → 点 **「删除 App」** → 点 **「删除」**。
   - （再次确认你删的是 `Fidelune P1-T3`，不是 Build 20！）
7. **【你来操作】** 打开苹果 **「文件」App** → 进入 **`我的 iPhone`**：
   - **【仅需查看】**
     - 原来的 **`Fidelune P1-T3`** 文件夹以及里面的全部测试音频已经**彻底消失**（这就是为什么 V1.0 必须反复提醒用户删 App 前先导出原始音乐！）；
     - 容器外面的 **`P1T3-ExportCheck`** 文件夹及里面的导出音乐、歌单 JSON、验收报告 **100% 完好留存**！
   - 👉 **截 1 张图**（`我的 iPhone` 列表，证明容器已清空且 `P1T3-ExportCheck` 完好）。
8. **【你来操作】** **验证“重装后靠外部导出恢复”闭环**：
   - 在电脑 Sideloadly 把高级选项改回默认（不要留着 `Iso`！），用 `Fidelune-P1T3-Build2-unsigned.ipa` 重新安装干净的 Build 2。
   - 打开重装后的 `Fidelune P1-T3`，确认顶部显示 `Build 2` 且 `活跃曲目 0`。
   - 切到「文件」App，把 `P1T3-ExportCheck/same_title_albums` 拷贝放回 `Fidelune P1-T3 → Music → music_batch → same_title_albums`；回 App 点 `FT-01` 的 **`执行首次全量扫描`**；再点 `FT-04` 的 **`从文件 App 导入恢复`** 选中 `P1T3-ExportCheck/playlists_export.json`，确认属于这部分已放回音乐的条目可恢复、未放回的条目清晰报未命中且不崩溃。
9. **【你来操作】** **全部测试结束后收尾**：
   - 把 `P1T3-ExportCheck` 里的 3 个验收报告文件（`p1-t3-acceptance-report.md`、`p1-t3-acceptance-report.json`、`p1-t3-diagnostics.jsonl`）和本次所有关键截图传回 Windows 电脑归档（例如通过 LocalSend 或微信/QQ 传给自己，**注意不要直接把含个人 Apple ID 或设备序列号的截图公开上传**）。
   - 验收数据收回电脑后，你可以放心删除手机上的 `Fidelune P1-T3` 测试包以及「文件」App 里的 `P1T3-ExportCheck`（和 `P1T3-Source`，如果用过的话），把手机恢复干净（保留 Build 20）。

---

## 3. 真机验收总检查清单与需收回的材料

完成全部 10 项后，对照下表检查是否已收齐所有证据：

| 测试项 | 必收截图 / 记录 | 实测结论（勾画） |
| --- | --- | --- |
| `FT-01` | 「文件」App 仅见 `Music/` 截图 + 校验 SHA-256 `passed: true` 截图 | `[ ] PASS` `[ ] FAIL` |
| `FT-02` | 同名双专辑截图 + 冷重启 `opens=0` 截图 + 同字节覆写 `filesConflicts: 1` 截图 | `[ ] PASS` `[ ] FAIL` |
| `FT-03` | 外部移动 `rebinds[0].method` 记录 + 删原文件二次确认弹窗截图 + 删除结果截图 | `[ ] PASS` `[ ] FAIL` |
| `FT-04` | 导出回环 `passed: true` 截图 + 外部改名后 `mismatches` 截图 | `[ ] PASS` `[ ] FAIL` |
| `FT-05` | `CUE_SPLIT_REQUIRED` 拦截截图 + WAV/FLAC 拆分与合并 `frameDelta: 0` 截图 | `[ ] PASS` `[ ] FAIL` |
| `FT-06` | `FileProtectionType` 预检截图 + 锁屏 45 秒后 `track2OpenedOk: true` 截图 | `[ ] PASS` `[ ] FAIL` |
| `FT-07` | 监听 vs 快照对比截图 + 500 文件 `stageAEnumMs` 截图 + 并发播放听感记录 | `[ ] PASS` `[ ] FAIL` |
| `FT-08` | 5 轮回归截图 + iOS「iPhone 储存空间」截图 + 一键清缓存结果截图 | `[ ] PASS` `[ ] FAIL` |
| `FT-09` | Build 1 基线截图 + Build 2 覆盖核对截图 + 系统是否显示 Offload 入口截图 | `[ ] PASS` `[ ] FAIL` `[ ] Offload 环境受限` |
| `FT-10` | 隔离包空库截图 + Delete App 后容器消失且 `P1T3-ExportCheck` 完好截图 | `[ ] PASS` `[ ] FAIL` |
| **自动导出报告** | 从 `P1T3-ExportCheck` 传回电脑：`p1-t3-acceptance-report.md`、`p1-t3-acceptance-report.json`、`p1-t3-diagnostics.jsonl` | `[ ] 已收回电脑` |

> [!TIP]
> **给项目后续归档的小提醒**：把这 3 个报告文件和你的简短文字记录交回仓库整理时，报告内部已经自动把手机沙盒路径脱敏成 `<CONTAINER>`；你只需确保传回的材料里**不要包含** Apple ID 邮箱/密码、Sideloadly 账号界面截图或手机序列号/UDID 即可。
