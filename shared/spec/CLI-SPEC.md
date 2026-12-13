# Taskly CLI Specification (Contract)

> Stable agent-facing interface. Every platform binary is dual-mode:
> **any** argument at launch routes to the CLI (the GUI toolkit is never
> initialized); no arguments opens the GUI. Command output and exit codes
> are identical across platforms — enforced by golden-output tests in CI
> (`shared/cli-golden/`; the case count lives in `cases.json` and only
> grows — canonical implementation
> `racket/taskly/cli.rkt`, the M6 Racket CLI).

```
taskly <subcommand> [options] [--json] [--db PATH] [--quiet]
```

- `--json` machine-readable output (stdout only; errors as JSON on stderr)
- `--db PATH` overrides DB resolution
- `--quiet` / `-q` minimal output (usually just the id)
- DB resolution: `--db` → config `last-db-path` → `~/.taskly/tasks.db`;
  unopenable → error, exit 4.
- Response-file expansion is disabled (`@10am` must never read a file).

## Exit codes

| Code | Meaning | Triggers |
|---|---|---|
| 0 | success (including `rm` of an already-missing id) | |
| 1 | generic error | unknown exceptions; install/uninstall failures |
| 2 | validation failure | bad `--view` / `--status` / `--color`; unparseable `--due`; text/name too long or empty |
| 3 | not found | `--list` name miss; `add` with no lists; `update`/`done`/`undone` unknown id |
| 4 | database error | cannot open; SQLite error |

Error JSON on **stderr**, 2-space indented, always:
`{"ok": false, "error": "<message>", "exitCode": <code>}`

Success JSON on **stdout**, 2-space indented, null fields omitted
(`WhenWritingNull`), fixed field order.

## Task / list JSON shapes

```json
{ "id": 1, "listId": 1, "listName": "工作", "text": "买牛奶", "completed": false,
  "dueDate": "2026-09-16", "dueTime": "10:00", "notes": null, "createdAt": "..." }
{ "id": 1, "name": "工作", "icon": "📋", "color": -16745729, "pendingCount": 3 }
```

Human-readable (non-`--json`) task row: `%5d  [x| ]  text  🗓 dueDate[ dueTime]`;
empty result prints `(no tasks)` (suppressed when `--quiet`).
List row: `%5d  icon name  (pendingCount)`.

## Subcommands

### list
Default: all incomplete.
- `--list ID|NAME` — numeric → id; otherwise **case-sensitive exact** name
  match; miss → exit 3 with `List not found by name: "<list>"`. Takes
  precedence over `--view` when both given.
- `--view today|planned|scheduled|all|completed` (case-insensitive;
  `scheduled` = `planned`; default `all`; anything else → exit 2).
- `--status all|incomplete|open|pending|completed|done` (default
  `incomplete`; `all` and `completed` **both** map to "include completed,
  completed sinks to bottom"; default/others → incomplete only).
- `--limit N` (default 1000).
- `completed` view always `completed = 1`, no ORDER BY.
- Sorting: today `id DESC`; planned `due_date ASC`; all/list `id DESC`
  (completed ASC first when included).

### lists
All lists with `pendingCount` (`COUNT(*) WHERE list_id=? AND completed=0`).

### add "<text>"
- `--list ID|NAME` (default: first list; none exists → exit 3,
  `No lists exist yet. Create one with `taskly mklist` first.`)
- `--due EXPR` (below), `--time HH:mm` (explicit `--time` overrides a time
  carried by `--due`), `--notes "..."`.
- `createdAt` = local ISO-8601 round-trip now. Text validation → exit 2.
- Output: the **stored** task (read back after insert, so `listName` is
  joined) / human row / quiet → id.

### update <ID>
Read-modify-write; unspecified fields unchanged. `--text --due --clear-due
--time --clear-time --list --notes --clear-notes`.
`--due` overwrites `dueTime` only when the expression carries a time (a pure
date keeps the existing time); `--clear-due` clears the date only. Unknown
id → exit 3. Outputs the **stored** task (read back after write, so
`listName` reflects the final list).

### done <ID> / undone <ID>
Idempotent `completed=1/0` (affected rows == 0 → exit 3). `--json` prints
the task; `--json --quiet` prints `{"ok":true,"id":N,"completed":bool}`.

### rm <ID>
`--json` prints `{"ok":true,"id":N,"deleted":bool}` regardless of `--quiet`;
exit 0 either way. Non-json: `Deleted task N` / `Task N did not exist`.

### search "<keyword>"
`text LIKE '%kw%'` — task text only, completed included, unsorted,
`--limit` default 100. Empty keyword → empty array.

### mklist "<name>"
`--icon <emoji>` `--color #RRGGBB|AARRGGBB|<int>`. Name validation → exit 2.
Color parsing: plain int → as-is; `#RRGGBB` → `0xFF000000|RGB`; 8-digit hex
→ as-is; anything else → exit 2. Null icon/color get defaults (📋 / system blue `0xFF007AFF`).
Output: list JSON / list row / quiet → id.

### rmlist <ID>
Cascade-delete tasks then the list; output like `rm` (`Deleted list N (and
its tasks)`); exit 0 either way.

### version
Release identity, no database access (works without `~/.taskly/`).
- Default: `Taskly <version>` on stdout, exit 0.
- `--json`: `{"version": "...", "channel": "stable", "platform":
  "macos|windows|linux", "architecture": "arm64|x64"}` — the same
  identity the update feed carries (`version.rkt`).

### check-update
Online update check over the signed feed (identical chain to the GUI:
manifest fetch → Ed25519 verify → semver/channel selection). **Network
access; no database access.**
- Default: up-to-date → `当前已是最新版本（<version>）`; available →
  `发现新版本：<available>（当前 <current>）` plus the pinned artifact URL
  on the next line; exit 0 both ways.
- `--json`: `{"updateAvailable": false, "currentVersion": "..."}` or
  `{"updateAvailable": true, "currentVersion": "...", "availableVersion":
  "...", "url": "..."}` (`url` omitted when absent).
- Manifest/verification/network failure → generic error, exit 1, the
  English internal message on stderr JSON (structural-error rule).
- Not golden-tested (network-bound); the error path is covered by
  `racket/tests/cli-update-test.rkt` against a closed local port.

### install-cli / uninstall-cli
- macOS/Linux: shell wrapper `#!/bin/sh\nexec "<exe>" "$@"` at
  `~/.local/bin/taskly` (chmod +x); if `~/.local/bin` is not on PATH, append
  an idempotent `# Added by Taskly` block to `~/.zshrc` (macOS) /
  `~/.bashrc` (Linux) and report NeedsShellRestart.
- Windows: copy self to `%LOCALAPPDATA%\Programs\Taskly\taskly.exe`, write
  `taskly.cmd` shim, add the dir to `HKCU\Environment\Path` (idempotent,
  REG_EXPAND_SZ) and broadcast `WM_SETTINGCHANGE`.
- Uninstall removes the artifacts; when nothing is installed, print
  `taskly command was not installed (nothing to remove).` to stderr and
  exit 1.

## `--due` expression grammar (ParseDue)

Pre-map bare words (case-insensitive): `today` → `+0d`, `tomorrow`/`tmw` →
`+1d`, `tonight` → `@20:00`.

Then DateParser:
1. Relative `+N{m|h|d|w|M}` — regex `^(\d*)([mhdwM])$`, digits optional
   (default 1), **case-sensitive** (`m` minutes, `M` = 30 days). Minutes/hours are elapsed durations; days/weeks/30-day months advance the local civil calendar while preserving wall-clock time across DST transitions.
2. `@time`: `now` | `H` | `H:MM` | `Ham` | `Hpm` | `H:MMam` | `H:MMpm`
   (am/pm any case; 12am→0, pm<12→+12; hour 0–23, min 0–59). Optional
   trailing modifier: `tomorrow`/`tmw`, or `sun..sat` = next such weekday
   (if today or past → next week). No modifier + time already past → tomorrow.
3. Absolute: `yyyy-MM-dd`, `yyyy/MM/dd`, `MM/dd/yyyy`, `dd/MM/yyyy` (tried in
   this order), year in [1900, 2100]; normalized to `yyyy-MM-dd`.
4. Relative results are full `yyyy-MM-dd HH:mm:ss`; absolute are `yyyy-MM-dd`.

Pure-date intent (`today/tomorrow/tmw`, `+Nd/+Nw/+NM`, a 10-char absolute
result) **clears dueTime**; `+Nm`/`+Nh`/`@…` keep it.

Unparseable → exit 2:
`Cannot parse date/time: "<due>". Supported: +10m, +2h, +1d, +1w, @10am, @10:30pm, today, tomorrow, yyyy-MM-dd`

## Golden CLI suite (shared fixture)

`shared/cli-golden/` pins identical argv → identical stdout/stderr/exit
code across platforms. `cases.json` declares the inputs; each case runs
against a **fresh** database seeded from `seed.sql` (or the case's `seed`
override, e.g. `seed-empty.sql`), so cases are independent. Expected
bytes live in `golden/<case>.{out,err,exit}`.

Comparison normalizes dynamic values in actual output first:

- ISO-8601 local timestamps → `{{now}}`; the OS-specific detail after
  `Cannot open database: <path>` is dropped — the contract pins the
  message prefix and exit code only
- today / tomorrow (`yyyy-MM-dd`) → `{{today}}` / `{{tomorrow}}`, but
  **only** for cases flagged `"dynamicDates": true` (those using relative
  `--due` expressions) — a static fixture date must never be rewritten
  when the calendar catches up with it
- the release version (repo `VERSION` file) → `{{version}}`, so the
  `version` case does not churn on every release bump; likewise the
  running host's platform/architecture → `{{platform}}` /
  `{{architecture}}` (same mapping the update manifests use), keeping the
  goldens portable across the three CI platforms

Each platform wraps the shared `runner.py` with its own binary path;
development runs it directly:
`python3 shared/cli-golden/runner.py --binary <binary>` (CI drives the
packaged app's CLI). Cases with `pre` commands build dynamic state
(e.g. a task due today) before the asserted command; pre output is
discarded but must exit 0. `install-cli` / `uninstall-cli` /
`check-update` are excluded (PATH/shell mutation and network access
respectively). After an intentional behavior change: fix the spec
first, run `python3 shared/cli-golden/runner.py --binary <binary>
--record`, review the diff against this spec, and commit the new
goldens in the same change.


## Explicit offline V6 planning namespace (development candidate)

`taskly planning help` describes the independent JSON interface. These
commands are **offline**: close the application and any other writer
before using them. A missing journal is not proof that another process
has closed its connection. Concurrent CLI/desktop access is not qualified.

Every non-help operation requires an explicit `--db PATH` or, for
DTO methods only, `--selection FILE`. There is no default database
resolution or configuration mutation. On success stdout
contains one JSON value and a newline (even without `--json`); failures
use the existing CLI stderr error envelope and exit codes. JSON objects
are semantic contracts, not fixed field-order V5 golden output.
`--quiet` and other legacy flags are not accepted by this namespace.

- `taskly planning init --db NEW.sqlite`: prepare verified empty V6.
- `taskly planning upgrade OLD.sqlite --db NEW.sqlite`: closed V5 source,
  non-destructive copy upgrade.
- `taskly planning recover BACKUP.sqlite --db NEW.sqlite`: standalone V6
  snapshot, non-overwriting recovery.
- `taskly planning export NEW.sqlite --db CURRENT.sqlite`: verified
  standalone snapshot of the explicit V6 database. The source is opened
  read-only and validated; export cannot migrate an incomplete checkpoint,
  overwrite an existing file (including the source), or bypass journal
  preflight. The source bytes are preserved.
  The four file operations return `{"status":"prepared"}` (export:
  `{"status":"exported"}`). They do not select a database.
- `taskly planning METHOD 'JSON_OBJECT' --db CURRENT.sqlite`: one shared
  planning-wire DTO request. Methods: snapshot, search, detail, create,
  save, complete, reopen, focus, create-project, update-project,
  delete-project, reorder, delete. The response is the exact
  planning-wire result, including explicit nulls and recurring successor
  IDs. All payload fields are checked by the shared dispatcher; no raw SQL,
  arbitrary file actions, reminder acknowledgement, or process-local undo.
  Snapshot, search and detail open SQLite in read-only mode, check physical
  integrity and live invariants, and never run checkpoint migration.
  Incomplete V6 checkpoints are rejected with database exit 4 rather than
  repaired by a read. The offline sidecar preflight still applies.

For example:

```sh
taskly planning init --db tasks-v6.sqlite
taskly planning create '{"title":"First task","project":null,"plan":{"schedule":"inbox","start":null,"deadline":null,"recurrence":"none","anchor":null}}' --db tasks-v6.sqlite
taskly planning snapshot '{"day":"2026-12-07","view":"inbox","project":null}' --db tasks-v6.sqlite
```

These are new explicit development commands, not a claim that the V5
`list/add/update/done/undone` flags and result contracts already work
against V6. Existing commands and their help/golden output remain unchanged.
Automatic resolution of the production-selected V6 database, legacy
CLI compatibility and live cross-process synchronization remain release
gates. Database lifecycle and DTO semantics are shared with DATA-FORMAT.

### Legacy read projection for explicit V6 files (candidate)

The offline `list`/`ls`, `lists`, and `search` commands accept an explicitly supplied standalone V6 database via `--db`. They retain the legacy output formatting, filters, limits, SQL LIKE search and deadline-only `today`/`planned` semantics; they are not aliases for the new planning views. Inbox tasks retain the existing nullable-project projection `listId: 0`, with no `listName`. A SQLite header version hint chooses the adapter without opening V5 files; the V6 adapter rejects sidecars, opens read-only, verifies the actual version, integrity and live invariants, and closes the connection after the command. No schema initialization or fallback to V5 for a recognized V6 file. Files with uncheckpointed schema versions are not supported offline. Legacy write commands not explicitly supported below remain guarded against V6; use the explicit planning namespace for other writes. No automatic selection routing or GUI concurrency qualification.

### Legacy completion and removal aliases for explicit V6 files (candidate)

Offline `done`, `undone`, and `rm` now accept an explicit prepared V6 `--db` path through the same sidecar preflight and planning session. The session serializes existence check, shared transactional mutation and legacy stored-task read; no V5 mutation is used. `done` uses the local civil day and may create a recurring successor exactly once. Replayed completion is idempotent even after the successor was deleted; predecessor history stays locked, so `undone` returns validation exit 2 rather than duplicating the recurrence. Unknown done/undone ID returns exit 3; rm remains idempotent with `deleted: false` and exit 0 when missing. IDs must be positive JS-safe integers. Successful output retains the existing human/quiet/JSON shapes, including the original task rather than a successor; use the explicit planning complete method to obtain the successor ID. Other old writes, automatic V6 selection routing and concurrent GUI/CLI use remain unqualified.

### Legacy add/update aliases for explicit V6 files (candidate)

Offline `add` and `update` accept explicit prepared V6 `--db` with the existing argument parser and output formats. Creation is one shared V6 transaction including notes, deadline and reminder. As in V5, a specified list must resolve and the first project is the default when present; an empty V6 workspace instead accepts project-free Inbox capture. A legacy due date is a deadline, not a start date; adding a deadline to Inbox/Someday transitions to Anytime. Update retains existing start, recurrence, monthly anchor, completion history and richer detail fields, rejects deadlines preceding the existing start, and retains the time for pure-date updates. Unlike the old V5 clear-due quirk, removing an existing V6 deadline clears its associated reminder; a new or changed time without a deadline is rejected. An unchanged dormant migrated reminder time may be retained. No partial add on validation failure. The canonical product selection routes legacy aliases to V6 by default; an explicit --db overrides it. All selected-file operations use the shared offline lease and require the desktop to be closed.

### Legacy project aliases for explicit V6 files (candidate)

Offline `mklist` and `rmlist` accept explicit prepared V6 `--db` paths. `mklist` creates an unassigned-area project using the existing project transaction and name rule, supports legacy icon and color flags, and normalizes unsigned 32-bit ARGB to signed storage; invalid or nonintegral colors are rejected. Duplicate names within the unassigned area are rejected under V6 rules (database exit 4). Explicit `rmlist` retains the legacy destructive meaning: remove the project and all its tasks in one transaction with foreign keys enabled, clearing associated task plans, focus, order and project links. Surviving predecessor successor IDs remain historical tombstones; unrelated tasks are untouched. Missing valid positive ID returns deleted false and exit 0. This is intentionally distinct from the ordinary V6 GUI/DTO delete-project action, which retains tasks by detaching them. Legacy output forms are retained. All legacy database command names have explicit offline V6 adapters; automatic product-selected routing is defined below. Concurrent desktop/CLI use remains blocked by the shared exclusive lease and is not qualified.

### Explicit host selection (development candidate)

DTO methods also accept `--selection FILE` instead of `--db PATH`.
FILE is the existing host-owned V6 selection JSON, parsed using the same
reader as the desktop manager. It is read once per command; the resolved
file must exist, have a V6 header, pass the normal offline journal preflight
and the session's authoritative schema validation. A missing, malformed,
non-V6 or unavailable selection is database exit 4, with no fallback to
V5, the default database, or another selection. Neither selection metadata
nor configuration is changed. `--db` and `--selection` together are validation
exit 2. Legacy commands and init/upgrade/recover/export cannot use
`--selection`; those file operations still require explicit destinations.
Close the desktop and other writers before each command; selection is not
an interprocess lock, and changing the selection between invocations may
change the target. This is opt-in offline access, not automatic production
routing or qualified concurrent use.

### Opt-in local CLI coordination (integration candidate)

Setting `TASKLY_PLANNING_LEASE_ROOT` to the same absolute private local
directory used by a participating manager opts explicit V6 CLI access into
exclusive cooperative leases. The E2E-gated desktop planning adapter uses
the same setting and freezes it when creating a manager; changing it
requires a new host lifetime. Production hosts are not enabled by this
setting alone. DTO reads and legacy reads use read-only
sessions; mutations and export hold the lease through connection close.
Copy upgrade/recovery holds the source lease through publication. A busy
source or invalid root returns database exit 4; legacy list JSON retains
its historical empty-array open-error prefix. This E2E-only environment override does not enable product default routing by itself; see the product-selection behavior below. The offline journal checks
and close-other-writers requirement remain. Do not use this as a live
multi-writer or network synchronization mechanism.

### Product local access coordination

V6 CLI database reads, mutations, export and recovery/upgrade source
access now use the same default exclusive local lease directory as the
product desktop, `~/.taskly/planning-locks` (the application's effective
home on Windows). No environment setup is required. The offline session acquires this
lease before checking for WAL, SHM or rollback-journal sidecars and before
opening SQLite. A sidecar refusal releases the acquired lease without
opening the database or deleting its journals. Close the desktop
completely before operating on its active database. Busy access returns
database exit 4, with the existing legacy JSON list failure prefix.
An isolated E2E verifier may still configure a custom absolute lease
root when there is no canonical product selection record; an existing
canonical record takes precedence even with the test gate enabled.

For legacy database commands (`list`, `ls`, `lists`, `search`, `add`,
`update`, `done`, `undone`, `rm`, `mklist`, `rmlist`), the canonical
`~/.taskly/planning-selection.json` is resolved once per invocation when
`--db` is omitted. A valid selected V6 database becomes the default target;
all reads and writes use the same offline V6 adapters and the shared local
lease. The desktop and other writers must be closed first; a busy lease
returns database exit 4. A malformed, missing-target or non-V6 selection
also returns database exit 4, with no fallback to the remembered V5 path,
default database or another file. The CLI never changes selection metadata.
An explicit `--db PATH` always overrides selection and retains the explicit
V5 path behavior. When no canonical selection exists, the previous V5
configuration/default path remains unchanged. The `planning` DTO namespace
continues to support explicit `--selection FILE`; it does not silently
change selection. This is offline selected-database routing, not live
multi-writer, hostile-process, cross-user or network-filesystem coordination.
