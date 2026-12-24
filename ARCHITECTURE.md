# Taskly Architecture — Shared Racket Core, Glaze Desktop and Apple Native

> Status: **Mainline** — the glaze rewrite (issue #141) is the product line
> (single `main` branch); one glaze host (web UI + thin native
> capabilities) ships on all three desktop platforms from it. The migration
> history lives in git (the pre-rewrite native line ends at commit
> `51c9c1c`; the three-native-host line ends with the glaze rewrite).

## Owner decision — 2026-12-03 (#168)

Apple native delivery uses Rivet + SwiftUI for iOS/iPadOS, then macOS after device qualification and parity. Existing Glaze macOS remains the released line until that gate; Windows and Linux retain Glaze. Both presentation lines consume the same Racket domain functions, DTOs and SQLite format. No cross-framework dependency in either host. Mobile imports the planning core (`planning-session.rkt`, `planning-wire.rkt`) without the desktop updater. App Store builds must not include desktop executable-download/update machinery. Rivet mobile is experimental: simulator RPC evidence exists; Taskly database round trips, physical device signing, offline operation, launch latency and App Store qualification remain open. Do not advertise mobile support yet.

Product evolution precedes large UI porting: specify Inbox, start versus deadline, deferred/Someday tasks and recurring tasks before any schema change; keep the data and CLI contracts in `shared/spec/` in step with the code. Share SwiftUI components among Apple platforms, adapt navigation to size class, retain separate Glaze presentation for non-Apple desktops. No raw active WAL file synchronization; coordinated launch does not imply realtime sync.

## Owner decision — 2026-12-13: Directory and Server (#213)

This is the approved **target architecture**, not a shipped synchronization
or deployment feature. Finish the current desktop release without adding
new schema or release scope. The existing local-file behavior remains
until a tested migration to Directory mode.

Only two user-facing storage modes:

| Mode | User chooses | Storage and transport |
|---|---|---|
| Directory | Ordinary local folder or provider-backed folder | Private local transactional SQLite store; portable workspace data and immutable change batches in the chosen directory |
| Server | Authenticated Taskly Server URL | Host-owned transactional SQLite store; same logical business/sync protocol over HTTPS |

Ordinary local use is Directory mode, not a third mode. Cloud-file
providers (e.g. iCloud Drive, OneDrive, Dropbox, Syncthing) transfer files
outside Taskly; no provider-specific sync engine or API integration.
Availability, sandbox permissions, placeholder files and refresh timing
differ by platform and require real qualification. Browser/PWA access
targets Server mode; no claim of universal browser directory access.

Share the Racket business core and logical sync model across both modes.
Directory publication must never replicate live SQLite, WAL, SHM, locks
or private device credentials. Each device publishes immutable,
independently identified operations and imports through validated local
transactions. Server mode may initially be online-only; offline
replication later uses the same logical operations. Server is the
authoritative service in that mode, not a separate sync implementation.
SSE is an invalidation hint; missed notifications cannot lose changes.

Before implementation, establish stable workspace/entity/device/operation
identities, causal revisions, durable transactional outbox, idempotency,
tombstones, recoverable conflicts, and snapshot/rejoin semantics. Integer
SQLite row IDs and process-local generation tokens are not global
identities. Do not silently resolve concurrent edits by last writer or
wall-clock time. Do not mix independent Directory and Server histories
for the same workspace without explicit, verified transfer. Define
provider trust, encryption/key handling and tamper/corruption recovery
before release. Retain existing verified backup and migration semantics.

Taskly Server is a host-neutral service using the same core, embeddable
on desktop or independently headless (including Docker on amd64/arm64).
The existing Web UI may be reused with a browser capability adapter.
Server HTTP routes must allowlist business operations, authenticate and
authorize access, protect sessions, and use HTTPS for remote access.
Never expose desktop filesystem/picker, update, OS or E2E endpoints.
The current desktop HTTP development adapter is **not** this server.
No mandatory account, Docker, official cloud, proprietary provider,
network penetration service, microservices or additional database engine.

Implementation order: current release, logical protocol and simulated
replicas, Directory adapter, secure headless Server + Web + Docker,
then native/mobile/PWA and remote CLI/Agent qualification. No separate
mandatory startup page (#161); extend the existing main-canvas data
selection flow when implementation is ready. #213 owns the new queue;
#168 still owns Apple native delivery. Do not claim support before
runtime, security, recovery and platform acceptance.

## Decision (desktop baseline)

Taskly converged from three duplicated application implementations toward
one Racket application core connected to a single Glaze host through
Glaze's typed routes and event bus. A persistent business worker owns SQLite
connections and updater lifetimes; no secondary RPC transport is used.

The product rule is:

> Share product behavior; keep platform behavior in one thin host.

Racket owns behavior that must be identical everywhere. The web UI owns
presentation; the glaze adapter owns the small set of OS capabilities a
browser page cannot reach (native pickers, tray, global hotkey, autostart,
notifications). The command line calls the same Racket core directly.

## Ownership boundary

| Concern | Owner |
|---|---|
| SQLite schema, queries, backups, snapshots | Racket core |
| config and DB path resolution | Racket core |
| validation, date parsing, filtering | Racket core |
| reminder eligibility, startup summary, session de-duplication and handoff state | Racket core |
| task/list state transitions | Racket core |
| CLI semantics and exit classification | Racket core |
| RPC/state/events contract, typed DTO schema | Glaze (`glaze-schema.json`) |
| Racket CS embedding/lifecycle, typed routes, GLZ1 transport | glaze adapter (`backend/`) |
| view composition, drafts, autosave, undo staging | web UI (`apps/desktop/`) |
| IME, keyboard, accessibility | web platform (single host, all OSes) |
| file dialogs, tray, global hotkey, autostart, reminder timer | glaze thin host (`backend/`) |
| signing/package/update integration | glaze build + release tooling (compatible schema-1 feed) |

## Target data flow

```text
DOM event (real user or acceptance harness)
    │
    ▼
Production handler (apps/desktop/src/main.ts …)
    │
    ▼
Store (snapshot + staged delete + preview generation)
    │
    ▼
Generated typed client (packages/core/src/rpc.ts)
    │  native GLZ1 carrier ── or ── HTTP fetch (dev adapter)
    ▼
glaze typed route (backend/main.rkt, 1:1 glaze-schema.json)
    │
    ▼
Persistent business worker → native Racket Taskly service
    │
    ├── validation / date / commands
    ├── planning store (SQLite, user_version 7, revisions inside)
    └── state + domain events (`changed` publish)
    │
    ▼
Glaze JSON response / event bus (GLZ1 push or SSE)
    │
    ▼
Store refresh → render (search stays owner; drafts survive)
```

UI code must not contain a second implementation of Taskly business rules.
The engine is unchanged by the host rewrite: same RPC surface, same data
format, same CLI.

## The glaze host

Production transport is the native GLZ1 carrier on the controlled
`glaze://` origin — no loopback TCP port exists. `TASKLY_TRANSPORT=http`
selects the explicit dev/CI adapter (loopback server, token-guarded, SSE
push at `/glaze/events`); the packaged CI smoke and the real-window
verifier exercise it.

The packaged binary embeds Racket CS through `raco exe`/glaze build: the
engine backend is a **static** require of the adapter so the distribution
contains every module (a runtime `dynamic-require` cannot resolve source
paths inside a packaged tree). The thin host adds tray, a global hotkey
that brings the main window forward, OS autostart (installed-build
guarded), the reminder timer and close-to-tray.

Historical note: the pre-rewrite Windows section diagrammed a reversible
C#/WinUI backend boundary (`ITasklyBackend`, `UseRivetBackend=true`); that
implementation no longer exists. What still holds from it: the release
target is **not** a hidden Racket child process — Racket CS lives in the
Taskly process on every platform.

## Repository layout

```text
taskly/
├── racket/
│   ├── taskly/
│   │   ├── planning.rkt          # task plan model, schedule rules, recurrence, focus
│   │   ├── planning-store.rkt    # the only module that issues SQL
│   │   ├── planning-session.rkt  # one bound database: commands, undo, reminders
│   │   ├── planning-wire.rkt     # JSON DTOs and the transport-neutral RPC handler
│   │   ├── planning-cli.rkt      # command line (runnable module)
│   │   ├── planning-backup.rkt   # backup JSON v2 export/import
│   │   ├── planning-snapshot-file.rkt  # VACUUM INTO snapshots, new-database and recovery
│   │   ├── planning-lease.rkt    # exclusive local lease per database
│   │   ├── planning-manager.rkt  # startup discovery, activate, recover
│   │   ├── planning-startup.rkt  # first-run / selection states
│   │   ├── planning-selection-file.rkt  # ~/.taskly/planning-selection.json
│   │   ├── sync-*.rkt            # revision/outbox store for #213 (in progress)
│   │   ├── model.rkt errors.rkt clock.rkt paths.rkt config.rkt validation.rkt
│   │   ├── date-parser.rkt       # @time / +N expressions for quick add
│   │   ├── reminder.rkt          # reminder decisions and acknowledgement state
│   │   ├── updater.rkt           # update feed client (shared/spec/UPDATE.md)
│   │   └── version.rkt
│   └── tests/                    # raco test racket/tests
├── backend/           # glaze host: typed routes, exclusive planning worker, tray/hotkey/reminder timer, e2e gate
│   └── tests/         # host tests (headless, every platform)
├── apps/desktop/      # the single web UI (Vite + TS) + in-page acceptance harness
├── packages/core/     # generated rpc.ts + planning client + dual-transport bridge
├── shared/            # spec contracts, tray i18n, emoji
├── scripts/           # codegen, surface gates, release tooling, acceptance runner, dev CLI wrapper
├── assets/            # icons and branding
├── flatpak/           # Linux Flatpak packaging (glaze payload)
├── docs/              # user guides
├── site/              # GitHub Pages product site
├── product.rktd         # release identity metadata
├── glaze-schema.json  # canonical Glaze API contract
├── taskly-acceptance.rktd  # executable acceptance contract
└── verify-planning-*.rkt   # real-window journeys (exclusive worker, recovery)
```
## Compatibility invariants

There are no users of earlier formats, so the product does not carry
migration code. What a release must keep consistent:

- `PRAGMA user_version = 7`, `PRAGMA application_id = 1414744651` and the schema in `shared/spec/DATA-FORMAT.md`; revision exchange in `shared/spec/SYNC-REVISIONS.md`
- the backup JSON (`taskly-backup` version 2) and the snapshot procedure
- the planning CLI JSON and exit codes in `shared/spec/CLI-SPEC.md`
- the Glaze route surface (`glaze-schema.json`) and the generated client
- visual behavior measured against `design/prototype/`

## Framework dependency rule

Taskly is allowed to reveal missing framework capabilities. It is not
allowed to work around reusable host/runtime problems inside Taskly.

Glaze owns the typed API, native window lifecycle and desktop integration.
Waybill is the intended shared artifact transfer and verification layer;
Glaze owns the managed update lifecycle and platform installation policy.
The deployed signed update feed remains compatible with the old client.
The desktop line now uses the Glaze managed updater and schema-1 signing helpers; the upstream branch is pinned pending qualification. Rivet is permitted solely in the separate Apple native composition, not the desktop distribution dependency closure.

Upstream gaps this rewrite drove, since closed: glaze#140 (Windows capture
vertical flip), glaze#141 (tray on-event dead parameter / left click /
TaskbarCreated), and — found on the packaged Windows build — glaze#173 /
#174 (console window and missing window icon) and glaze#175
(`--replace-upgrade-code`, taking over another installer family). Remaining
framework/product gaps include richer typed remote errors/diagnostics and
production crash/lifecycle instrumentation.

The former transport and native clients are historical implementations, not
supported product paths. `packages/core/src/rpc.ts` is generated from the
Glaze schema baseline and is the single typed client.

## Migration safety

The host stays presentation-only: product behavior lives in the Racket
core. Do not build a general-purpose declarative UI toolkit before Taskly
needs one. If repeated UI patterns justify an abstraction later, extract
the smallest reusable primitive from real Taskly code.

Missing rivet/glaze capabilities surface as upstream issues/PRs against
`turlamai-labs/rivet` / `turlamai-labs/glaze` as product work hits them; the
historical backlog of taskly-driven framework work (and its resolution
record) is in git history and the upstream issue trackers.
### Desktop dependency isolation

The desktop source, build and release path uses Glaze exclusively for its
framework, while Racket owns the business core. CI checks the tracked desktop
source/configuration/tooling surfaces and installed Racket package inventory
for obsolete framework dependencies. The schema-1 signed manifest, existing
trust anchor and update identity remain compatible; migration is not a reason
to rotate signing keys. The separate, unshipped Apple native decision above
is not a desktop dependency and is outside the desktop guard's scope.
