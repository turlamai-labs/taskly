# Taskly

一款本地优先的跨平台规划工具，覆盖 macOS、Windows 和 Linux：收件箱、今天、计划中、随时、某天与已完成记录，支持领域、项目、开始/截止日期、每日/每周/每月重复和简短的每日回顾。一个 Racket 核心驱动单一第一方 glaze 宿主（web UI），附带面向 agent 的 CLI，数据就是你自己选定位置的单个本地 SQLite 文件。

[![release](https://img.shields.io/github/v/release/turlamai-labs/taskly)](https://github.com/turlamai-labs/taskly/releases/latest) ![platform](https://img.shields.io/badge/platform-macOS%20%7C%20Windows%20%7C%20Linux-lightgrey) ![built with](https://img.shields.io/badge/built%20with-Glaze-9333ea) [![CI](https://github.com/turlamai-labs/taskly/actions/workflows/ci.yml/badge.svg)](https://github.com/turlamai-labs/taskly/actions/workflows/ci.yml) [![License](https://img.shields.io/badge/license-BUSL--1.1-blue)](LICENSE)

[English](README.md) · **中文**

新版桌面源码统一使用 [Glaze](https://github.com/turlamai-labs/glaze)，负责类型化 RPC、原生 GLZ1 通信、窗口、托盘、热键和签名更新。SQLite 存储、排程、自然语言日期、校验、提醒判定与 CLI 共用一个 Racket CS 核心。桌面构建不依赖旧 RPC 框架。

| 桌面平台 | 宿主 |
|---|---|
| macOS 14+（Apple Silicon + Intel） | glaze web UI（WKWebView） |
| Windows 10+（x64） | glaze web UI（WebView2） |
| Linux（x64 + ARM64） | glaze web UI（WebKitGTK） |

移动端处于设计阶段、尚未交付：owner 于 2026-11-22/23 定线，移动端为平台原生 app（iOS/iPadOS 用 Swift，Android 启动时用 Kotlin），设计契约在 `design/`（[DESIGN.md](design/DESIGN.md)）。glaze 宿主不扩展到移动端，目前没有移动工程，也不承诺时间。

## 开始使用

开发预览，尚未开放付费购买。未来官方桌面版开售时再公布实际交付条款。 提供 macOS、Windows、Linux 桌面预览版。按发布附件标注选择系统与 CPU；移动端和手表端尚未交付。

[安装、首次使用、隐私与备份恢复](docs/USER-GUIDE.zh-CN.md) · [English](docs/USER-GUIDE.md)

## 功能

- **规划视图**——收件箱、今天、即将到来、随时、将来某天和已完成日志；项目按领域分组，任务有开始日期和截止日期；明暗主题跟随系统，中英双语实时切换。
- **自然语言快速添加**——输入 `standup @9am tomorrow` 或 `call +2d`，引擎解析出截止日期和提醒时间。
- **每日专注与回顾**——今天最多选三件要专注的事；回顾列出今天完成了什么、还有哪些到期、收件箱里还有什么没处理。
- **重复任务**——每天、每周或每月；完成一次后自动生成下一次，完成的记录保留在日志里。
- **任务详情**——备注、优先级、标签、子任务、链接和所属项目；所有更改即时保存，删除可以撤销。
- **提醒**——带截止日期的任务到了提醒时间，宿主会弹出系统通知。
- **单文件数据，位置由你选**——首次启动请你在自选文件夹创建数据库或打开已有数据库；不会静默指定默认位置。文件为 SQLite（WAL）。用内置的快照导出备份，或退出应用后再复制；云文件夹里的实时文件不是同步机制。格式文档：[DATA-FORMAT](shared/spec/DATA-FORMAT.md)。
- **面向 agent 的 CLI**——`racket racket/taskly/planning-cli.rkt METHOD 'JSON'`，JSON 输出稳定、退出码固定，与应用共用同一个 Racket 核心和同一个数据库。规格：[CLI-SPEC](shared/spec/CLI-SPEC.md)。

## 诚实差距

- **发布包暂不含独立 CLI 二进制**——CLI 目前从源码运行（见下节），打包分发在路线图上。
- **同一时间只有一个写入者**——对桌面应用正在用的数据库执行 CLI 命令前，先退出桌面应用。多个 agent 同时读写同一数据库、多台机器之间的同步已有设计（[SYNC-REVISIONS](shared/spec/SYNC-REVISIONS.md)），尚未交付。
- **不迁移 0.1.x–0.2.x 的数据库和备份**——请新建数据库重新录入，或先在旧版本导出。
- **macOS 发布签名**——当前 tag 发布工作流要求 Developer ID 签名及公证；本地开发构建可能使用 ad-hoc 签名。实际附件的可信状态以对应发布记录为准。
## 安装

到 [Releases](https://github.com/turlamai-labs/taskly/releases/latest) 下载你的版本：

| 平台 | 便携 zip | 安装器 |
|---|---|---|
| macOS Apple silicon | `taskly-<version>-macos-arm64.zip` | `taskly-<version>-macos-arm64.dmg` |
| macOS Intel | `taskly-<version>-macos-x64.zip` | `taskly-<version>-macos-x64.dmg` |
| Windows x64 | `taskly-<version>-windows-x64.zip` | `taskly-<version>-windows-x64.msi` |
| Windows ARM64 | 通过 Windows on ARM 的 x64 模拟运行 x64 包 | — |
| Linux x64 | `taskly-<version>-linux-x64.tar.gz` | `taskly-<version>-linux-amd64.deb` / `taskly-<version>-1-linux-x86_64.rpm` / `taskly-<version>-linux-x86_64.AppImage` / `taskly-<version>-linux-x64.flatpak` |
| Linux ARM64 | `taskly-<version>-linux-arm64.tar.gz` | `taskly-<version>-linux-arm64.deb` / `taskly-<version>-1-linux-aarch64.rpm` / `taskly-<version>-linux-aarch64.AppImage` / `taskly-<version>-linux-arm64.flatpak` |

每个版本都带 `SHA256SUMS` 清单和签名的 `update-manifest.json`（更新检查的 feed）。应用只做检查并打开发布页；安装由你手动完成（下载、对照 `SHA256SUMS` 校验、运行安装器或解压）。

当前 tag 发布工作流要求 Developer ID 签名、公证及验证。旧预览附件可能采用 ad-hoc 签名；请核查对应发布记录的可信状态。不要关闭系统防护；请校验发布文件并使用可信构建。安装后的 bundle 是 `/Applications/Taskly.app`。

Linux 需要 WebKitGTK 4.1 桌面运行时（解压后运行 `Taskly`；webview 引擎及其系统库是仅有的运行时依赖，其余全部内置）。

## 从源码使用 CLI

```bash
git clone https://github.com/turlamai-labs/taskly.git
cd taskly
raco pkg install --auto --no-docs https://github.com/turlamai-labs/glaze.git
racket racket/taskly/planning-cli.rkt init --db ~/tasks.sqlite
racket racket/taskly/planning-cli.rkt create '{"title":"买牛奶","project":null,"plan":{"schedule":"inbox","start":null,"deadline":null,"recurrence":"none","anchor":null}}' --db ~/tasks.sqlite
racket racket/taskly/planning-cli.rkt snapshot '{"day":"2026-12-22","view":"inbox","project":null}' --db ~/tasks.sqlite
```

不带 `--db` 时，规划方法使用桌面应用当前选中的数据库。请先退出桌面应用。

## 从源码构建

需要 Racket CS 9.3+、Node 22 / pnpm（web UI），以及对应桌面的 glaze 运行时依赖（Windows 用 WebView2，macOS 用 WKWebView，Linux 用 WebKitGTK 4.1）：

```bash
raco pkg install --auto --no-docs https://github.com/turlamai-labs/glaze.git
pnpm install && pnpm check && pnpm build   # web UI
raco glaze build --entry backend/main.rkt --name Taskly \
  --version "$(cat VERSION)" --identifier app.taskly.Taskly --out dist
racket scripts/acceptance/run-suites.rkt   # 当前平台完整产品验收证据
raco test racket/tests backend/tests       # 核心与宿主测试
```

## 架构

```
┌─────────────────────────────┐            ┌────────────────────────────┐
│ glaze 宿主（单一）           │            │ Racket CS 核心              │
│  web UI + 托盘/热键/         │◀── 类型化 ──▶│  存储 · 规划规则 · 校验 ·    │
│  自启动 · 提醒               │  RPC (GLZ1)│  备份 · 规划 CLI（同一核心）  │
│  内嵌 Racket CS 运行时        │            │                            │
└─────────────────────────────┘            └────────────────────────────┘
```

一套规格保证所有端一致：产品行为（[PRODUCT-SPEC](shared/spec/PRODUCT-SPEC.md)）、数据格式、CLI 契约、设计令牌、更新契约——都在 [shared/spec/](shared/spec/) 下。CI 在每次推送时运行核心、宿主和 web 测试以及仓库门禁；源码中的 `taskly-acceptance.rktd` 要求 Windows、macOS arm64/x64、Linux 分别通过业务契约、Glaze 构建、真实窗口旅程及签名更新验收（由 `scripts/acceptance/run-suites.rkt` 执行）。

## 反馈

Taskly 本地优先、无遥测，反馈统一走 [GitHub issues](https://github.com/turlamai-labs/taskly/issues)：[Bug 报告](https://github.com/turlamai-labs/taskly/issues/new?template=bug_report.md)和[功能请求](https://github.com/turlamai-labs/taskly/issues/new?template=feature_request.md)都有模板。设置 → 关于 里也有同一入口。

## 许可证

[BUSL-1.1](LICENSE)——源码可得；每个版本在其变更日转为 MIT（发布四年，最迟 2030-09-28）。
