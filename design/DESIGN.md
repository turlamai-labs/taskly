# Taskly DESIGN.md — 设计流程路由

视觉契约单一真源：**[shared/spec/DESIGN-TOKENS.md](../shared/spec/DESIGN-TOKENS.md)**（语义色 × 明暗、几何与组件规范、漂移台账全部在那里，本文件不复制）。行为契约：[shared/spec/PRODUCT-SPEC.md](../shared/spec/PRODUCT-SPEC.md)。`apps/desktop/src/planning.ts` 以 `import` 直接消费原型 CSS（`shared.css` + `planning.css`）——不改引用方向（原 `Theme.swift` 引用随原生宿主退役）。

## 流程（原型先行）

- 改界面 = 改 DESIGN-TOKENS / PRODUCT-SPEC → 更新 `design/prototype/` 原型 → 按家族设计规范评审（入口见仓内 AGENTS.md「家族设计」）→ 单一 glaze web 宿主实现。反向顺序禁止。
- 原型：本目录 `prototype/*.html`，单文件、无外部依赖，严格用 DESIGN-TOKENS 的值渲染（含明暗双主题）。
- **exit 条件**：关键屏齐（主窗 / 列表编辑器 / 设置）+ 交互逻辑对 PRODUCT-SPEC 锁定 + 漂移台账逐条处置。
- 单一 web 宿主：无 OS 菜单栏；宿主特例（托盘 / 热键 / 捕获窗 / picker）必须**先写进 PRODUCT-SPEC** 才允许实现，不允许评审时现场发明。
- 实现切片验收：原型 vs 真窗截图对照 + `racket scripts/acceptance/run-suites.rkt`。
- 共享层纪律：DESIGN-TOKENS / PRODUCT-SPEC / 本文件是共享层——改动前 issue 声明（#121 即本仓声明），单写，改完立刻 push。

## 切片账本

- **切片 1（设计门禁，2026-11-11，起始 SHA 6c6dcb9）**：DESIGN-TOKENS 增平台映射表 + 漂移台账（D1–D9）+ 流程节；原型三屏（主窗 / 列表编辑器 / 设置）。实现切片（Windows 色板漂移、Windows picker 缺失、Linux picker 升级、窗口尺寸对齐 D1）由此排队。
- **切片 2（原型落账 checkpoint 2026-11-15 → 三腿实现，起始 SHA b524b99）**：数据库生命周期（PRODUCT-SPEC §2a：启动 gate / 独占创建 / 两步迁移 / taskly-backup v1 / 恢复）+ 新任务默认清单 + 详情层披露式重组（b524b99 原型）。核心 RPC +5、Settings +2 字段（commit b3d88eb）；macOS 锚腿 7eec344（本机 acceptance 5/6，native-ui 受本机键鼠干扰，权威证据走 CI）；Linux 腿 6148ffe（Ubuntu VM：build + package + native-ui e2e 绿）；Windows 腿 dd41bed（编译由 CI 门禁）。e2e 扩展：macOS gate/恢复/设置数据三场景（真实 NSOpenPanel 驱动），Linux profile 种子化绕 gate + 披露展开辅助（GTK4 expander = AT-SPI button/activate）。


## Prototype source checkpoint — 2026-11-15

`index.html` opens the primary prototype directly. Screen-directory launchers have been removed. All local scripts, styles and referenced assets needed by this checkpoint are versioned under this directory; OpenDesign metadata is excluded. This is an editable prototype checkpoint; since the glaze rewrite (issue #141) the single web host imports its CSS/IA as the visual single source, so prototype drift is product drift.

[Prototype refinement details](DESIGN-REFINEMENT.md) describe browser-only examples. The existing shared product and token specifications remain authoritative for the glaze host implementation.


## 移动端视图（iOS）

### 定线声明（owner 决策，2026-11-22）

- 桌面 = **glaze 载体**：一套 Web UI 跨 macOS、Windows、Linux；原生三腿已于 2026-11-20 随 issue #141 退役。
- 移动端 = **平台原生 app**（iOS/iPadOS 用 Swift；Android 需要时用 Kotlin；owner 2026-11-23 确认）。此处 HTML 只表达设计契约与交互规格，不把 glaze 载体扩展到移动端，也不复用 rivet 移动宿主；本轮不创建 Swift 工程，也不扩大到其他移动平台。
- 家族设计依据：tlai-product 的 references/design-standard.md（2026-11-20-minimal-family）。本轮明确的 owner 定线优先于旧路由；不另建 token 真源。

### 交付屏幕与入口

每屏独立单文件 HTML，内含自己的布局与交互，仅相对引用同目录 shared.css、shared.js、theme-boot.js：

- prototype/mobile-today.html：今天／即将到来、分组、完成、滑动显示操作、快捷添加。
- prototype/mobile-quick-add.html：半屏 sheet、草稿、解析预览及快捷字段。
- prototype/mobile-task-detail.html：查看／编辑、自动保存、完成、删除与撤销。
- prototype/mobile-lists.html：清单总览、清单内任务、新建与编辑。
- prototype/mobile-settings.html：主题、语言、默认清单、提醒能力与数据归属说明。
- index.html：桌面／移动分组导航；替换旧自动跳转入口，这是本轮显式需求。

### 视觉契约

- 纯内容画布，内容列最大宽度 390px，窄屏自然收缩、居中，无手机外壳、边框、灵动岛或装饰性状态栏。body 与内容使用现有中性表面 token，无大面积渐变／玻璃／发光／纹理。
- 全部颜色继续消费 shared.css 现有语义变量；仅扩展该文件中暗色 token 定义的作用域到 html.mobile-page[data-taskly-theme="dark"]，不复制颜色值、不改桌面色板。主题仍由 theme-boot.js 首帧引导及 Taskly.theme 管理。
- 系统 UI 字体栈；数字 tabular figures；正文 16px，辅助 12–13px，大标题 28px、详情标题 24px。间距用 4 基准，内容内边距 16px；圆角内嵌 4／控件 8／面板 12，分隔线 1px。
- 唯一主强调色使用现有 accent／accent-ink；每任务区域最多一个高强调主动作。状态色仅表达状态，清单颜色作为用户内容标记，不作为文字可读性的唯一线索。
- 操作只复用 Taskly.ICONS 现有内联线性 SVG，不引入图标库、emoji 操作按钮、远程字体、CDN 或图片。
- 触控命中至少 44×44；任务行至少 44。勾选图形与按钮命中分开，文字、标签和色板仍有语义标签。小动效使用现有 120ms 退出时长；prefers-reduced-motion 禁用动画。焦点使用 accent，必要功能均有可见点击与键盘入口。

### 行为与数据边界

- 底部 tab bar 仅今天／清单／设置；详情与快速添加是任务级流程，有明确返回／取消。滑动仅展开完成／删除操作，同一入口也可点击“更多操作”，不要求用户掌握手势。
- 今天包含逾期任务，即将到来只呈现未来日期。勾选后移入已完成分组；无任务与全部完成分别呈现，不能将无记录误报为全部完成。
- 快速添加严格沿用现有 #标签、@时间、+Nd、+今天、+明天；不添加自然语言识别、重复规则或新标签语法。手动快捷字段优先于解析值。截止映射现有 date 字段，不增加开始日期／截止日期双模型。
- 提醒沿用 none／0／10m／1h；有提醒时需要日期和时间。设置页不新增全局通知开关，不申请权限或假装发送通知。语言仅记录偏好，保持现有中文文案惯例。
- 五屏共享独立移动演示状态 taskly.mobile.v1；不改变桌面数据库注册表或真实文件。数据样例来自已有原型语境，空／完成样例使用独立存储命名空间，互不覆盖。浏览器本地存储不可用时尝试会话存储；均不可用时只保留当前页，不能宣称跨页保存成功。
- 记录清单选择、今天时间分段、滚动位置和快速添加草稿；详情编辑自动保存，非法标题／提醒组合保留草稿与最后有效任务。列表编辑保存才提交、取消不改原记录。
- 删除可撤销：保留最近一次删除及原位置，不用会自动消失的通知承载唯一恢复入口；撤销跨页可用，下一次删除替换上一条撤销记录。
- 保存反馈对应本地演示写入；加载／失败样例通过查询参数进入，不引入远程服务或假百分比。失败有重试路径，输入校验保留已填写内容。

### Exit 条件与验收记录

- [ ] 移动五个关键屏齐，390px 与更窄窗口无关键内容横向溢出。
- [ ] 导航返回、清单选择、滚动与草稿保持；添加／编辑／完成／删除撤销／清单保存与取消流程走通。
- [ ] 亮暗主题真实切换并跨页延续；正文对比至少 4.5:1，必要图形与控件边界至少 3:1，状态不只靠颜色。
- [x] 零外部依赖，相对资源与导航引用存在；独立 HTML 可通过本地 HTTP 打开。
- [ ] 44×44 命中、字号／间距／图标／圆角适用项通过；文字放大、焦点、读屏语义、reduced motion 按家族 UI 清单检查。
- [x] 空态／全部完成／保存中／加载／失败恢复覆盖，无独立系统通知或 SQLite 能力承诺。
- 2026-11-23 原型自查：五屏和导航的本地引用均可解析，本地 HTTP 返回页面。DOM 测试通过草稿恢复、输入解析、添加、编辑保存、完成、删除撤销、滑动事件、清单保存与取消、主题跨页初始化、默认清单及状态恢复。跨页测试以同源存储快照重新载入各页，原生触屏与浏览器历史行为仍需实测。
- 双主题令牌对比度（亮／暗）：正文对背景 16.83:1／15.31:1，辅助文字 6.56:1／9.14:1，主按钮文字 4.52:1／6.02:1，控件边界对背景 3.57:1／3.55:1。44px 命中与窄屏样式已核对源码，实际渲染尺寸、滚动恢复、字体放大、键盘焦点和触屏仍待浏览器验证。
- 当前环境无法启动无头 Chromium，现有 Edge 会话无访问权限。Swift 真机、VoiceOver、Dynamic Type 与系统 picker／通知／SQLite 行为留待原生实现切片验证。

## 家族设计基线对齐 — 2026-11-26

对齐家族设计规范修订 `2026-11-20-minimal-family`，起始 SHA `89421e0`，共享层声明见 issue #148。原型先行：`shared.css` 被 web UI `@import`，原型改动即产品样式改动；token 值仍只维护在 `shared.css`。

| 检查 | 结果 | 证据／限制 |
|---|---|---|
| 主题切换按钮 | 不适用 | 主题只是设置项（跟随系统／浅色／深色），桌面与移动都没有工具栏切换，不新增 |
| 12px 字号下限 | 通过 | `shared.css` 的 `.ldot`、`.check`、`.dacts .hint-inline` 与 `list-editor.html` 的 `.namewrap .ldot`、`.swatch` 由 11px 升到 12px，`.swatch` 高度 26→28；源码扫描低于 12px 的声明 0 处 |
| 记录的例外 | 1 项 | `ICONS.today`（`shared.js`）用 16 单位视框内 `font-size="5.5"` 的 SVG `<text>` 画当日日期。它是 `aria-hidden` 图标的图形部分而非界面文字，12px 放不进图标；渲染报告仍会把它计为 small |
| reduced motion 与焦点 | 已有，未改 | `shared.css` 在 `prefers-reduced-motion: reduce` 下禁用全部过渡与动画；全局 `:focus-visible` 为 2px `--today` 外框、offset 2 |
| 原型完整性 | 通过 | 无远程资源，本地引用全部可解析；`index.html` 列全 9 个页面并链接本文件，各链接的 `title` 为页面 `<title>`（可见文案不变） |
| 可访问名称 | 通过 | 桌面 4 屏、移动 5 屏及弹层、行内编辑器、对话框等状态：无名称控件 0，SVG 全部 `aria-hidden` |
| 布局缺陷 | 修复 4 处 | ① `body` 网格列 `minmax(0, 1fr)`：视口 901–1247px（含产品默认 1100×760）模拟窗口不再横向溢出 124px；② `.window` 高度 `min(800px, 100dvh - 64px)`：1280×800 下整窗可见；③ 侧栏隐藏断点 760→759px：声明最小宽度 760 下侧栏与设置入口保留；④ 详情层夹取到窗口底部时停在状态栏上方（`place()` 预留状态栏高度，`.dpop` 最大高度同步为 `100% - 52px`） |
| 渲染复核 | 通过 | 无头 Chromium，1280×800 与 390×844 各屏双主题，另测 1100×760、760×520：`overflowX` 0、页面错误 0、加载失败 0；`list-editor` 的 small 3→0，`task-detail` 5→1（仅图标日期） |
| web UI 同步 | 已同步 | `apps/desktop/src/style.css` 的 13 条 11／11.5／12.5px 副本对齐原型：11 条为 12px，`.segopt span`、`.keybtn` 取原型值 13px；`.swatch` 高 28px；`shared.ts` 的 `place()` 同步预留状态栏；`shared/spec/DESIGN-TOKENS.md` 的清单圆点 emoji 记为 12px。产品的窗口高度与 `body` 规则有意不同（真实窗口填满视口），未动 |
| 仓库门禁 | 通过 | `check-design-tokens.py` 已随原三腿门禁退役；`pnpm check`、`pnpm build` 通过；`racket verify-planning-*.rkt` 真窗通过 |

遗留：

- 产品在 760px 以下保留 200px 侧栏而原型隐藏（真实窗口未声明最小宽度，隐藏后无处进入清单与设置）：该宽度下中文「已完成」图标格标签会折行，是否加宽待定。
- 对比度未达 4.5:1 的两处浅色主题文字：状态栏上的 ghost 按钮（accent 对 `--sidebar`，4.04:1）已由下节 `--accent-text` 解决；选中行上的中优先级 `!!`（`--warn-ink` 对 `--sel`，3.92:1）见文末「对比度落地 — 2026-11-27」。
- 移动端 tab bar「设置」用 `ICONS.theme`（半填充圆形）作导航图标，是否换成设置语义的线性图标待定。


## 气质档位声明与对齐 — 2026-11-26（家族规范 `2026-11-26-temperament-profiles`）

本轮按 owner 指令对全部产品原型过一遍新规范。做法是「声明档位 + 对齐受影响的差量 + 记录遗留」：没有重绘任何屏幕，没有改动信息架构，也没有新增 token 值表。**档位由 agent 代为判定，待 owner 确认或更正。**

### 档位

- **主档位**：静读。任务清单与任务详情，围绕一份清单做长时间整理。
- **主任务**：沿用上文 Brief，本节不复述。
- **与静读默认的差量**：无，取 §4 默认值。
- **借用档位**：无。
- **工作台结构**（§9）：沿用现有布局，本轮未调整面板；「同一时间最多一个从属面板」留到核心屏打磨轮核对。

### 本轮改动

- 字体栈：UI 栈与等宽栈在通用回退前补 CJK 回退（§9「等宽与中文」）；值仍只维护在 `shared.css`。
- 排版基线块：`body { text-autospace: normal; line-break: strict }`、亮暗成对的 `::selection`、中性 `scrollbar-color`（§10 中文排版、状态齐全）。
- 新增 `--accent-text`（亮 `#B8432A`，暗同 `--accent`），ghost 按钮改用它：浅色工具栏底上原为 4.04:1。**`shared.css` 被产品 web UI 直接 `@import`，这一项会进产品界面，`shared/spec/DESIGN-TOKENS.md` 已登记该 token。**

### 测量

无头 Edge 1280×800（移动页 390×844），亮暗各渲染一次，逐页统计；对比度为脚本近似计算（半透明高亮底、彩色 emoji、content 里的符号会被误计）。

低对比文字 15→14，剩余全部是清单的表情符号 `.ldot`（用户内容色，按规范不受对比度约束）；正文超版心 2→2（本地评审导航页）。

### 遗留（本轮未处理）

- 行内文字链接的命中区不足 24px（上轮基线遗留，面广）：本轮未动，需逐页裁决是加内边距还是改成按钮。
- 上文已记的尺度待办（圆角、字号、字重）不变，继续渐进对齐。
- §10 核心屏打磨轮：每轮须 owner 裁决；本轮只有 agent 的测量与自评，不计入打磨轮次。


## 对比度落地 — 2026-11-27（家族规范 `2026-11-20-minimal-family` §5 / `2026-11-26-temperament-profiles`）

起始 SHA `c19e3af`。接 issue #150 留下的两处浅色主题低对比文字。`shared.css` 被 web UI `@import`，改动随合并直接进产品界面，没有待同步的实现侧。

| 项 | 亮色 | 暗色 | 依据（按公式计算，底色取合成后的实际颜色） |
|---|---|---|---|
| `--warn-ink` | `#B25E00` → `#964F00` | 不变 | 选中任务行上的中优先级 `!!`（`--sel` 叠在 `--bg` 上）3.92 → 5.16；白底上 6.15；暗色原值 5.21 已达标 |
| `.tile[aria-current="true"] .count` | 新规则：用 `--ink2` | 同 | 选中磁贴的底色从 `--surface` 换成 `--sel`，叠在侧栏上：计数用 `--ink3` 亮 4.16 / 暗 4.32 → `--ink2` 亮 4.93 / 暗 5.80 |

没有做的：`--accent`（亮 `#C94F30`）保持不变。状态栏 ghost 按钮那一处已由 `--accent-text`（上节，4.85:1）解决，不再压暗主强调色；主按钮白字 4.52:1 已过 4.5 的底线，留待核心屏打磨轮一并看。`!!` 是纯符号字形，不进渲染脚本的文字对统计，数值按公式单独核对。


## 取消独立的启动页：主窗口自带「没有数据库」状态 — 2026-11-27（家族规范 `2026-11-26-temperament-profiles`）

起始 SHA `0f66823`。owner 先提的是「首页太空，借鉴 Obsidian 的 vault 切换器，多个数据库列在首页」；按这个方向做的选择器原型（520 宽卡片 + 数据库列表）owner 看过后否决：页面太多、看着丑。改为 owner 的第二个方向：**不要这么多页面，默认就是主界面，没有数据库时在主界面里显示另一种状态**。

**判断**：第二个方向对，而且比第一个更省。少一个页面（启动页）和一套独立 UI（恢复块）；空态出现在任务将来所在的位置，动作就在视线落点；也不需要「最近数据库列表」这个引擎契约。

**结构**（`design/prototype/database-flow.{js,css}`、`main-window.html`，入口 `?db-state=empty | missing`）：

| 状态 | 主画布 | 侧栏 | 动作 |
|---|---|---|---|
| 首次使用 `empty` | 居中：标题「还没有任务数据库」+ 一句话 | 只剩导航骨架（磁贴与清单隐藏），底部显示「尚未打开数据库」 | 创建数据库…（主）/ 打开已有数据库… |
| 上次的找不到 `missing` | 标题「找不到上次的数据库」+ 一句话 + 等宽路径 | 同上 | 重新定位…（主）/ 重试 / 打开已有数据库… |
| 已打开 | 任务界面 | 完整 | 侧栏底部的数据库名是一个菜单：新建… / 打开已有… / 迁移到其他文件夹… / 所在文件夹 |

- 画布空态不加卡片、不加边框：标题 16/600，说明 14、行高 1.6、最大宽 420，路径 12 等宽。按钮 36 高。
- 没有数据库时隐藏页头、筛选条、快速添加和任务列表（它们都属于数据库）。
- 创建 / 打开的常驻入口放在**侧栏底部的数据库名**上，没有放在右上角：右上角是搜索的位置，而新建 / 切换数据库是几周一次的动作，常驻在那里是噪声；数据库名本来就显示在那里，把它做成入口不增加元素。菜单向上展开，Escape 与点击外部关闭，焦点回到触发按钮；需要已打开数据库的两项在未打开时隐藏。
- 不新建替代数据库、不自动打开别的库（PRODUCT-SPEC §2a 不变式）。

**与 owner 提法的差别**：owner 说「统一从右上角创建数据库」，这里改成了侧栏数据库名菜单，理由见上。要移到右上角是一处改动。

**owner 指出（第二轮）**：空态下侧栏底部显示「尚未打开数据库」位置不对。同意——那一行在无数据库时既不是内容（没有名字可显示）也不是必要入口（画布中央已有创建 / 打开），却占了最不起眼的角落。改为：无数据库时整个数据库名区域不显示，侧栏底部只留「设置」（首次使用前可能要先切语言或主题，所以侧栏骨架和设置保留）；数据库名菜单只在已打开时出现。

**owner 指出（第三轮）**：创建对话框让用户手填保存文件夹。这是原型落后于实物——产品里路径只读、由「选择…」按钮调系统文件夹 / 文件选择框（`database-flow.ts`）。第一版照搬产品的「只读输入框 + 选择…按钮」，owner 再指出不优雅：一个意图占了两个控件，外加一句解释原型的帮助文字。改为位置本身就是控件（弹出式按钮：图标 + 位置或动作名 + 箭头），未选时写「选择文件夹…」，选后显示位置；删掉帮助文字和创建/打开/重新定位的说明句，只留迁移（下一步确认）与「所在文件夹」（原型替代行为）各一句；未选位置的报错改成只说下一步的一句话。产品的对话框也按此改（`database-flow.ts` 目前同样是只读框 + 按钮，描述句有四个 i18n 键），原型里的说明性文字不进产品。

**原型里不真实的两处**：底部状态栏在空态仍显示「今天 · 0 项未完成」（主列表脚本写的，实现时置空）。原型里的「选择文件夹…」按钮不弹系统选择框，只返回一个示例位置。

**未裁决，交由其他人接手（owner 2026-11-27）**：下面三条 owner 没有拍板，括号内是当前原型采用的方案与助手的建议，接手人可以改。

- 入口位置：侧栏底部的数据库名菜单（当前方案；Obsidian 等也把切换放在左下角的名字上。另一种是 owner 提过的右上角）。
- 空态措辞：现为「数据库是一个 SQLite 文件，放在你选择的文件夹里，由你保管。」；建议改成「任务保存在你电脑上的一个文件里，由你保管。」，去掉实现术语。
- 空态是否垂直居中：当前居中，窄窗口顶对齐；建议保持。

**接手后未做**：产品实现与验收旅程都还没开始。`apps/desktop/src/database-flow.ts` 的对话框仍是只读框 + 按钮加四句描述，按原型改成单一位置控件并删掉描述；PRODUCT-SPEC §2a「startup gate」与 §6 覆盖表要按「无独立启动页」改写；j13 / j14 验收旅程要跟着调整。原型入口：`design/prototype/main-window.html?db-state=empty`（首次使用）、`?db-state=missing`（上次的找不到）、无参数（已打开）。


**实现进展（2026-11-30）**：PR #167 已提交主画布空态、恢复、侧栏入口、原生位置选择及 j13/j14 回归断言；仍需合并后验收、视觉核对与发布。保留当前侧栏入口方案。


## 2026-12-03 — Planning-first prototype checkpoint (#169)

Owner decision supersedes the historical mobile line above: Apple uses Rivet + shared SwiftUI after real-device qualification; Glaze remains desktop until the Apple Mac parity gate, and remains Windows/Linux thereafter. `prototype/planning.html` is the responsive next-generation review surface, with isolated CSS/JS and fixture storage. Existing mobile/desktop pages remain the v5 baseline until migration. Product behavior target: PRODUCT-SPEC §13. This is not a shipped feature claim. Compact/regular review sizes: 320, 390, 768, 1024 and 1440 CSS px; light/dark, keyboard/touch, empty/search/error/draft/recurrence paths. Theme and semantic colors reuse shared.css. Native components must map semantic tokens rather than duplicate business rules.

Starting SHA: 38f80856ce764b1c4b53a31225c973d29d21a634. Family policy source blobs consulted: PORTFOLIO 5d51e402da8b58c03336f8ab17e39f2ed0827a47; PRODUCT-STANDARD 7adba7463e644a597b286dca9a5c07c736ab51f5; DOCUMENTATION-LANGUAGES d4a4de691a9284bf80d75eb31ed1dbf9501b2124. tlai-product skill and visual screenshot comparison unavailable in this connector session; do not close visual acceptance. Chinese prototype copy is an internal review surface; production bilingual parity remains required.


### Daily-loop polish (owner approved, 2026-12-03)

Today offers optional three-task focus, actual completion count and a read-only review with task-detail entry points. Overdue tasks always lead. No automatic schedule mutation during review. The product scope and sync/Agent trust boundaries are in PRODUCT-SPEC §13; neither is a simulated working service. Starting SHA ffefd85a96bebd765e16a299a3f9afd5aaa374d3; policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Visual gate and tlai-product skill remain unverified.


### Planning core handoff (2026-12-03)

Starting SHA 67dea3cad5393bc723b7c3ca3a201456a98f8007; policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Freeze the core design scope while the host-neutral Racket planning rules are implemented. Prototype remains a reference, not production logic. Visual comparison and tlai-product remain unavailable; do not close the visual gate. No database version change yet.

### Persistence preparation

Start 84f1c36d3e471d9e8801261fac1fb964c6a8c306. Family policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Prior head 12/12 checks passed. Isolated candidate migration and newer-version rejection added; v5 runtime unchanged for supported DBs. Visual gate still open.

### Candidate completion and focus

Start b71aa3b3b60bfd0ccb0126cd947af364aa04a380 (12/12 checks successful). Policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Added transaction-based completion, replay handling, focus and review candidate APIs and regression fixtures. No production V6 cutover. Visual gate remains open.

### Candidate CRUD checkpoint

Start 3e2fcfce6301d7bb03d7d278a94f1e7ddee61d3e; previous core failure was JSON hash equality (hasheq vs hash), corrected without weakening content assertion. Policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Candidate CRUD and project/area association tests added; v5 runtime and visual gate unchanged.

### Candidate logical backup checkpoint

Start d1beb65862cbab222bd0c8165de92ec2a062048c; prior CI still queued. Policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Added v2 logical export/validation/restore, v1 conversion and rollback tests. No production activation. Visual gate remains open.

### Application session checkpoint

Start 73d7de9991f7b04bc19e81c408ac0b0f468afc9b; 12/12 prior checks successful. Policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Candidate session serializes commands and tests concurrent repeated completion, persistence, backup round trip and closed-session rejection. No transport or production migration enabled. Visual gate remains open.

### Candidate detail/DTO checkpoint

Start 3b6a027bfe09fda9e133159e6e4a84b2241fcfb9; prior session CI queued. Policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Added atomic complete detail editing, explicit JSON DTO boundary and regression tests. No registered RPC, UI change or production migration. Visual gate remains open.

### Real candidate workspace

Starting SHA e8682971baaa545d0e94e43eb5f103a90b0fa9fc; policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. The #planning boot path is a development-only Glaze workspace, importing the existing planning prototype CSS and using real candidate RPC calls (no fixture fallback). Includes capture, all planning views, project navigation, task completion/reopen, focus, review and basic atomic detail edit preserving hidden detail fields. Existing default boot and #capture/#e2e remain unchanged. No project mutation, delete/undo UI, manual order, search or full detail controls in this first slice; no production V6 activation. Family tlai-product skill and real-window visual acceptance remain unverified. New route/previous CI queued at start.

### Candidate detail and project controls

Starting SHA 20ffdab11503a348ea357f42067a752736c8c22d; policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Fixed the reported TS2345 project-name inference error, exposed project CRUD through candidate RPC and connected task detail priority/tags/subtask checkboxes/link/reminder controls. Added RPC project detach test. The planning prototype remains visual authority; family skill and real-window comparison still unavailable. Candidate-only; no new production data path. Search, manual ordering, deletion/undo and real-window candidate acceptance remain pending.

### Candidate search, sort and explicit deletion

Starting SHA eee3f69f5e62859a6470ff18033a3352bfc41320; policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Added host-neutral global literal case-insensitive title/notes/tag search (including completion history), JSON RPC and TS client, priority projection, desktop search/date/priority sorting and explicit confirmed permanent deletion. Search results do not inherit Today grouping; search capture returns to Inbox. No undo claim: safe reversible deletion preserving recurrence identity/focus still needs design and implementation. Candidate window acceptance, family tlai-product visual standard and production migration remain unverified. Prior CI queued at start.

### Candidate deletion undo

Starting SHA 713c5a862e9385bf203c76ab9c55827723810c6f; policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Replaced permanent-delete button with session-scoped last-deletion undo. Exact SQL task and planning rows are restored transactionally with the original identity; unrelated subsequent edits remain intact. Focus restore uses available slots only; deleted projects are not resurrected. A later successful deletion, confirmed backup restore or session close invalidates undo. Added tests for recurring history, subsequent edits, project removal, stale token and restore invalidation. Candidate-only. Prior CI queued; visual standard and real-window candidate acceptance remain unverified.

### Candidate manual order

Starting SHA 4ac5c33b802e7dd8fa9e591e0b023e23d90ff32b; 12/12 previous CI green. Policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Manual order uses a global rank projected into each view, exchanging visible neighbors without disturbing hidden positions. Added task_order table, backup v2 optional array for older candidate payloads, deletion/undo handling, JSON command and accessible move buttons. Today groups remain separate; logbook/search do not expose reordering. Tests cover reopen, backup/restore, invalid IDs/ranks and undo. Visual gate and production migration remain open; previous true-window tests cover the existing UI, not #planning.

### Candidate real-window acceptance

Starting SHA 3209c65168a4775f7fb94de92eeb8cc4f46145f1; policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Prior core and TS checks passed; 7/11 checks successful at slice start. Extended verify.rkt with separate V6 fixture, explicit candidate harness URL and independent required verdicts for DOM-driven capture, detail save, focus, deletion/undo and recurrence. Captures taskly-planning.png and retains all existing V5 journeys. Uses real embedded WebView and HTTP carrier; native GLZ1 carrier and human visual comparison remain unverified. No production activation. Family tlai-product skill remains unavailable.

### Candidate acceptance extension

Starting SHA 751656716fa5e99fe45b8320349f21884d8ab938; policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Previous candidate CI queued at start. Extended required real-window journey with global notes search including completed history, clearing the search, persistent manual order through actual move controls, and cancel without persistence. Stable semantic DOM selectors are used by the harness; no mutation via verification RPC. Existing gates retained. No new runtime feature or production migration; actual window results and visual comparison remain pending.

### Candidate shared reminder policy

Starting SHA 53765116e9d8de7e2940cfb11551969631215917; policy blobs 5d51e402da8b58c03336f8ab17e39f2ed0827a47 / 7adba7463e644a597b286dca9a5c07c736ab51f5 / d4a4de691a9284bf80d75eb31ed1dbf9501b2124. Reused reminder.rkt for V6 session due-task projection, startup summary, emission deduplication and acknowledgement phases. Candidate JSON poll uses one server clock sample; TS client exposes poll and acknowledgement. Tests cover timed eligibility, completed exclusion, recurring successor, deduplication and restore reset. No OS notification delivery or background polling implemented in this slice; existing V5 remains unchanged. Previous CI queued at start; real-window and visual gates remain open.

### V6 database management prototype checkpoint

Starting SHA 433b017ade381a79527e8cd35adff7b7b15d4c6e; central policy a13a9151b89433e8300887378a6129c5d944ada3. Declared on #169 before shared spec changes. PRODUCT-SPEC now defines explicit V6 selection, full snapshot export, non-overwriting recovery/upgrade copies, unbound and missing-target states, and stale workspace invalidation. planning.html/js/css add an interactive fixture-only modal and connected/empty/missing scenarios, using the existing planning dialog and tokens. No runtime UI or native file access. The tlai-product skill was absent from the available catalog, local ZCode cannot be read, and attempted repository lookup returned 404; family visual standard and prototype rendering/comparison are **unverified**. This is a review checkpoint, not visual approval or release. #182–184 checks queued at start. Implementation follows review and must retain all existing V5 journeys.

Follow-up static review: retain startup Settings access while task navigation is inert, guard every task render (including visibility-change refresh), hide stale summary/undo, reset transient task drafts on selection and fixture changes, and add explicit failure simulation preserving the original selection. No runtime implementation or visual approval. Candidate gate/CI regression repair is separately committed to #184. Family visual policy remains unavailable.

### Draft candidate database management implementation

Starting SHA b365b294c4a375dce1c7fc3a31ad3774eb809fae; central policy b37c5815ab8a2334ff14925a1b99b1d541c34fed (portfolio/delivery/language blobs unchanged). Declared on #169. Implements existing prototype dialog in the development-only #planning workspace, with real selection/export/recovery/upgrade calls, busy/cancel/error states, unbound recovery entry and full page restart on selection. Bound generations never refresh in the old workspace; selection-status drift requires explicit restart. Existing production startup unchanged. Real WebView harness now drives visible Export twice through the staged picker and verifies success and collision failure, plus SQLite integrity independently in verify.rkt; existing carrier checks retained. No new-empty creation, normal Settings integration, native dialog manual evidence, or complete UI journey qualification. Family visual standard is still unavailable and review is unverified; this is draft implementation for review, not approved visual or release output. No local runtime evidence; #182 CI green, acceptance queued.

### Database management visible journey extension

Starting #186 739945a1b8f3f536475667550d38dcac960d898b; central policy b37c5815ab8a2334ff14925a1b99b1d541c34fed. Declared on #169. Keep #184 unchanged while its corrected checks run. Extend the real WebView verifier after the existing carrier checks with independent restore/upgrade UI phases and explicit selection into an empty upgraded database. Verify source bytes, SQLite integrity, unchanged persisted selection during copy, fresh generation and discarded task DOM/draft after selection. Same-URL selection now calls location.reload explicitly rather than depending on hash navigation. All picker paths staged by the gated host verifier; no page-provided paths or production activation. This is test and lifecycle hardening, not a new visual design. No local execution evidence and family visual review remains unverified. #186 remains draft.

### First-run creation prototype checkpoint

Starting #186 4fd83a00a82a9fcdedb89e0a43237fa0d451e0dd; central policy b37c5815ab8a2334ff14925a1b99b1d541c34fed. Declared on #169. Add Create new database beside Open in the existing database dialog, including unbound startup, cancellation and explicit selection after preparation; reuse existing tokens and fixture-only interaction. No new layout or visual approval. Family visual standard remains unverified; implementation remains draft, not production activation.

### First-run creation draft integration

Prototype checkpoint adf82ae61a5f6d996513b4ea21e6a926bdb4b032 precedes this change. Wire the new action in the existing candidate database dialog to prepare-new, disabled without persistent management or while busy. Real-window phases now test visible cancel and preparation without switching, explicit open of the new file, and actual project-free Inbox capture after reload, with independent SQLite verification. Existing recovery/upgrade verification remains intact. Unbound preparation is covered by adapter/core tests; this visible journey starts from a connected workspace. Production startup and family visual/native manual acceptance are not qualified. New checks pending.

### State-aware startup prototype checkpoint

Starting #186 41c9031668813e0c1cffc0d63220c35f84c425cf; central policy b37c5815ab8a2334ff14925a1b99b1d541c34fed. Declared #169. Expand existing fixture canvas to distinguish fresh, legacy, saved selection and unavailable/error states; contextual action focuses the appropriate existing management control, invalid selection and unavailable permit retry only. All prototype states simulated. Family visual gate remains unverified; draft candidate only.

### State-aware startup draft integration

Prototype checkpoint 68927c1610fac057a64594db81639810087dbdc4 precedes implementation. Candidate startup reads host discovery after an unsuccessful bind; no raw backend exception in the startup canvas. Fresh/legacy/recovery contextual buttons open the existing dialog and focus the recommended action. Invalid saved selection and unavailable discovery provide retry only. Unbound management rechecks metadata before enabling actions. Isolated real-window verifier phases close the candidate and exercise missing selection, malformed selection, existing legacy source and missing legacy source, preserving source and metadata bytes and checking absence of task controls. Fresh startup is covered by core discovery and prior creation tests; full fresh unbound window journey remains pending. No production activation or manual visual qualification. Runtime evidence for this new head pending.

### Candidate quick-capture compatibility checkpoint

Starting #186 13940fe5194175b86bdbb7fdc46be647480309fd; central policy b37c5815ab8a2334ff14925a1b99b1d541c34fed; declared #169. Reuse existing capture window and CSS without new visual elements; behavioral checkpoint in PRODUCT-SPEC before wiring. Explicit candidate route only, literal Inbox title, no implicit opening or V5 fallback; real-window commit and unbound tests planned. Family visual standard remains unverified.

### Candidate quick-capture draft integration

Spec checkpoint c1af277c1e894962d29a634dbfd4eb850e003399 precedes implementation. Explicit gated host popup, same existing capture layout; bind only already-selected generation and create literal Inbox task. Pending/committed guard prevents duplicate submission; no fallback to V5 or automatic restore. The main candidate listens for existing changed events and defers refresh while a modal or operation is active. Native second-window verifier checks commit exactly once and unbound refusal despite saved metadata. Production hotkey remains V5. Settings, full V5 capture parser parity, native/manual visual review and runtime checks for this head remain pending.

### Shared preferences prototype checkpoint

Starting #186 3ec868e12acddbb4ec08ae33f5344f1b15e2cef1, central policy b37c5815ab8a2334ff14925a1b99b1d541c34fed, declared #169. Retain the existing Settings dialog and appearance selector, add language with next-boot semantics and a status message. Database management is disabled for blocked selection fixtures. No new visual tokens; family visual gate remains unverified. Prototype simulation does not claim actual persistence.

### Shared preferences draft implementation

Prototype checkpoint 493019914f0cdd5895cd110a01d9f84e0704721e precedes implementation. Reuse validated language/theme config calls and existing modal tokens; initialize before rendering, immediate appearance, language next boot, Settings reachable before selection. Native WebView journey changes and restores both preferences, verifies persistence and task snapshot unchanged. No new database config keys, no implicit reload, no shortcut/autostart/update/default-project parity claim. Production routing and manual visual qualification remain pending; runtime evidence for this head pending.

### Linux native verification follow-up

Starting #186 9152f1247b2162853a6216d36e7f406731dc4e02, central revision b37c5815ab8a2334ff14925a1b99b1d541c34fed. CI 47745020411 green; acceptance 47745020369 passed Windows and both macOS, Linux job 146384744550 aborted in Racket atomic mode without a flushed stage marker. Remove the immediate second navigation of newly created planning capture windows: the gated verifier opens the final URL directly and receives the returned native handle. Flush phase checkpoints before native transitions and preserve all original acceptance assertions. Do not treat this as a proven root cause or a pass. No platform skip/retry or dependency update. New full acceptance required; manual visual gate remains unverified.

### Exclusive recovery integration checkpoint

Starting 70480ade3db4d3b4c757318e1821ca14bb427026; policy 6abf76568fafb39d8c216b3ee7ad79a58e12dba7. Reuse #186 b1a49794 prototype (matching original baseline) and database/preferences components; retain current exclusive ownership, atomic capture, refresh queue and acceptance suites. State-aware validated activation now occurs in the planning page. The exclusive real-window verifier no longer preactivates. Candidate only; family visual standard unavailable, no visual signoff or production change. Further recovery-window journeys required.

### V6 About and update integration checkpoint

Starting bd31d08c7645026bf10dd0f1e4231117a658f0a5; central policy
6abf76568fafb39d8c216b3ee7ad79a58e12dba7; #169. Extend the existing
settings modal and prototype with About version, auto-check setting,
check/retry and fixed release-page handoff. No new geometry or design
tokens; use the existing dialog, labels, controls and status semantics.
Use the shared update-check coordinator and existing host-validated
RPC, not a second updater. The ordinary bound V6 startup checks
silently; dedicated acceptance URLs remain offline. The recovery
window exercises the preference and version even with no database.
No current-version download or install promise. Family visual standard
unavailable and visual qualification still required.

### Desktop behavior settings checkpoint

Starting 1df869151da6d9a8cc48c8953421a358a1d559f2; policy
a9186475adfbe13c6b646cd75e9d3b5bcec4ce1e; #169. Extend the existing
settings prototype/modal with close behavior, installed-build login
launch and focused shortcut recording, reset, disable. No new design
tokens. Show confirmed settings and report OS refusal, never a success
before persistence. Existing native host acquires new shortcut before
releasing the old one. Recovery verifier exercises close preference,
development autostart refusal and recording cancellation; legacy
native verifier also asserts the old working shortcut survives invalid
input. Actual installed autostart, hotkey trigger and visual review are
not proved by this test. Family design skill unavailable; draft only.


### Shortcut recorder keyboard navigation correction

Starting 8e398dae179e271d145c17b6da320a4f132741d8, central policy a9186475adfbe13c6b646cd75e9d3b5bcec4ce1e, #169.
Recording must not trap Tab/Shift+Tab: cancel recording and allow the
browser's normal focus traversal. Cancel also on blur or dialog close;
Escape while recording cancels recording instead of closing the modal.
No geometry/token change or OS shortcut behavior change. The prototype
simulates these transitions; production recovery acceptance exercises
actual event handlers. Family visual skill unavailable; native visual
qualification remains open.


### Cross-WebView focus follow-up

Starting 2b940bf89c0a78282546be0762aebcf9127c1473; policy a9186475adfbe13c6b646cd75e9d3b5bcec4ce1e. Windows recovery job
150047179422 failed the focus-loss cancellation assertion; Linux and both
macOS acceptance jobs passed. Require actual button focus on entry and
check activeElement during recording, cancelling the animation callback
when recording ends. This covers delayed/missing blur as a hypothesis,
not a proven native root cause. Verify real focus movement to an adjacent
enabled button and then cancellation; keep Escape/Tab/close/persistence
assertions. No visual geometry or tokens changed. Family visual review
remains unverified.
