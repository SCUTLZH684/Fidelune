# Fidelune UI 美术设计资源调研

调研日期为 2026-12-01。排名按 Fidelune 的 iOS 首版适用性、能否改善实际设计决策、兼容性与维护成本排列。证据来自公开 Skill 源码、发布记录、官方产品指南和授权条款。实际设计效果与 Windows Codex 安装兼容性留待后续试用。

## 结论

- **最值得安装的是 Impeccable。** 进入视觉设计阶段后，优先单独试用它的 iOS 评审。Anthropic `frontend-design` 是轻量备用，适用于 Impeccable 的本地运行依赖不合适，或确实需要探索 Web 原型的场合。
- **长期收藏 Apple HIG、Doppler、Roon 帮助中心和 Mobbin。** 前三者分别提供 iOS 交互基准、个人本地音乐库案例、音频链路的分层案例。需要横向查看真实应用界面时再打开 Mobbin。资产书签首选 Phosphor 和 Google Fonts。
- **最有机会提高质量的是带明确问题的真实产品参考、覆盖典型和异常状态的同一组音乐数据、贯穿多个页面的排版与控件审查，以及 iPhone 真机走查。** 优先用系统字体、统一图标语义和真实封面样本检验信息层级。
- **可延后的投入包括** 多套设计 Skill、网页反模板检测、素材订阅、自动生成设计系统、Figma/MCP 桥接、商业组件库与运行时纹理。遇到单一、可验证的缺口时再评估对应工具。

本报告以[产品设计 M2–M6](../../PRODUCT_DESIGN.md)、[首版范围](../specs/V1_SCOPE_MATRIX.md)和[项目阶段](../../PROJECT_PLAN.md)为边界。首版优先 iPhone 本地音乐闭环，专辑是曲库的核心对象，「资料库 / 音乐 / 设置」及顶部搜索已有基准。专辑当前展示的曲目决定从该视图起播的范围，音频链路应区分音源与可读取的实际输出。Flutter 是阶段 1 首选候选，正式技术栈按 G1 结论执行。具体视觉风格由后续设计评审决定。

## 1. Codex 设计 Skill 排名

| 排名 | 候选与判断依据 | Codex、依赖与维护 |
| --- | --- | --- |
| **1 · Impeccable** | **首选。** 源码包含排版、布局、视觉收敛与启发式评审流程。专门的 iOS 参考覆盖 Flutter、SwiftUI、UIKit 等，列出安全区、平台控件、动态字体等检查。原生平台的 `critique` 使用设计评审，网页检测为独立能力。适合检查封面、标题、控制区的优先级，以及多屏和多状态的一致性。 | Apache-2.0。上游提供 Codex 专用包和手动安装，后者无需 Node。`npx` 安装走 Node，Skill 运行时需要随包提供或首次获取的本地引擎。上游有 Windows x64 引擎，PowerShell hooks 曾有兼容问题。调研时 GitHub 最新 Skill 发布为 **4.12.1**，建议后续固定实际试过的版本。 [安装与源码](https://github.com/pbakaus/impeccable#installation) · [iOS 规则](https://github.com/pbakaus/impeccable/blob/main/skill/reference/ios.md) · [评审流程](https://github.com/pbakaus/impeccable/blob/skill-v4.12.1/skill/reference/critique.md) · [固定版本](https://github.com/pbakaus/impeccable/releases/tag/skill-v4.12.1) · [Windows 问题记录](https://github.com/pbakaus/impeccable/issues/848) |
| **2 · Anthropic `frontend-design`** | **轻量备用。** 单一 `SKILL.md` 直接约束字型、色彩、空间与常见生成式设计套路。它的强项是让模型给出有判断的第一稿。源码里的 Web、CSS 与动效建议应按 iOS HIG 及 Fidelune 的使用场景取舍。适合局部方向探索，原生交互、数据状态和一致性仍需另行审查。 | Skill 自附 Apache-2.0 许可。按 Codex 的本地 Skill 目录放置完整文件夹即可识别，没有必需的运行脚本或 MCP。可通过该目录的提交历史追踪变动，公开记录含 2026-09-03 的去模板化更新。 [Skill 源码](https://github.com/anthropics/skills/tree/main/skills/frontend-design) · [许可](https://github.com/anthropics/skills/blob/main/skills/frontend-design/LICENSE.txt) · [目录历史](https://github.com/anthropics/skills/commits/main/skills/frontend-design/) |
| **3 · UI UX Pro Max** | **遇到具体问题时查阅。** 比纯提示词多了一层可检索的数据和规则，有 Flutter、SwiftUI 等栈，并覆盖可访问性、文本溢出、错误和撤销。适合为已经观察到的问题查规则，比如筛选条件折叠、长专辑名或危险操作反馈。自动生成的行业配色、字体搭配和设计系统容易把曲库引向通用应用样式，优先使用定向查询。 | MIT。上游明确支持 Codex CLI，安装器是 npm 包 `ui-ux-pro-max-cli`，通过 `uipro init --ai codex` 安装。检索依赖 Python 3 标准库，上游说明检索脚本本身无需网络。调研时 GitHub 最新正式发布为 **v2.15.0**，主分支仍有后续变动。 [安装、依赖及技术栈](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill#installation) · [许可](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill/blob/main/LICENSE) · [版本记录](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill/releases/tag/v2.15.0) |

**已筛过的官方 Web 选项。** OpenAI Build Web Apps 的 `frontend-app-builder` 把 ImageGen 概念图、实施、浏览器检查连成完整流程，适合 Web 原型。Fidelune 的关键问题主要落在 iOS 控件、曲库状态和长时间使用感，首轮采用这一整套流程的收益有限。Skills.sh 可用于发现候选，安装量仅作流行度线索，排名以源码中能读到的规则、运行依赖和适用场景为准。 [OpenAI Skill 源码](https://github.com/openai/plugins/tree/main/plugins/build-web-apps/skills/frontend-app-builder) · [Impeccable 市场目录](https://www.skills.sh/pbakaus/impeccable) · [Anthropic 市场条目](https://www.skills.sh/anthropics/skills/frontend-design) · [UI UX Pro Max 市场目录](https://www.skills.sh/nextlevelbuilder/ui-ux-pro-max-skill/ui-ux-pro-max)

**后续安装选择。** 优先在本机用户级 `~/.agents/skills/` 放置单一、固定版本的完整 Skill 文件夹，以便个人试用。Impeccable 选上游 `.agents/skills/impeccable` 的 Codex 构建，首轮使用手动方式并在设计任务里显式调用 `$impeccable`。手动安装的成本是之后自行升级，若本地引擎首次需要联网或环境无法运行，先用 Anthropic 的文本 Skill。后续确有网页检测需求，再审查上游安装器、浏览器和 Codex hooks。 [Codex Skill 发现路径](https://learn.chatgpt.com/docs/build-skills#where-codex-loads-local-skills) · [Impeccable 安装说明](https://github.com/pbakaus/impeccable#installation)

## 2. 灵感来源、可用素材与开发组件

**灵感与平台参考。** 优先用开发商的产品指南和 App Store 页面观察真实界面与使用路径。Apple HIG 的排版、图标和可访问性适合作为每轮审查的公共基准。Apple Design Resources 提供 Figma／Sketch 的 Apple 平台稿件资源，许可限定其用于 Apple 平台界面原型等约定用途。跨端素材应另选有独立授权的资源。 [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/) · [排版](https://developer.apple.com/design/human-interface-guidelines/typography) · [可访问性](https://developer.apple.com/design/human-interface-guidelines/accessibility) · [设计资源及格式](https://developer.apple.com/design/resources/) · [设计资源许可](https://developer.apple.com/support/downloads/terms/apple-design-resources/Apple-Design-Resources-License-20230621-English.pdf)

**Mobbin 用于横向查找。** 可以从移动端「Song & Podcast Detail」切入，定位 Apple Music 等真实页面，补看媒体详情、筛选或播放控件。免费计划的应用及复制／下载有限，收藏最多 3 组，无完整流程和搜索权限。核查时 Pro 价格页显示按年付折算 **USD 10/月**。站内截图、流程和可复制内容用于研究，商业再分发与产品内使用需有相应权利人授权。 [相邻页面索引](https://mobbin.com/explore/mobile/screens/song-podcast-detail) · [Apple Music 示例](https://mobbin.com/explore/screens/9a2d7a0e-13fd-49a5-a3a9-e9bf6e121af6) · [套餐与额度](https://mobbin.com/pricing) · [条款](https://mobbin.com/terms)

### 资源授权、成本和技术兼容性

| 类别与资源 | 费用、下载格式与集成 | 商用、归属与限制 |
| --- | --- | --- |
| **图标 · Phosphor**（跨端首选） | 公开 SVG 免费，未列下载额度。线性、填充等权重给普通、可切换或主要播放控件提供同族选择。Flutter 可评估社区维护的 `phosphor_flutter`，原生端可选所需图标资源。 | 上游图标和 Flutter 包均为 MIT，允许商用，分发保留版权及许可文本。 [上游及 SVG](https://github.com/phosphor-icons/core) · [Flutter 包及许可](https://pub.dev/packages/phosphor_flutter) |
| **图标 · Lucide**（备选） | 公开 SVG 免费，未列下载额度。适合偏线性的一致图标。Flutter 有社区包 `lucide_icons_flutter`，单独检查包及上游所选图标的许可。 | 上游主体 ISC，许可页列明部分 Feather 来源图标适用 MIT。社区 Flutter 包标注 MIT。均可商用，按实际来源保留相应声明。 [图标库](https://lucide.dev/icons/) · [上游许可清单](https://lucide.dev/license) · [Flutter 包](https://pub.dev/packages/lucide_icons_flutter) |
| **图标 · Apple SF Symbols**（原生 iOS） | 系统 API 可直接引用，开发者工具免费下载且依赖 macOS。自定义模板可导出 SVG，符号的系统可用性随版本变化。 | 按 Apple 使用条款用于适用的 Apple 平台应用。遵守 Apple 专用符号限制，禁止用于应用图标、标志或其他商标用途。跨端图标采用独立开放库。 [SF Symbols](https://developer.apple.com/sf-symbols/) · [HIG 与限制](https://developer.apple.com/design/human-interface-guidelines/sf-symbols) · [自定义模板](https://developer.apple.com/documentation/technologyoverviews/creating-custom-sf-symbols) |
| **字体 · 平台系统字体**（首版基线） | 直接继承 iOS 系统字型及文字大小设置，应用无需自带字库。手工构建的播放器及高密度视图仍需核验放大文字、混排与省略。 | iOS 通过系统使用。另行下载的 Apple 字体受 Apple 字体许可约束，跨端分发选平台自己的系统字体或可分发开放字库。 [Apple 字体与下载](https://developer.apple.com/fonts/) · [iOS 排版](https://developer.apple.com/design/human-interface-guidelines/typography) · [Flutter 平台适配说明](https://docs.flutter.dev/ui/adaptive-responsive/platform-adaptations) |
| **字体 · Google Fonts Noto Sans SC／Adobe 思源黑体**（需要自带中文字体时二选一） | 免费公开下载，未列下载额度。Noto Sans SC 有可变 TTF，思源黑体公开 OTF、可变 TTF/OTF 及其他打包格式。未来携带字库前先比较系统回退、混排显示及包体。Flutter 可从本地打包支持的字体文件。 | 均为 SIL OFL 1.1，可商用及随应用嵌入，随字库保留版权和许可。禁止单独销售字体，修改版本须按对应文件的保留名称条款处理。 [Noto 下载](https://github.com/google/fonts/tree/main/ofl/notosanssc) · [Noto OFL](https://github.com/google/fonts/blob/main/ofl/notosanssc/OFL.txt) · [思源黑体格式](https://github.com/adobe-fonts/source-han-sans/releases/tag/2.005R) · [思源 OFL](https://github.com/adobe-fonts/source-han-sans/blob/release/LICENSE.txt) · [Flutter 字库文档](https://docs.flutter.dev/cookbook/design/fonts) |
| **纹理／背景 · ambientCG**（材质备查） | 公开免费下载，未列下载额度。代表性表面资产提供不同分辨率的 JPG/PNG 贴图 ZIP。需要验证材质时可用体积合适的静态纹理。 | CC0 1.0，可商用、修改和分发，无强制署名。 [授权](https://docs.ambientcg.com/license/) · [下载格式示例](https://ambientcg.com/view?id=PavingStones036) |
| **摄影／背景 · Unsplash**（有授权的样本照片） | 普通照片可免费下载，下载页列图像尺寸，照片常用 JPEG。手动下载未见统一免费张数上限。Unsplash+ 另有订阅及独立许可，API 有单独规则。 | 免费库通常允许商用及修改，无强制署名。不可无实质修改出售图片或集合作为竞争服务。可识别人像、商标、作品等图中元素可能有独立权利。 [免费库授权](https://unsplash.com/license) · [下载](https://help.unsplash.com/en/articles/2534407-downloading-photos) · [第三方权利](https://help.unsplash.com/en/articles/2646379-what-if-there-s-a-brand-or-identifiable-person-depicted-in-an-image-that-i-download) · [Plus 授权](https://unsplash.com/plus/license) |
| **插画 · unDraw**（有明确说明需求时） | 免费手动下载 SVG 或 PNG，未列下载额度。可用于空状态或说明插画的候选，优先验证该状态是否需要插画。 | 自有许可允许商用、修改，无强制署名。有限制整包分发、替代服务、站点采集与 AI/ML 训练等用途。 [格式与图库](https://undraw.co/) · [许可证](https://undraw.co/license) |

**实际集成候选。** 若 G1 确定 Flutter，优先用锁定 SDK 版本支持的官方 Cupertino 组件实现平台交互基础，例如导航、模态、上下文菜单和开关。Flutter 维护的 `cupertino_icons` 为 MIT 图标字体，可作为适配路径。若采用 iOS 原生 UI，优先查 SwiftUI 的系统控件、Dynamic Type 及 SF Symbols 支持。未来 Android／Windows 可分别查 Material 和 Fluent 的平台习惯，共享产品语义与内容层次。 [Flutter Cupertino](https://api.flutter.dev/flutter/cupertino/cupertino-library.html) · [cupertino_icons](https://pub.dev/packages/cupertino_icons) · [Flutter 自适应](https://docs.flutter.dev/ui/adaptive-responsive) · [Flutter 可访问性](https://docs.flutter.dev/ui/accessibility) · [SwiftUI](https://developer.apple.com/documentation/swiftui/) · [Android 指南](https://developer.android.com/design/ui/mobile) · [Windows Fluent 指南](https://learn.microsoft.com/en-us/windows/apps/design/)

**专辑封面是单独的素材类别。** 后续样本应区分个人设备上的本地曲库封面和可随公开仓库、安装包或宣传稿分发的封面。公开样本用自行创作、明确为公有领域或具有相应许可的图像，记录原链接、权利人、许可及素材版本。产品指南和唱片目录里的封面用于观察界面，公开可见本身不授予复用许可。 [Unsplash 对图中第三方权利的说明](https://help.unsplash.com/en/articles/2646379-what-if-there-s-a-brand-or-identifiable-person-depicted-in-an-image-that-i-download) · [Apple 关于应用材料权利的条款](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)

## 3. 真实产品案例

| 案例 | 可核对的界面或行为 | 值得带进 Fidelune 后续评审的问题 |
| --- | --- | --- |
| **Doppler · 个人本地曲库** | Brushed Type 展示了移动端和桌面端画面、导入流程、封面搜索与多碟合并，也公开说明曲库列表、专辑和设置支持系统文字尺寸调整。 | 以它作为最贴近首版的视觉参考。检查封面和专辑标题如何构成浏览节奏、低频整理操作如何进入上下文，以及文字放大后曲库是否仍好扫读。多碟合并与封面搜索仅用于理解同类任务的入口。 [官方产品页](https://brushedtype.co/doppler/) · [文字尺寸说明](https://brushedtype.co/blog/doppler-3-1/) |
| **Apple Music · 持续播放控制** | iPhone 用户指南用截图及步骤解释 MiniPlayer、Now Playing 与切换输出设备。 | 沿着浏览、展开播放器、控制、返回浏览的路径，看各层可用操作与页面位置能否被记住。屏幕密度、封面与控件主次是参考重点，当前播放范围按 Fidelune 已定规则组织。 [iPhone 播放控制指南](https://support.apple.com/guide/iphone/use-the-music-player-controls-iph676daac9b/27/ios/27) |
| **Roon · 音频链路** | Signal Path 文档展示从播放区域的简短状态进入链路详情，并给出有不同处理、传送和设备环节的示例。 | 分析如何建立「日常一眼可见」与「主动展开可核对」两层信息。Fidelune 评审时按 G1 的可读字段核对音源、输出设备及实际输出，给未知值一眼可辨的文字状态，无需借用 Roon 的颜色、质量分级或 DSP 含义。 [官方 Signal Path 指南及示例](https://help.roonlabs.com/portal/en/kb/articles/signal-path) |
| **Marvis Pro · 密集曲库浏览** | 开发者在 App Store 提供 iPhone 截图，并列出列表／网格、显示元数据、排序分组及 Smart Rules。 | 比较同一批专辑用列表和网格浏览时的检索效率与可读性，观察艺术家、年份等辅助信息能否保持稳定位置。高度可配置的规则体系只作复杂度参照。 [开发者截图与功能](https://apps.apple.com/us/app/marvis-pro/id1447768809) |
| **Discogs · 收藏管理** | iOS 官方帮助用真实截图说明文件夹切换、搜索过滤及排序，发行详情指南解释版本与收藏条目的关系。 | 观察密集元数据下如何保持对象、过滤范围和操作后果清楚。可在纠错与恢复流程中借用这种信息分层，版本语义以 Fidelune 后续产品决定为准。 [iOS 收藏指南](https://support.discogs.com/hc/en-us/articles/360039334454-How-To-Use-The-Collection-Feature-On-iOS) · [发行详情指南](https://support.discogs.com/hc/en-us/articles/17114733929229-Release-Page-Guide) |
| **Apple Music Classical · 多层级音乐资料** | 官方指南按作品、作曲家、演奏者／指挥、录音等提供查找入口。 | 当曲名、作品名、录音与发行信息同时出现时，用它观察哪些信息用于导航、哪些用于区分条目。适合检验复杂元数据样本，Fidelune 的首版仍按既有曲库结构。 [查找指南](https://support.apple.com/en-mide/guide/apple-music-classical/dev8de5fc472/web) · [官方产品说明](https://music.apple.com/us/info/apple-music-classical) |

第一轮只需要 Doppler、Apple Music 与 Roon，各自回答曲库、持续播放和链路信息的问题。出现复杂元数据或收藏管理难题时，再加入对应案例。以上借鉴的是信息组织、浏览路径和状态表达，Fidelune 的界面构成与美术表达需独立完成。

## 4. 最小工具组合与后续方式

**推荐组合为 Codex + 单个 Impeccable Skill + Apple 官方指南／三份产品案例 + iPhone 真机截图对照。** 字体先用系统默认，图标优先沿原生或官方组件的路径。明确需要跨端一致图标后再从 Phosphor 选同一套。免费原始资料足够开展首轮，额外素材、订阅和运行时依赖按明确需求决定。

1. **先限定任务与状态。** 在 G1 后进入阶段 2 时，优先明确三条路径：在大曲库找到专辑，从完整或部分视图发起播放并在页面间切换，以及查看设备和音频链路。把已定行为和 G2 待定项标在同一份任务说明中。对每张参考截图写明来源、平台或版本、要研究的操作及可见依据。
2. **把真实案例直接交给 Codex。** 先让 Codex 汇总截图可观察到的层级、对齐、控件与密度，并指出单张图无法证明的行为，再提出 Fidelune 自己的候选方向。参考材料可以是有权使用的截图、官方指南或 App Store 页面。操作者可在 Codex 中附图，CLI 可用 `--image` 传入 PNG/JPEG；真实参考来源由项目选定，和 Skill 搭配即可。 [Codex 图像输入](https://learn.chatgpt.com/docs/image-inputs?surface=cli)
3. **用相同内容比较少量候选。** 用同一批曲库数据比较封面主导和信息更密集的呈现对查找效率、持续操作和屏幕舒适度的影响。样本覆盖中英混排、长标题、无封面、多碟、部分与完整曲目、外部文件失去访问权限、正在播放、DAC 切换和输出参数未知。用真实浏览和操作依据决定方向，再记录字体层级、图标语义、间距和各状态规则。
4. **作两轮验收。** 先用同一套基本问题人工走查，再使用 Impeccable 检查原生 iOS 层级、排版、交互和边界状态，优先修复影响任务的发现。进入实现后在可获得的 iPhone 上验证文字放大、VoiceOver 标签、触控区域、浅／深色以及长列表表现。重点观察能否迅速找到目标专辑、能否说明发起播放的范围、能否区分音源规格和实际输出。用同一组截图和场景分别做一次普通 Codex 评审和一次 Skill 评审，比较新增发现是否具体、正确且可操作，再用修改前后的真机画面复核。以此决定是否保留 Skill。 [Apple 可访问性指南](https://developer.apple.com/design/human-interface-guidelines/accessibility) · [原生评审流程](https://github.com/pbakaus/impeccable/blob/skill-v4.12.1/skill/reference/critique.md)

工具组合、案例和授权状态按调研日期记录。实际采用前，按选中的版本与素材页面复核。技术、产品与视觉定案沿用 Fidelune 的 G1、G2 流程。
