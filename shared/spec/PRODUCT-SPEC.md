# Taskly Product Specification (Contract)

> Cross-platform behavior contract for the single glaze host (web UI) on
> macOS / Windows / Linux. Sources of truth: this file + DATA-FORMAT +
> CLI-SPEC + DESIGN-TOKENS + shared/i18n. The webview's platform idioms
> (date inputs, focus rings) may differ as long as the behavior contract
> holds.

## 1. Product

Taskly — a focused personal task manager in the spirit of macOS Reminders,
macOS Reminders neutral palette (DESIGN-TOKENS), bilingual zh/en (runtime
switchable), light/dark. Desktop today; iOS/iPadOS/Android later. Single
local SQLite file under user control; no concurrent live-file sync claim; agent-facing CLI
with the semantics in CLI-SPEC (the CLI runs from source today — the
release packages don't include a standalone CLI binary yet; see the
README's honest gaps).

## 2. Window & layout

- Default 1100×760 (glaze main window, amended 2026-11-20 with the single
  glaze host, issue #141; the pre-rewrite 1280×880 native value retired).
  No OS menu bar: app-level actions live in the tray menu, the settings
  dialog and keyboard (§8). Main split: sidebar + task pane per the
  prototype CSS single source (`design/prototype/`, imported by
  `apps/desktop/src/style.css`).
- Status bar shows a persistent line (search term > view description >
  list name; `Database Not Connected` when closed). Transient messages
  (task added, switched list…) revert to persistent after 3 s.
- **Search lives in the header toolbar** (right side, next to the
  Show Completed toggle — Reminders convention). The quick-add field is
  the task pane's only input, directly under the large view title.
- Sidebar collapse toggle (`‹`/`›`); the task pane takes the full width.
- Tray presence (wherever the glaze host supports a tray, `tray-supported?`
  in `backend/main.rkt`): while the app runs, the notification area shows the
  brand tray icon (the app icon — never the system default placeholder).
  Left click (or the tray menu's 显示 Taskly) shows/restores the window;
  the menu offers 显示 Taskly and 退出; on Windows the icon is re-added
  after an Explorer restart (TaskbarCreated). Tray loss or denial disables
  reminders but never startup.

## 2a. Database lifecycle (all platforms)

The user owns one SQLite file; there is no account and no cloud binding.
The app starts against the last selected database and nothing else — no
default storage folder and no populated task set is ever silently assigned
(prototype checkpoint 2026-11-15, issue #121). The Racket core owns file
operations (exclusive create, verify, copy-migrate, backup JSON); hosts own
pickers, dialogs, reveal and the gate presentation. Filename conventions and
the backup format live in DATA-FORMAT (§7 keys, §9 backup).

- **Startup canvas state (#161).** With no database recorded in config
  (`last-db-path` empty), the main shell remains mounted with an inert
  sidebar navigation skeleton and a canvas containing a description and
  actions to create or open a database. Task surfaces are hidden until
  a database is open; Settings remains reachable.
- **Recovery gate.** When the recorded database cannot be opened (missing,
  moved, unreadable, not a Taskly database), the gate shows the recovery
  canvas state: 找不到上次的数据库 / Can't find your last database, the recorded
  path, an explanation, and actions to relocate, retry or explicitly open
  another existing database. It **never** creates a replacement database automatically and
  never silently switches databases. Relocate opens a file dialog for the
  original file; the host reopens only after the core verifies the picked
  file is a Taskly database. Retry re-attempts the recorded path (e.g.
  after the disk was reconnected).
- **Create (exclusive, atomic).** Requires an explicitly chosen folder and
  an entered database name (§10 validation). The core creates
  `<folder>/taskly.sqlite` only when the target does not exist; an existing
  target is rejected with an actionable error and nothing is written. On
  success the new empty database opens and is recorded as the last
  database. A failed create leaves the previous state untouched.
- **Database disclosure.** When connected, the sidebar database name opens a
  disclosure containing create, open, migrate and reveal. Escape closes it
  and restores focus. Database dialogs use one location button showing the
  selected path and opening the native picker.
- **Open.** Platform file dialog (`*.db *.sqlite *.sqlite3`). Opening a
  verified database records it; a failure keeps the current database.
- **Migrate (two-step, all-or-nothing).** Step 1 collects a target folder;
  step 2 requires explicit confirmation showing 从…迁移到… / from → to and
  stating that all tasks move with the database and that only success
  switches the location. The core rejects a target that already holds any
  file and a target equal to the current location, checkpoints WAL, copies
  to a temporary file, verifies the copy (schema version + task/list
  counts), then atomically renames it into place and records the new
  location. Any failure keeps the original file, the original location and
  the open database unchanged. Success leaves the source file in place
  (user-managed data; no deletion).
- **Reveal.** 所在文件夹… shows the current database's folder in the
  platform file manager (Finder / Explorer with the file selected /
  xdg-open), disabled while no database is open.
- **Backup JSON (export / restore).** Export writes the selected
  database's lists and tasks to a user-chosen path as `taskly-backup v1`
  (DATA-FORMAT §9) and reports the task count. Restore is two-step: pick a
  file → the core validates it (shape, field completeness, ≤10 000 tasks,
  ≤5 MB) and previews the counts → explicit confirmation that replacement
  is irreversible (suggest exporting first) → the core replaces the
  current database's lists and tasks in one transaction. Invalid files,
  oversized files and cancellations leave all data untouched. The restore
  binds to the database selected at preview time: if the active database
  changed before confirmation, the host refuses and asks to re-select.
- **Settings 数据 / Data group** (§8): 当前数据库 (name + location,
  reveal button), 存储位置 (migrate), 切换数据库 (open another),
  新建数据库 (create), 备份与导出 (export JSON), 恢复备份 (restore) —
  same outcomes as above, plus a status line reporting outcomes. Controls
  that need an open database are disabled while none is open.
- **Database identity.** The sidebar footer shows the database name plus
  the 数据库由你管理 / managed-by-you note; the window title carries the
  name. The display name is entered at creation; opening an unregistered
  database uses the file stem; it persists in config `last-db-name`
  (DATA-FORMAT §7).
- **New-task defaults (Settings 新任务 group).** 默认清单 / Default List:
  a picker over the current lists persisted as config `default-list-id`;
  quick-add targeting follows it per §4. 全局快速添加 / Global Quick Add:
  records a modifier+key combination (⌘/Ctrl, ⌥/Alt, ⇧ optional) with
  reset and clear affordances, persisted as config `global-quick-add`;
  the glaze thin host registers the recorded accelerator with the OS
  (glaze hotkey) and opens the quick-capture popup on trigger (#141
  slice 3). A refused registration is reported to the user and never
  blocks startup; the recording stays persisted for the next launch.

## 3. Sidebar

- 2×2 smart-view tiles, fixed semantic colors (DESIGN-TOKENS), the
  prototype's inline SVG glyphs (`ICONS` in `design/prototype/shared.js`:
  today / planned / all / completed — one set on every platform), quiet
  chip fill with the color on the glyph, count on the right: Today `#007AFF` · Planned `#FF3B30` · All `#8E8E93` ·
  Completed `#8E8E93`. Counts: today = due today & incomplete; planned =
  has date & incomplete; all = incomplete; completed = completed.
- "My Lists" collapsible section with a `✚` add button → create-list sheet.
- List row: 20px round swatch (list color, accent fallback) + emoji
  (fallback 📋) + name + pending count (when > 0).
  - Click → select list (persists `last-selected-list-id`).
  - Right-click / double-click → edit-list sheet (rename, icon, color).
  - Deleting the selected list falls back to the All view.
- All interactions inert when no DB is connected.

## 4. Task pane

- Header: view title (search term shows `Search tasks: <kw>`), and a
  Show/Hide Completed toggle (accent text) when connected.
- Quick-add field (connected only), placeholder `+ 添加任务`. Enter commits:
  text first runs through ExtractTimeCommand (trailing `@10am`, `+1d`…),
  target list = selected list, else the configured default list (§2a
  新任务 group, config `default-list-id`, when it still resolves to an
  existing list), else the first list (none → error
  `taskCreateListFirst`); new task lands at top; counts refresh.
  The host captures the **concrete list ID at submission**, before any
  asynchronous parsing or persistence. Switching lists while the request
  is running must never change the destination. No list / invalid selected
  list must keep the unsent text rather than silently using another list.
  The Windows packaged acceptance must create a second list, submit a
  task via Enter, verify that it remains in the selected list, and verify
  that it never appears in the first/default list.
  Snapshot rendering is equally view-scoped: responses must be checked
  against the currently selected view/list and completed-visibility flag.
  Results from a previous selection must never appear under the newly
  selected list title. When a database is opened with a restored named
  list, its initial ALL snapshot must not populate that named list; query
  the selected list first.
- Empty states: not connected → 📂 + `taskListEmptyHint`; connected and
  empty → ✓ + actionable `taskListEmptyFirstRun`, which points at quick add
  and includes a harmless example. A successful first task replaces the hint;
  reopening the database must show the persisted row instead of the hint.
- Row order per view (SQL in DATA-FORMAT/CLI-SPEC §list): All & list views
  `id DESC` with completed sinking when shown; Planned by `due_date ASC`;
  Today `id DESC`; Completed unordered.
- Deleting a task from a row or the shared batch action has **no** confirmation;
  the reversible six-second staging window below is the safety mechanism.

## 5. Task row

- 20px circular checkbox: incomplete = hollow ring; complete = list-color
  fill with a white check (amended 2026-11-11 per drift D10 — DESIGN-TOKENS
  wins, keeping the color continuity with the owning list); completed text
  gets strikethrough + tertiary color.
  The checkbox and task title share the **same first-row vertical center**
  on every platform. Due date, time and notes (only when actually present)
  sit beneath the title, not beside or vertically above the checkbox.
  A task with no metadata renders as one clean centered checkbox/title row.
- Meta line under the text when present: the localized due date
  (today/tomorrow/yesterday/`Aug 31`/`8月31日`, plus the time when set) in
  its semantic color (overdue incomplete → `danger`, due today →
  `today-ink`, otherwise text/secondary; completed always secondary),
  priority glyphs (!/!!/!!!), the owning list (list-colored dot + name, in
  multi-list views), clickable tag chips (click filters the view by the
  tag), the subtask done/total count, and a single-line-ellipsized notes
  preview. The checkbox ring takes the task's
  list color (accent fallback); the single web host recolors the ring on
  every platform (the old Linux dot fallback retired with the GTK host).
- `ⓘ` button (always visible, `aria-haspopup="dialog"`) opens the anchored
  task-detail popover — full fields, per-field autosave (§5b). Clicking the
  task title opens the row's inline quick editor.
- Quick-edit mode (title click / Return / double-click): the title field
  receives focus;
  a visible **Save** and **Cancel** pair is always present; Enter saves, Esc
  cancels the complete draft, and clicking another row saves before moving
  focus. Save immediately shows a saving acknowledgement, then a persisted
  success or actionable error. A failed explicit save leaves (or reopens) the
  complete draft for correction and retry. Title, notes, date and time form
  one draft: no field is persisted until the edit commits. A blank edited
  title retains the stored title rather than creating an invalid task.
- Context menu (**staged contract target**: not in the shipped interaction
  set of §5b and not in the prototype): Toggle Completed, quick reschedule
  (今天 / 明天 / 自定日期 / 清除 — the explicit entry points for changing
  a due date), Details, Delete, and Move to List ▸ (other lists,
  `{icon} {name}`) when they exist.

## 5b. Task interactions (Reminders parity)

This section is the single-host contract. Draft, identity and persistence
outcomes are enforced by the §6 journeys on every platform. Selection
(⌘/⇧-click, range extend), ↑/↓ row navigation and the window-wide
accelerators below are **contract targets staged on the glaze host**
(benchmark ledger: docs/UX-BENCHMARKS.md); the shipped interaction set is
Return/Esc/click-away editing, fold, staged delete/undo and the details
popover.

- Hover: quiet row fill (hover token) only, plus the info button
  emphasizing (opacity step). Hover never moves row content or reveals
  new controls — Reminders keeps quick-date buttons in the details
  popover and the context menu, not on the row.
- Selection: click selects; ⌘-click toggles; ⇧-click and ⇧↑/⇧↓ extend a
  range; Esc clears; any click on another row collapses an expanded row.
- Keyboard: ↑/↓ move the selection, Return expands the selected row in
  place, Esc cancels the expanded draft (a second Esc clears selection).
  While a text field has focus, normal editing shortcuts pass through; Enter
  and Esc retain the commit/cancel meanings above.
- Inline expansion (title click / Return / double-click): the row expands in place —
  title (15px semibold borderless), date/time chips (5-minute time steps),
  borderless notes, then visible Save/Cancel actions — edits commit on Save,
  Return or click-away; no modal sheet. Esc and Cancel discard all buffered
  fields. The date
  chip cycles 无 → 今天 → 明天; arbitrary dates use the details popover's
  date field (webview date input). A quick-date popover (今天 / 明天 /
  本周末, where 本周末 is the coming weekend day) above a calendar is a
  staged contract target. Selecting a date
  updates the draft only; Save/Return/click-away performs the persistence,
  matching the Reminders details-popover discoverability without hiding
  Taskly's explicit transaction boundary.
- Detail popover (`ⓘ`): opens the anchored task-detail layer
  (DESIGN-TOKENS §Anchored task detail layer) with **per-field autosave** —
  every field change persists immediately (the Reminders details-popover
  model), so 完成 and click-away only close it and nothing is discarded.
  Layout follows the prototype checkpoint 2026-11-15: title, date, notes
  and list membership are directly visible; time (+ reminder, staged for
  A2 / issue #131), priority, tags, subtasks and URL sit behind
  keyboard-accessible native disclosure controls that open automatically
  when the field already holds a value and stay closed (but reachable)
  otherwise. 删除 inside the popover follows the delete/undo semantics
  below. If a change fails to persist, an actionable error anchors to that
  field and the popover stays open for retry. The popover closes when its
  task leaves the current view.
- Delete: no confirmation from the row; instead the host hides the selected
  rows and stages their original records for about six seconds. 撤销 restores
  the same task IDs and complete metadata because no backend delete has yet
  occurred. Timeout (or starting another delete batch) commits the captured
  IDs. A database switch/disconnect abandons the old batch and must never
  apply those IDs to the new database.
- Completed tasks render under a collapsible "已完成 N" section header
  (chevron + count) whenever completed tasks are displayed.
- Sidebar: double-click a list renames it (opens the edit sheet).
- Quick add: accent + button, focus-highlighted border, live parse-preview chip (typing a schedule shows the parsed date/time before Enter).
- Not in v1.x: swipe gestures, subtasks (Tab indent), multi-drag.

## 6. Interaction lifecycle scenarios

The single glaze host runs every outcome scenario below in real-window
acceptance on every platform (`web-ui-journeys` suite: `verify.rkt` boots
the packaged-shape app and the in-page harness drives real DOM events
through the production handlers). Accessibility mechanics are the web
platform's; the stable task identity and draft/persistence results may not
differ between platforms.

| Scenario | Before | Action | Required result |
|---|---|---|---|
| Quick edit → Escape | stored task `id=N`; editor holds changed title/notes/date/time | press Esc while a field owns focus | editor closes; all fields still equal the stored record for `N` |
| Quick edit → click away / Return | stored task `id=N`; editor holds a valid draft | select another row, or press Return in title | one update commits the draft to `N`; a refresh preserves it |
| Quick edit → visible Save | stored task `id=N`; editor holds changed title/notes/date/time | press Save | status announces saving, then success; reopening reads every field from persistence; an optimistic close must restore the complete draft if persistence fails |
| Quick edit → save failure | stored task `id=N`; editor holds a valid draft | press Save; backend rejects/fails | an actionable error is visible; all buffered fields remain available for correction/retry; stored `N` is unchanged |
| Quick edit → visible Cancel | stored task `id=N`; editor holds changed title/notes/date/time | press Cancel | editor closes, cancellation is acknowledged, and reopening shows the stored record unchanged |
| Detail → field change | stored task `id=N`; detail popover open | change any field (title/date/time/reminder/priority/tags/subtasks/notes/URL/list) | the change persists without further action; a refresh preserves it |
| Detail → persist failure | stored task `id=N`; detail popover open | backend rejects/fails a field change | an actionable error anchors to that field; the popover stays open; other fields are unaffected; retry persists |
| Detail → close | stored task `id=N`; popover holds persisted changes | press 完成 or click outside | the popover closes; every change is already persisted; nothing is discarded |
| Delete → undo | stored rows with IDs and metadata | delete, then undo inside ~6 s | rows return with the original IDs, completion, dates, notes and list ownership |
| Delete → timeout | stored rows with IDs and metadata | delete; let ~6 s expire | backend deletes exactly the captured IDs; later refresh does not restore them |
| Search refresh | global results include task `N` from another list | backend `changed` event / periodic refresh | search remains owner; `N` retains its real list label, selection and in-progress draft |
| Database switch | edit or delete batch belongs to database A | open/close/switch to database B | A's pending callbacks cannot mutate B; selection, drafts, detail popovers and undo state are cleared |
| Gate → create | no database recorded | choose folder + name, confirm | new empty database opens with the default list, is recorded; relaunch reopens it |
| Gate → create collision | target folder already holds `taskly.sqlite` | attempt create | actionable error; nothing written; previous state unchanged |
| Gate → recovery (missing) | recorded database path missing | start the app | recovery block shows the recorded path; no replacement is created |
| Gate → recovery relocate | recovery block visible | relocate to the real database file | it opens with its tasks; recorded path updates |
| Gate → retry | recovery block visible; file restored in place | press 重试 | recorded database opens normally |
| Migrate success | active database with tasks | migrate to an empty folder, confirm | tasks available at the new location; new location recorded; source file left in place |
| Migrate failure | active database with tasks | migrate fails (target unwritable) | original file, location and open database unchanged; error actionable |
| Migrate collision | target folder already holds a database file | attempt migrate | rejected before any write |
| Backup export | active database with lists + tasks | export to a chosen path | `taskly-backup v1` file contains all lists + tasks; task count reported |
| Backup restore confirm | valid backup file; active database | preview shows counts, then confirm | lists + tasks replaced in one transaction; refresh preserves the restored data |
| Backup restore refused | invalid/oversized file, or active database changed since preview | attempt restore | nothing changes; actionable message |

Coverage map (enforcement lives in the `taskly-acceptance.rktd` suites, run
by `scripts/acceptance/run-suites.rkt`; this table is the pointer, not a
second spec). Journey ids refer to the in-page harness
(`apps/desktop/src/e2e.ts`) executed inside the real window by
`verify.rkt` on windows + macos + linux:

| Scenario | Enforced by | Status |
|---|---|---|
| Quick edit → Escape | web-ui-journeys j01 | ✅ all platforms |
| Quick edit → click away / Return | web-ui-journeys j02 (Return + sidebar pointerdown) | ✅ all platforms |
| Quick edit → visible Save | web-ui-journeys j03 (reopen reads every field) | ✅ all platforms |
| Quick edit → save failure | web-ui-journeys j04 (1001-char title rejected; draft kept; stored unchanged) | ✅ all platforms |
| Quick edit → visible Cancel | web-ui-journeys j05 | ✅ all platforms |
| Detail → field change / persist failure / close | web-ui-journeys j06 / j07 / j08 | ✅ all platforms |
| Delete → undo | web-ui-journeys j09 (staged delete; original id + metadata restored) | ✅ all platforms |
| Delete → timeout | web-ui-journeys j10 (6 s window expires; engine delete committed) | ✅ all platforms |
| Search refresh | web-ui-journeys j11 (engine `changed` push; search stays owner; owner label kept) | ✅ all platforms |
| Database switch (stale token) | core-contract (`core-test.rkt` reopen/stale-token) · web-ui-journeys j12 (view/draft/detail/undo cleared) | ✅ all platforms |
| Gate → create / collision | web-ui-journeys j13 (dialog create success + relaunch reopen; collision error keeps dialog) | ✅ all platforms |
| Gate → recovery (missing / relocate / retry) | web-ui-journeys j14 | ✅ all platforms |
| Migrate success / failure / collision | core-contract (`core-test.rkt` copy-migrate cases) · web-ui-journeys j15 | ✅ all platforms |
| Backup export / restore confirm / refused | core-contract (`core-test.rkt` backup cases) · web-ui-journeys j16 (stale preview refused; invalid file refused) | ✅ all platforms |
| New-task default list | core-contract (`core-test.rkt` default-list targeting) · web-ui-journeys j17 | ✅ all platforms |
| About + update check (#157) | web-ui-journeys j18 (identity + diagnostics, auto-check toggle, silent check skips when off, stamps once, 4-hour throttle, manual check bypasses it, outcome rendered with reason and next step) · `verify.rkt` open-url-refused (whitelist) · embedded-wire (`app_info`) | ✅ all platforms |

Gaps are the acceptance queue: closing one means adding a requirement to
`taskly-acceptance.rktd` — never softening existing ones.

Declared host exception (single web host, glaze rewrite #141): OS-native
modal pickers (folder/file/save dialogs) cannot be clicked by a headless
runner. Under the acceptance gate (`TASKLY_E2E=1` + `#e2e` route) the host
answers the next picker call with a staged path (`api/host/e2e_fs`
`stage_pick`), so the dialog's own Choose → apply → error/confirm surface
runs end-to-end; only the OS modal chrome is substituted. Production
builds always open the real picker. OS-level accessibility traces
(UIA/AX/AT-SPI) retired with the native hosts: keyboard/focus outcomes are
asserted through real DOM events in the same window users see.

Second declared exception (host capabilities): live global-hotkey
registration needs OS trust that macOS CI sessions do not grant (TCC /
agent session). `verify.rkt` asserts live registration on Windows and
Linux; on macOS it asserts the shortcut API contract (invalid accelerator
rejected with the engine message) and records the grant gap here instead
of softening the Windows/Linux requirement.

## 7. Pickers

> Single glaze host: OS-modal file dialogs are reached through the thin
> host's native picker routes (staged in acceptance via `stage_pick`, see
> the §6 declared exception). Date/time pickers are webview inputs.

- Date: the editor's date chip cycles 无 / 今天 / 明天; the details
  popover's date field opens the webview date input, bounded
  1900-01-01…2100-12-31; clearing removes date and time from the draft.
  A quick-date-led calendar popover (Today / Tomorrow / This Weekend) is a
  staged contract target. Date selection never silently commits the
  surrounding task draft.
- Time: hour 00–23 + minute in 5-minute steps (00…55); current minute
  rounds to nearest 5; Clear → no time.

## 8. Menus / app-level

> Single glaze host: there is no OS menu bar. The IA below maps to the
> tray menu (show / quick add / quit), the settings dialog and keyboard.
> Database actions live in the settings 数据 group and the first-run gate;
> Install/Uninstall CLI is the CLI's own `install-cli`/`uninstall-cli`.
> Accelerators other than Ctrl/⌘+K and `/` (both focus search) are staged
> contract targets (§5b). The File / View / Tools lines below are the
> information-architecture map for those targets, not shipped menus.

- File: New Database (Ctrl+Shift+N — the §2a create flow: folder picker +
  name entry, exclusive `taskly.sqlite`), Open Database (Ctrl+O,
  *.db/*.sqlite/*.sqlite3 — §2a), Close Database (confirm), Quit/Exit.
- View: Today / Planned / All / Completed (Ctrl+1…4), New Task
  (Ctrl+N, focuses quick add), Search (Ctrl+F, focuses search), Show
  Completed toggle (Ctrl+Shift+C).
- Tools: Install / Uninstall Command Line Tool.
- Settings: Language (简体中文 / English, runtime switch, persisted in
  config `language`), Theme — 跟随系统 (follow system) / 浅色
  (light) / 深色 (dark), persisted in config `theme`; the 新任务 group
  (default list, global quick-add recording) and the 数据 group (§2a:
  current database + reveal, migrate, open another, create, export JSON,
  restore backup) share the same window IA on every host; follow-system tracks
  OS personalization live — plus the auto-check-updates preference
  (config `auto-check-updates`, default on). The preferences share one
  information architecture on every platform: the settings sheet, opened
  from the sidebar's 设置 button, never as toggles in a menu (a menu-less
  host has no view-state menu; Show Completed stays the header toggle).
  The persisted theme is applied at startup and follow-system tracks the
  OS appearance live (`apps/desktop/src/theme.ts`); the backend settings
  RPC remains authoritative once connected. Async persistence
  acknowledgements must **not** overwrite local settings changed since the
  request began (including `last-selected-list-id`, theme and language).
  The locally selected list remains authoritative through overlapping
  preferences saves; the backend result confirms persistence or an error.
  The glaze host exposes the manual online-update check in Settings → About
  → 软件更新 / Software updates (`检查更新… / Check for Updates…`; auto-check
  runs at launch and every 4 h — contract: `UPDATE.md`). The retired native
  hosts used a menu item instead (app menu on macOS, Help menu on Windows).
  On the glaze host a found update is announced with a `新版本 / Update`
  pill beside the sidebar Settings button and handed over to the releases
  page; there is no in-app download or install.
- Help: About — on the glaze host this is the 关于 / About group at the end
  of the Settings sheet (there is no Help menu): `Taskly` + version +
  `© 2026 Taskly Team` +
  `aboutContent` + license line (`aboutLicense`) + link buttons on every
  host: Website (`aboutWebsite` → taskly.jrtx.site), User Manual
  (`aboutManual` → taskly.jrtx.site/manual.html), Changelog
  (`aboutChangelog` → the CHANGELOG on GitHub), and Report an Issue
  (`aboutReportIssue` → the GitHub issue tracker). Below the links, the
  软件更新 row and the auto-check toggle (see above), then a collapsible
  diagnostics block shows the release identity and the data locations —
  app version, platform + architecture, language and theme, auto-check
  state and last check, database path, config path — with a
  `aboutCopyDiagnostics` button that puts the same
  block on the clipboard so a bug report can include it verbatim; the
  copy confirmation is a transient status message. Diagnostics labels
  are English fixed strings (machine-oriented, like the CLI's `--json`).
  Links open in the system browser through a host whitelist (https only:
  taskly.jrtx.site, and github.com/turlamai/taskly…); anything else is
  refused.
  Every platform renders the same web layout (single glaze host).
- Accelerators: Ctrl/⌘+K (search focus) and `/` (search focus outside a
  text field) ship window-wide; the remaining accelerators in §5b are
  staged contract targets.

## 9. Reminders (all platforms)

> **Delivery staged (#131).** The eligibility/summarization contract below
> is implemented and unit-tested in the core; OS notification delivery is
> not wired in the glaze host yet. Reminder fields persist; nothing fires.

- Check every 60 s while a DB is connected; plus one check at startup.
- Due = incomplete ∧ has due_date ∧ `combine(due_date, due_time|00:00) ≤ now`
  (overdue included, however old).
- Each task notified at most once per session (dedupe set, reset when the
  DB changes). Startup: ≤3 overdue → one notification each; >3 → single
  summary `"<N> task(s) overdue"`. Everything seen at startup is marked
  notified.
- The shared Racket application service owns eligibility, summarization and
  the logical database session. It emits a typed `task` or `summary` decision
  and records `emitted → attempted → delivered|failed`; repeated wakeups never
  retry an emitted decision. A database switch invalidates outstanding tokens.
  The glaze host will own permission, timers, OS delivery and localized
  presentation when delivery lands (#131).
  Clock/calendar inputs are injectable in core fixtures, including local
  midnight and DST-boundary cases.
- Notification: title `⏰ 任务到期` (reminderTitle), body
  `<text>\n<reminderDueAt>: <dueDate[ dueTime]>`.
- Never crash: missing notification permission or any transport failure is
  swallowed and disables native delivery for the app session (this crashed on
  macOS once — 0.6.1 regression — never again). The failed handoff is
  acknowledged without creating a duplicate retry. No click-through action
  required. Reminders are process-bound: no host promises background delivery
  after Taskly exits or while the computer sleeps.

## 10. Validation

Task text non-empty ≤1000 chars; list name non-empty ≤100; date year
1900–2100; (search keyword ≤200 — CLI layer). Priority is an integer 0–3
(0 none · 1 low · 2 medium · 3 high); tags are strings, each non-empty
≤100 chars; subtask text non-empty ≤500 chars; URL ≤2048 chars when
present (blank → absent). Database name non-empty ≤64 chars without
`/ \ : * ? " < > |`; create/migrate targets must not already exist; open/
relocate accepts `*.db *.sqlite *.sqlite3`; backup restore rejects files
>5 MB or with >10 000 tasks. Error messages from i18n.

## 11. i18n

All user-facing strings come from `shared/i18n/{zh,en}.json` (copied into
each app; CI verifies byte-identity). `T(key)`: current language → zh
fallback → key itself. `{0}` placeholders formatted positionally. Default
zh; persisted in config. **Date shapes are not copy**: they follow the app
language through the platform culture/locale formatter (zh-CN / en-US).

## 12. Known v0.6.4 quirks — resolved in the app

- GUI quick-add stores "now" as dueTime for `+1d` (CLI semantics differ):
  the app adopts the **CLI semantics** (pure-date intent clears time) in
  the GUI too.
- Completed view has no stable order: the app sorts completed-last by id
  DESC within the view for determinism.
- GUI has no search field (CLI-only search): the app **adds** a search
  field (product decision, flagged as an intentional delta from 0.6.4).


## 13. Planning-first product (#169)

Since the 2026-12-21 cutover this section is the product behavior of the packaged desktop entry; the v5 storage remains as the migration source, the explicit legacy ownership and the CLI contract. The interactive review surface is `design/prototype/planning.html`; the v5 verifier journeys stay required as long as the legacy store is reachable.

- Inbox is a capture state, not a mandatory user-created list. Global quick add defaults to Inbox; a selected project captures into that project as Anytime, Today captures with local today's start date. Someday explicitly defers execution and cannot hold a deadline or active recurrence until rescheduled. Upcoming is a chronological view of future starts/deadlines. Anytime contains actionable unscheduled tasks. Logbook contains completed occurrences with completion dates. Search includes completed items; a task may appear in multiple smart views, never twice in one view.
- Start date answers when work becomes actionable; deadline answers when it must finish. Today includes actionable started tasks and due/overdue deadlines; a future start alone must not mark a task overdue. A deadline before start is invalid. Inbox and Someday cannot carry a deadline or recurrence before triage/rescheduling. Dates are local civil days. Optional fields stay hidden until needed. Quick add must not pretend to parse new date syntax before the shared parser supports it.
- Areas organize projects, projects organize tasks. Existing lists migrate to projects without loss of IDs, name, icon or color. A task may have no project; tags remain orthogonal. Do not require hierarchical organization to capture a task. Project rename and area reassignment preserve IDs; duplicate names in the same area are rejected. Removing a project requires explicit confirmation and detaches its tasks without deleting them or altering dates/completion. Manual reorder operates only on the visible unfinished group, preserving unrelated task positions; priority sorting is a presentation choice. Quick schedule actions modify the detail draft only until Save.
- Recurrence is a separate rule, initially daily/weekly/monthly on scheduled civil dates; completion retains a logbook occurrence and creates exactly one next occurrence in a transaction. Skip missed dates to the next future start. Monthly clamps to the valid calendar day and retains the original anchor across short months. Deadline offset follows the occurrence; reopening a completed recurring occurrence needs an explicit transactional decision rather than silently duplicating its successor. Prototype blocks reopening such an occurrence. Reminder delivery, custom intervals, end rules, and platform notification permissions require further contract and tests.
- Apple compact-width navigation uses Inbox/Today/Upcoming/Browse, with projects, remaining smart views and settings available in Browse; regular-width iPad and Mac use a sidebar. Native layout follows size class, Dynamic Type and platform conventions; Glaze shares the same semantic behavior. Both use existing color tokens and progressive disclosure, accessible focus, and visible errors. Prototype detail uses explicit Save/Cancel for the planning draft; product implementation must reconcile this with existing per-field autosave before changing current behavior.
- Migration gate: no destructive conversion of v5 due_date into a deadline/start without an approved compatibility mapping; add schema migration, backup version handling and cross-host tests before shipping. Preserve CLI old meanings and existing backup import. No raw WAL synchronization; multi-device sync is a separate design. No new mobile platform claim until device and store acceptance.

Acceptance design cases: capture without classification; triage into a project; today/start vs deadline; overdue across midnight; deferred task rescheduled; future grouping; completed logbook; recurring completion exactly once; monthly boundary/leap-year and original anchor; delete/undo; cancel draft and validation error; light/dark, compact/regular layouts, keyboard/touch/VoiceOver, offline restart; v5 fixture upgrade and old backup import. Prototype fixture evidence is not runtime evidence.

### Daily planning and review

Today is the primary execution view. Explicit optional daily focus (zero to three eligible tasks) is separate from priority, scheduling and deadlines. Overdue obligations remain visible first; focus choices do not hide other tasks. Completed focus choices count toward that day's selection until removed; a new local day starts with no inherited selections. Review reports actual completions on the selected local day, remaining Today tasks and unprocessed Inbox; it never silently reschedules, marks complete or creates tasks. No streaks, scores or guilt-inducing prompts. The prototype supports reviewing task detail directly. Progress is actual completion count, not a percentage with a moving denominator.

### Product scope and external trust boundaries

Human-first, calm personal planning is the primary loop; no team chat, enterprise approval engine or compulsory chatbot. Local data remains usable without an account or network. Synchronization is a separate implementation gate: stable cross-device identities, per-operation idempotency, conflict detection/explicit resolution, deletion tombstones, encryption and recovery, offline edits and visible last successful sync. Never sync a live SQLite WAL database as the mechanism. No sync controls may report success before a real service exists. Agent integration is opt-in, scoped to a chosen database/project, uses the same validated commands as human clients, and records origin, idempotency key and audit history. Destructive/bulk actions need explicit authorization; externally generated text is not authority. Agent status must be grounded in actual execution evidence, not inferred from a task checkbox. No remote execution or AI credentials in this prototype. Both tracks need their own acceptance before public claims.


Implementation checkpoint: the Racket host-neutral planning module is now
introduced with pure validation, civil-date view membership, recurrence,
focus selection and legacy projection tests. No persistent schema, public
RPC, UI integration or release behavior changes in this slice. DATA-FORMAT
§10 records the proposed non-destructive migration mapping.

### Quick-capture popup candidate behavior

The existing popup keeps its layout and owns no database lifecycle. Read the
host owner first; only an explicit legacy response uses the legacy store.
For an exclusive planning owner, read the already-bound generation without
activating or creating a database and use the bound quick-capture method.
Missing or invalid binding disables capture; there is no legacy fallback.
An in-flight save blocks another Enter or Escape. Preserve the input on a
failed save or a null legacy result. After an acknowledged commit, clear
and lock the input before attempting to close; if closure fails, subsequent
Enter or Escape retries closure only, not the write. This protects against
repeated local submission and acknowledged-commit/close failure, not an
ambiguous transport failure after a database commit. Do not automatically
replay a write. Native popup acceptance and visual review remain required
before production planning boot is enabled.

### Planning workspace invalidation candidate

The existing candidate workspace observes the host's path-free changed event
through the existing native/HTTP bridge. Subscribe before the initial read;
coalesce bursts and keep one pending invalidation while a refresh or user
operation is running, a dialog is open, or the page is hidden. Resume after
the operation finishes, the dialog closes, or the page becomes visible.
Visibility also requests a fresh read. A refresh uses the existing view,
search and immutable database generation, never an implicit rebind. It
updates the task projection, not the contents of an open detail/project
editor. A failed read displays the existing error and is not automatically
retried without a new invalidation. Disposed callbacks do not initiate new
reads; a read already in flight is not cancelled. This is local workspace
invalidation, not multi-writer conflict detection or cross-device sync.
No layout or production boot change; native-window and visual qualification
remain required.

### Exclusive planning cross-window acceptance

In addition to the unchanged legacy verifier and candidate workspace
journeys, the acceptance manifest runs a separate real-window process
with an isolated temporary home, prepared V6 database, persistent choice,
explicit local lease root and trusted exclusive planning worker. The
existing HTTP Glaze acceptance carrier and host-gated DOM harness exercise
Inbox creation, independent backend mutation and workspace refresh,
opening an editor, actual host quick-capture popup, repeated Enter,
preservation of an unsaved title while capture commits, explicit cancel
and subsequent refresh. Verify exactly one captured task in the bound
database, no persisted draft and no implicit V5 database. Require fresh
workspace and popup screenshots and successful closure. The popup test
does not automate a real OS hotkey or exercise GLZ1 native transport;
those and visual comparison remain separate qualification gates. A
normal production page cannot enable the test using a URL alone.

### Integrated candidate database recovery

Reuse #186's existing database-management and preferences prototype on the
qualified exclusive worker, without its superseded capture or refresh
implementation. The planning page explicitly reads the immutable owner;
exclusive startup invokes validated activation, while only the explicit
legacy development candidate may use its existing status restore. Fresh,
legacy-present/missing/invalid, missing selection and failed validation
show contextual recovery actions before any task controls. Malformed
selection and unavailable discovery offer retry only; no raw backend
error/path on the startup canvas. Creation, recovery and upgrade prepare
independent files, never select implicitly. Native file management checks
the observed generation; a successful explicit selection requires a full
document restart, and the previous workspace cannot be resumed if that
restart fails. Settings remain available while unbound; language and theme
reuse the shared preferences RPCs. Refresh defers while either modal is open.
The normal production startup remains legacy; family visual qualification
and additional first-run/recovery real-window journeys remain required.

### Exclusive recovery real-window qualification

The additional required recovery-window suite starts with malformed saved
selection in an isolated home. The visible canvas offers retry only, and
the verifier checks metadata bytes before simulating external repair.
Fresh startup permits a cancelled picker and creation of an empty V6
file without binding; explicit Open requires document reload. Exercise
Inbox capture, snapshot export, existing-target refusal, recovery to a
new file, V5 upgrade to a separate V6 copy, and a second explicit Open.
Verify both source files remain byte-identical, prepared files pass
SQLite schema/integrity checks, selection does not change during copy,
the restored snapshot lacks a later task, and a stale generation cannot
write. This suite retains the explicit recovery test query across reload
only to coordinate phases through the existing host-gated reports; normal
pages remain inert. Native picker results are staged via the existing
test seam, not actual OS dialog automation. HTTP carrier and visual
qualification limitations remain as above.

### Product startup separation (release candidate)

The trusted desktop host can start an exclusive product worker using fixed
application-home planning-selection.json and planning-locks paths. This
does not enable the acceptance gate. Environment path overrides and
TASKLY_E2E cannot change the product binding or enable test filesystem
operations, reports or staged picker responses. Product file operations
retain the existing generation-bound native picker contract. The normal
page asks for the immutable owner before starting any task-store logic;
only explicit legacy ownership permits the legacy store. A failed owner
read shows the existing recovery canvas. This slice establishes the
product entry but does not yet change the packaged entry's default owner.
The CLI shared default lease path, ordinary native-carrier verification,
settings/reminder delivery and release checks remain cutover gates.

### Product reminder delivery candidate

The product host owns one reminder timer (60 seconds, plus activation
and selection wakeups), independent of the number or visibility of windows.
Use the bound generation and existing core decision/acknowledgement
methods. The first successful poll per generation is a startup poll.
Acknowledge attempted before calling the pinned Glaze notify! API, then
delivered (native mechanism ran, not proof of display) or failed.
Refused/stale acknowledgements prevent further sends from that batch;
never replay an emitted token. A notification failure disables delivery
for the process and records failure for the rest of the already-emitted
batch where possible. No OS call blocks the database worker. A handoff
already in progress can finish during a database switch; its stale
acknowledgement cannot affect the new session. Product page reminder
poll/ack requests are refused; the host is the only poller. Teardown
stops the timer and bounds waiting for OS delivery. Injected handoff
tests qualify logic, not permission, actual OS display, sleep or exit
delivery.

### Product entry (cutover, 2026-12-21)

The packaged entry (`backend/main.rkt` `module+ main`) starts the
exclusive product worker described under "Product startup separation".
A fresh profile shows the first-run canvas (create a database, or open an
existing one); a profile that still holds a V5 database is offered the
non-destructive upgrade copy and keeps the original file; a malformed or
missing selection offers retry only. Nothing is created, selected or
upgraded without an explicit action, and an explicit selection restarts
the document. The legacy store stays reachable only through explicit
legacy ownership — the V5 verifier journeys, the CLI with an explicit
`--db`, and the V5 upgrade source — never through the packaged entry.

### V6 desktop behavior preferences

The existing planning settings modal exposes shared close-to-tray
preference, native login launch (only installed builds can change it),
and global capture accelerator. Shortcut recording is scoped to its
focused button; Escape, focus loss, or closing the dialog cancels.
Tab and Shift+Tab cancel recording without preventing normal focus
traversal. Escape during recording does not close the dialog.
Require Ctrl/Alt/Cmd, ignore composition and bare modifiers, use the
existing host parser/registration route. Register before persisting the
canonical accelerator; report rejection without changing the recorded
setting. If persistence fails, attempt to restore the last confirmed
accelerator and report uncertainty if restoration fails. The host
serializes replacements, validates/acquires before releasing the old
working shortcut, and treats a same-key registration as idempotent.
Closing a product main window without a live tray quits rather than
leaving an unreachable background process. Recovery and native
acceptance exercise preference persistence, cancellation and invalid
shortcut preservation; installed login launch and OS hotkey delivery
remain manual/packaged qualification gates.
