# Taskly

A local-first planning tool for macOS, Windows and Linux — Inbox, Today,
Upcoming, Anytime, Someday and a Logbook, with areas, projects, start
and deadline dates, daily/weekly/monthly repetition and a short daily
review. One Racket core drives a single first-party glaze host (web UI)
on every desktop, an agent-facing CLI, and a single local SQLite file
you choose.

[![release](https://img.shields.io/github/v/release/turlamai-labs/taskly)](https://github.com/turlamai-labs/taskly/releases/latest) ![platform](https://img.shields.io/badge/platform-macOS%20%7C%20Windows%20%7C%20Linux-lightgrey) ![built with](https://img.shields.io/badge/built%20with-Glaze-9333ea) [![CI](https://github.com/turlamai-labs/taskly/actions/workflows/ci.yml/badge.svg)](https://github.com/turlamai-labs/taskly/actions/workflows/ci.yml) [![License](https://img.shields.io/badge/license-BUSL--1.1-blue)](LICENSE)

**English** · [中文](README.zh-CN.md)

The new desktop source line uses [Glaze](https://github.com/turlamai-labs/glaze)
for typed RPC, native GLZ1 transport, windows, tray, hotkeys and signed
updates. SQLite storage, scheduling, natural-language dates, validation,
reminder decisions and the CLI live in one Racket CS core. The desktop
build does not require the former RPC framework.

| Desktop | Host |
|---|---|
| macOS 14+ (Apple Silicon) | glaze web UI (WKWebView) |
| Windows 10+ (x64) | glaze web UI (WebView2) |
| Linux (x64 + ARM64) | glaze web UI (WebKitGTK) |

Mobile is designed, not delivered: the owner decision of 2026-11-22/23
sets the mobile surface as a platform-native app (Swift for iOS/iPadOS,
Kotlin for Android when it starts) with design contracts under
`design/` ([DESIGN.md](design/DESIGN.md)). The glaze host does not extend
to mobile, no mobile project exists yet, and no date is promised.

## Start here

Development preview; no paid checkout is open. A future official desktop purchase will be announced with its delivered terms. Desktop previews for macOS, Windows and Linux. Select the OS and CPU shown on the release asset; mobile and watch applications are not delivered products.

[Installation, first use, privacy, backup and recovery](docs/USER-GUIDE.md) · [简体中文](docs/USER-GUIDE.zh-CN.md)

## Features

- **Planning views** — Inbox, Today, Upcoming, Anytime, Someday and a
  Logbook, with projects grouped by areas, start and deadline dates, and
  light/dark that follows the system. Bilingual zh/en with live switch.
- **Quick add with natural-language dates** — type `standup @9am tomorrow`
  or `call +2d`; the engine parses the deadline and reminder time.
- **Daily focus and review** — pick up to three tasks for today; the
  review lists what was completed today, what is still due and what is
  waiting in the Inbox.
- **Repeating tasks** — daily, weekly or monthly; completing an occurrence
  creates the next one and keeps the completed one in the Logbook.
- **Task details** — notes, priority, tags, subtasks, URL and project;
  every change saves immediately. Deleting a task can be undone.
- **Reminders** — the host shows a notification at the reminder time of a
  task with a deadline.
- **One data file, where you choose** — first launch asks you to create a
  database in a folder of your choice or open an existing one; no default
  location is assigned silently. The file is SQLite (WAL). Back it up with
  the built-in snapshot export or after closing the app; a live file in a
  cloud folder is not synchronisation. The format is documented:
  [DATA-FORMAT](shared/spec/DATA-FORMAT.md).
- **Agent-facing CLI** — `racket racket/taskly/planning-cli.rkt METHOD
  'JSON'` with stable JSON output and fixed exit codes. It uses the same
  Racket core and the same database as the app. Spec:
  [CLI-SPEC](shared/spec/CLI-SPEC.md).
- **Online updates (all platforms)** — silent check at launch (at most
  once every 4 hours, toggleable) plus a manual check in Settings → About;
  the backend verifies the signed
  [update manifest](shared/spec/UPDATE.md) (Ed25519). When a newer version
  exists the app says so and opens the releases page — the current desktop
  host does not download or install in place.

## Honest gaps

- **The release packages don't include a standalone CLI binary yet** —
  the CLI runs from a source checkout (see below); a packaged CLI
  distribution is on the roadmap.
- **One writer at a time** — close the desktop app before running a CLI
  command against its database. Several agents reading or writing the same
  database at once, and synchronisation between machines, are designed
  ([SYNC-REVISIONS](shared/spec/SYNC-REVISIONS.md)) but not delivered.
- **No migration from 0.1.x–0.2.x databases or backups** — create a new
  database and re-enter data, or export from the old version first.
- **macOS release signing** — the current tag-release workflow requires Developer ID signing and notarization; local development builds may be ad-hoc signed. Check the published release's trust status for the actual artifact.

## Install

Grab your build from the [product page](https://taskly.jrtx.site/), which serves
installers through `dl.jrtx.site` ([GitHub Releases](https://github.com/turlamai-labs/taskly/releases/latest) is the fallback and
carries the release notes):
The installed app is branded **Taskly**; lowercase `taskly` remains the
CLI/package filename slug and does not change download URLs or data paths.

| Platform | Portable zip | Installer |
|---|---|---|
| macOS Apple silicon | `taskly-<version>-macos-arm64.zip` | `taskly-<version>-macos-arm64.dmg` |
| Windows x64 | `taskly-<version>-windows-x64.zip` | `taskly-<version>-windows-x64.msi` |
| Windows ARM64 | runs the x64 build via Windows on ARM's x64 emulation | — |
| Linux x64 | `taskly-<version>-linux-x64.tar.gz` | `taskly-<version>-linux-amd64.deb` / `taskly-<version>-1-linux-x86_64.rpm` / `taskly-<version>-linux-x86_64.AppImage` / `taskly-<version>-linux-x64.flatpak` |
| Linux ARM64 | `taskly-<version>-linux-arm64.tar.gz` | `taskly-<version>-linux-arm64.deb` / `taskly-<version>-1-linux-aarch64.rpm` / `taskly-<version>-linux-aarch64.AppImage` / `taskly-<version>-linux-arm64.flatpak` |

Every release carries a `SHA256SUMS` manifest and a signed
`update-manifest.json` — the update checker's feed. The app checks it
and opens the releases page; installing is manual (download, verify
against `SHA256SUMS`, run the installer or unpack the archive).

The current tag-release workflow requires Developer ID signing, notarization and verification. Older preview artifacts may be ad-hoc signed; consult the release's trust status. Do not disable system-wide protections. Verify the release checksum and use a trusted build; the installed bundle is `/Applications/Taskly.app`.

Linux needs a WebKitGTK 4.1 desktop runtime (unpack the tarball and run
`Taskly`; the webview engine and its system libraries are the only
runtime dependencies — everything else is bundled).

## CLI from source

```bash
git clone https://github.com/turlamai-labs/taskly.git
cd taskly
raco pkg install --auto --no-docs https://github.com/turlamai-labs/glaze.git
racket racket/taskly/planning-cli.rkt init --db ~/tasks.sqlite
racket racket/taskly/planning-cli.rkt create '{"title":"Buy milk","project":null,"plan":{"schedule":"inbox","start":null,"deadline":null,"recurrence":"none","anchor":null}}' --db ~/tasks.sqlite
racket racket/taskly/planning-cli.rkt snapshot '{"day":"2026-12-22","view":"inbox","project":null}' --db ~/tasks.sqlite
```

Without `--db`, planning methods use the database the desktop app has
selected. Close the desktop app first.

## Building from source

Racket CS 9.3+ plus Node 22 / pnpm (web UI) and the glaze runtime deps of
your desktop (WebView2 on Windows, WKWebView on macOS, WebKitGTK 4.1 on
Linux):

```bash
raco pkg install --auto --no-docs https://github.com/turlamai-labs/glaze.git
pnpm install && pnpm check && pnpm build   # web UI
raco glaze build --entry backend/main.rkt --name Taskly \
  --version "$(cat VERSION)" --identifier app.taskly.Taskly --out dist
racket scripts/acceptance/run-suites.rkt   # full current-platform evidence
raco test racket/tests backend/tests       # core and host tests
```

## Architecture

```
┌─────────────────────────────┐            ┌────────────────────────────┐
│ glaze host (single)         │            │ Racket CS core             │
│  web UI + tray/hotkey/      │◀── typed ──▶│  store · planning rules ·  │
│  autostart · reminders      │  RPC (GLZ1)│  validation · backup       │
│  embedded Racket CS runtime │            │  planning CLI (same core)  │
└─────────────────────────────┘            └────────────────────────────┘
```

One spec keeps every surface consistent: product behavior
([PRODUCT-SPEC](shared/spec/PRODUCT-SPEC.md)), data format, CLI contract,
design tokens, and the update contract — all under
[shared/spec/](shared/spec/). CI runs the core, host and web tests and the
repository gates on every push. The source-controlled
`taskly-acceptance.rktd` requires the business contract, Glaze build,
real-window journeys and signed-update evidence on Windows, macOS
arm64 and Linux (executed by `scripts/acceptance/run-suites.rkt`).

## Feedback

Taskly is offline-first and ships no telemetry —
[GitHub issues](https://github.com/turlamai-labs/taskly/issues) are the
feedback channel, with templates for both
[bug reports](https://github.com/turlamai-labs/taskly/issues/new?template=bug_report.md)
and
[feature requests](https://github.com/turlamai-labs/taskly/issues/new?template=feature_request.md).
The About group in Settings links to the same tracker on every platform.

## License

[BUSL-1.1](LICENSE) — source-available; each version converts to MIT on its change date (four years after release, all by 2030-09-28).
