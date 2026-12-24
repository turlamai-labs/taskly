# AGENTS.md

## 家族设计（必读入口）

- 设计/UI 任务先加载 `tlai-product`，必读 `references/policy.md` 与 `references/design-standard.md`（理念、决策规则、UI 验收）。技能缺失时读取 ZCode 真源：macOS/Linux `~/Sync/ZCode/skills/tlai-product/`；Windows `D:/ZCode/skills/tlai-product/`。无法读取须报告规范未核验，不凭记忆跳过。
- 家族规范管共性；本仓现有设计、行为与 token 真源管具体值和产品差异。例外记回原契约，不复制家族规则或新增数值表；已有界面按下一次相关切片渐进对齐。
- 改界面先改原型、落账后实现；按家族 UI 清单与本仓当前技术线的既有门禁验收，原型对照和真实交互证据都要保留；对外宣传使用验收后的实物截图。

## Current owner decision — 2026-11-18 quality-first

This is a **non-commercial development product**. The previous 2026-10 authorization, pricing, trial, Pro and Permit/Commerce rollout decisions are canceled. Do not implement or restore checkout, activation, subscription, paid feature gates, trial expiry or update-entitlement windows. Keep source licenses, release-signature verification, privacy protections and tested data migration intact. Focus only on real product functionality, cross-platform product parity (Glaze desktop; Apple native line per #168), recovery, clear bilingual READMEs and honest website status. Read the [current family policy](https://github.com/turlamai-labs/turlamai.github.io/blob/master/PORTFOLIO.md) before every development slice.

## Owner decision — 2026-12-03 Apple native line

Use Rivet + shared SwiftUI for iOS/iPadOS, then macOS after device and parity qualification; keep current Glaze desktop releases, and retain Glaze on Windows/Linux. Product planning improvements precede schema changes and broad UI porting. Reuse the core (`planning-session.rkt`, `planning-wire.rkt`) from mobile; never import the desktop signed updater into App Store bundles. Separate host dependencies, shared domain and data format. See ARCHITECTURE.md and #168. This is a development decision, not a supported-platform or release claim.

## Owner decision — 2026-12-13 storage and synchronization (#213)

The approved target has exactly two storage modes: Directory (ordinary local
or provider-synced folder) and Server (authenticated HTTPS to the shared
headless/embedded service, including Docker and Web/PWA). Ordinary local use
belongs to Directory; do not implement a third mode. One Racket business core
and one logical synchronization model; no raw live SQLite/WAL replication,
provider-specific sync integrations, or mandatory server/account. See
ARCHITECTURE.md for the technical boundary and #213 for the delivery queue.
Finish the current acceptance and release first; do not claim unimplemented
sync, mobile, browser or Docker support. Preserve #161's main-canvas design.

## Required policy discovery at each slice

Before starting the next bounded slice, refresh remote state safely and re-read
this root AGENTS file, the repository's canonical implementation handoff, and
the current [family delivery standard](https://github.com/turlamai-labs/turlamai.github.io/blob/master/docs/PRODUCT-STANDARD.md),
[documentation language policy](https://github.com/turlamai-labs/turlamai.github.io/blob/master/docs/DOCUMENTATION-LANGUAGES.md)
and [portfolio decisions](https://github.com/turlamai-labs/turlamai.github.io/blob/master/PORTFOLIO.md).
Follow the corresponding Chinese links when preferred; both public user paths
must express the same promises. Product-specific plans and technical protocol
owners remain in their owning repositories.

Record the repository starting SHA and the central-policy commit/revision
actually read in the PR or handoff. A link's presence is not an acknowledgement
that an agent has read it. Existing conversations and stale checkouts do not
receive policy updates automatically: refresh these inputs at slice boundaries.
Preserve other agents' dirty worktrees; use an isolated checkout when needed,
without stashing, resetting or overwriting their work. Missing/offline policy
inputs must be reported as unverified, not silently claimed current.

**Historical only — canceled by the 2026-11-18 decision above:** the desktop purchase/trial/update design in [PR #60](https://github.com/turlamai-labs/taskly/pull/60) and the split-Pro candidates it superseded are not to be implemented; nothing in a design document activates runtime restrictions or removes existing gates.


指引给 AI agent（及开发者）：如何理解、构建、运行、改动 Taskly。

## 这是什么

Taskly 是基于 Glaze 的本地规划应用（monorepo）：**一个 Racket 核心 + 一个 Glaze 宿主（web UI）+ 一个命令行**。核心实现任务模型、规划规则、SQLite 存储和备份；宿主与命令行都调用它。数据库同一时间只有一个写入者（本地租约）。

| 组件 | 技术 | 目录 | 验证 |
|---|---|---|---|
| 领域核心 + CLI | Racket CS 9.3 | `racket/taskly/`（+ `racket/tests/`） | `raco test racket/tests` |
| glaze 适配器 + 宿主 | Racket（glaze pin） | `backend/`（+ `backend/tests/`） | `raco test backend/tests`、真窗 verify |
| Web UI（唯一界面） | TypeScript + Vite | `apps/desktop/`（+ `packages/core/` 生成客户端） | `pnpm -r run check`、Node 测试、真窗旅程 |

`packages/core/src/rpc.ts` 由 `scripts/gen-rpc-types.py` 从 `glaze-schema.json` 生成，`glaze-schema.json` 由 `raco glaze schema write` 生成，**都不要手改**；`scripts/check-rpc-surface.py` 门禁路由/生成客户端/契约三者对齐。架构决策记录：`ARCHITECTURE.md`。桌面发现 Glaze 能力缺口直接提上游 issue/PR；独立 Apple 原生线按 #168 处理。

核心源码只有 `racket/taskly/planning-store.rkt` 一个模块执行 SQL；不要在其他模块里打开数据库。

## 快速命令

```bash
# 核心（任何平台）
raco test racket/tests backend/tests     # 核心与宿主测试
racket scripts/acceptance/run-suites.rkt  # 当前平台完整验收：契约、业务接口、glaze 构建、真窗旅程、更新
racket verify-planning-exclusive.rkt     # 真窗：外部写入、草稿保留、刷新（需图形会话；Linux CI 用 dbus+xvfb）
racket verify-planning-recovery.rkt      # 真窗：首次使用、快照导出与恢复
scripts/taskly.sh snapshot '{"day":"2026-12-22","view":"inbox","project":null}' --db tasks.sqlite   # dev CLI（Windows 用 scripts\taskly.cmd）

# UI / 适配器
pnpm install && pnpm -r run check && pnpm -r run build   # web UI 类型检查 + 构建
raco glaze schema write   # 重生成 glaze-schema.json（路由变更后）
python3 scripts/gen-rpc-types.py           # 重生成 packages/core/src/rpc.ts
raco glaze build --entry backend/main.rkt --name Taskly --version "$(cat VERSION)" --identifier app.taskly.Taskly --out dist

# 发布链
bash scripts/check-release-version.sh [tag]   # VERSION == product.rktd == version.rkt == info.rkt == package.json == tag；另核 CHANGELOG 段、build 号、更新 key id
scripts/make-update-manifest.sh v<ver> <dist-dir>   # 签名更新清单（Ed25519，需 OpenSSL 3）

# i18n / emoji 单源同步
scripts/sync-i18n.sh --check    # 校验 zh/en 键齐 + emoji.json 可解析
```

开始修改已有 checkout 前，必须先检查 `git status`，再以 fast-forward-only
方式更新 tracked remote。工作树非干净、分支已分叉或远端不可达时，保留现场并
报告，不得用 stash/reset/清理生成目录掩盖状态。记录本次工作的起始 commit。

`taskly-acceptance.rktd` 是可执行的完成定义，由 `scripts/acceptance/run-suites.rkt`
按平台执行（逐 suite 日志 + summary + evidence 校验）。Agent 不得通过删除
requirement、放宽断言或用 CLI 代替 GUI 行为来让变更变绿；required suite 只要
在声明平台未执行、超时、失败或没有生成本次运行的新证据，就不能称为完成。

发布 = 改 `VERSION` + `product.rktd` + `racket/taskly/version.rkt` + `racket/info.rkt` + `package.json` + `CHANGELOG.md`（同值）→ PR → CI 绿后合并 → 推 tag `v*`，release.yml 自动打包三平台 + SHA256SUMS + 签名 update manifest。

## 实现路由（agent 按任务读真源）

- **实现界面**：以 `design/prototype/planning.html` 为准——对照 HTML/CSS/JS 与实物截图验收，不依赖散文复述。行为拿不准时以 `shared/spec/PRODUCT-SPEC.md` §13 为准，不要从 JS 反推契约。
- **Token/几何值**：唯一真源 = `design/prototype/shared.css`；web UI 由 `apps/desktop/src/planning.ts` 直接 `import` `shared.css` + `planning.css` 单源引用。改值 = 只改 shared.css。
- **行为契约**：`shared/spec/PRODUCT-SPEC.md` §13（规划产品）与 §6 场景表；视觉语义 = `shared/spec/DESIGN-TOKENS.md`。
- **动共享层**（spec/prototype/scripts/taskly-acceptance.rktd）先 issue 声明，契约与实现同 commit 落账。

## 契约文档（改任何行为前必读，改动必须同步契约）

| 文档 | 内容 |
|---|---|
| `shared/spec/DATA-FORMAT.md` | 文件位置、SQLite schema（user_version 7，含修订表）、备份 JSON v2、快照、独占租约、config.ini |
| `shared/spec/SYNC-REVISIONS.md` | 修订格式、冲突规则、目录交换、会话/wire/CLI 三个入口 |
| `shared/spec/CLI-SPEC.md` | 命令行：方法、JSON 字段、plan 枚举、退出码 0/1/2/4、快速添加语法 |
| `shared/spec/PRODUCT-SPEC.md` | 视图/排程规则/重复/专注与回顾、宿主行为、真窗验收 |
| `shared/spec/SYNC-REVISIONS.md` | 多设备同步的修订/发件箱模型（#213，进行中） |
| `shared/spec/DESIGN-TOKENS.md` | 色板、emoji/颜色选择器契约 |
| `shared/spec/UPDATE.md` | 更新清单格式、Ed25519 签名、逐平台更新器状态 |
| `shared/i18n/{zh,en}.json` | 宿主托盘文案；web UI 文案在各自源码的 `tr()` 调用里 |
| `shared/emoji.json` | 项目图标 emoji 单源 |

## 改动契约（不要破坏）

- **CLI JSON**：`planning-wire.rkt` 的 `shape` 要求字段精确匹配——改请求/响应字段 → 同步 `CLI-SPEC.md` + `planning-cli-test.rkt` + `planning-wire-test.rkt`；错误走 stderr `{"ok":false,"error":…,"exitCode":N}`
- **DB schema**：改表必须 bump `user_version` + 更新 DATA-FORMAT.md + `planning-store-test.rkt`；没有迁移路径，直接改 schema 即可（无用户）
- **RPC 契约**：改 `backend/main.rkt` 的路由 → `raco glaze schema write` + `scripts/gen-rpc-types.py` 重生成客户端与基线 → `scripts/check-rpc-surface.py` 与 `raco glaze schema check --json` 门禁
- **独占访问**：任何新的数据库入口都要经 `open-planning-session`（先取租约，再查 sidecar，再开 SQLite）；不要绕过它直接 `sqlite3-connect`
- **提醒**：宿主拥有唯一的提醒定时器并负责 ack；页面不得轮询或 ack；权限拒绝/传输失败不得崩溃或重复重试
- **`~/.taskly/` 路径约定**：`planning-selection.json` 与 `planning-locks/` 都在这里，GUI 与 CLI 共用

## 项目结构

```
taskly/
├── racket/taskly/      Racket CS 核心：planning（模型/规则）· planning-store（唯一 SQL）· planning-session · planning-wire（JSON DTO）
│                       planning-cli · planning-backup · planning-snapshot-file · planning-lease · planning-manager · planning-startup
│                       sync（修订捕获与交换：sync / sync-journal / sync-revisions / sync-directory）· updater · version · date-parser · config · paths
├── racket/tests/       核心测试（raco test racket/tests）
├── backend/            glaze 宿主：main（路由/tray/hotkey/提醒定时器）· business-api · planning-candidate（独占 worker）· tests
├── apps/desktop/       唯一 web UI（Vite + TS；planning 工作区、详情、项目、设置、数据库管理、e2e harness）
├── packages/core/      生成客户端 rpc.ts + 规划客户端 + 双传输 bridge（native GLZ1 / HTTP fetch+SSE）
├── shared/
│   ├── spec/           契约文档（PRODUCT · DATA-FORMAT · CLI · SYNC-REVISIONS · DESIGN-TOKENS · UPDATE）
│   ├── i18n/           宿主托盘文案 zh/en
│   └── emoji.json      项目图标单源
├── scripts/            taskly.sh/.cmd · sync-i18n.sh · gen-rpc-types.py · check-rpc-surface.py · check-release-version.sh · make-update-manifest.sh · update-keys.sh · acceptance/run-suites.rkt
├── flatpak/            Linux Flatpak 打包（glaze payload）
├── site/               GitHub Pages 站点（taskly.jrtx.site，pages.yml 部署）
├── docs/               用户文档（USER-GUIDE 等 .md）
├── .github/workflows/  ci.yml（核心·宿主·前端·三平台包冒烟）· acceptance.yml（三平台真窗全 suites）· release.yml（三平台打包+签名清单）
├── VERSION + product.rktd + racket/taskly/version.rkt + package.json  版本同源（发版前必须同值）
├── taskly-acceptance.rktd  可执行验收契约（run-suites.rkt 执行）
├── verify-planning-*.rkt    真窗验收脚本
├── ARCHITECTURE.md     架构决策记录
└── CHANGELOG.md        发布说明来源（release 说明自动提取对应版本段）
```

## 常见任务指引

- **改规划规则**（视图、排程、重复、专注）：改 `racket/taskly/planning.rkt` + `planning-store.rkt` + 同步 `shared/spec/`，跑 `raco test racket/tests`；UI 侧只改展示层
- **加 CLI 方法**：`planning-wire.rkt` 的 `planning-rpc/json` 加分支 → `planning-cli.rkt` 的 `planning-methods` 加名字 → 补 `CLI-SPEC.md` 与测试
- **加 RPC**：`backend/main.rkt` 加 typed 路由 → `raco glaze schema write` + `gen-rpc-types.py` → 门禁绿 → UI 经 `packages/core` 调用
- **Web UI**：`apps/desktop/src/`（planning 工作区 + 详情草稿 Save/Cancel）；真窗验收 `verify-planning-*.rkt`
- **改文案**：web UI 文案在源码的 `tr('中文','English')`；托盘文案改 `shared/i18n/`（`sync-i18n.sh --check`）；项目图标改 `shared/emoji.json`
- **发版**：见「快速命令」发布链；Glaze 桌面 pin 跨 ci/acceptance/release 对齐，Apple 原生依赖独立维护；修改依赖后重新执行对应完整验收。

## 组合定位（Portfolio placement）

本产品目前是 **2026-11-18 质量与交付优先的非收费开发项目**。不重新引入旧版价格、购买、试用、Pro 或 Permit/Commerce 门禁；保持现行源码许可与更新签名安全。当前权威为 [产品组合策略](https://github.com/turlamai-labs/turlamai.github.io/blob/master/PORTFOLIO.zh-CN.md)，不是已经删除的产品定价文件。

## Documentation languages

Public default documentation is English; maintain complete Chinese user paths in `*.zh-CN.md`, with reciprocal links. Update both languages when prices, quotas, installation, recovery, privacy or supported platforms change. API/protocol identifiers and commands remain unchanged; do not maintain a second normative protocol or implementation. Follow the [family language policy](https://github.com/turlamai-labs/turlamai.github.io/blob/master/docs/DOCUMENTATION-LANGUAGES.md). Existing internal notes are not a claim that every document is bilingual.

## Public product documentation

The paired `docs/USER-GUIDE.md` / `docs/USER-GUIDE.zh-CN.md` own the public installation, first-use, data/recovery, privacy and availability path. Keep the homepage and both README entry points aligned with them when behavior changes. Detailed technical contracts and the current implementation queue retain their existing owners. Do not publish target prices, a purchase link or a ready/secure/platform claim before its release evidence exists.
