# Taskly Data Format (Contract)

Taskly has one planning database per user. The desktop app and the command
line read and write the same file with the same Racket code
(`racket/taskly/planning-store.rkt` is the only module that issues SQL).

## 1. File locations

| File | Location | Purpose |
|---|---|---|
| planning database | user-chosen path | all tasks, projects and plans |
| `planning-selection.json` | `~/.taskly/` | absolute path of the database the desktop app uses |
| `planning-locks/` | `~/.taskly/` | one lease file per database; see §6 |
| `config.ini` | `~/.taskly/` | host preferences (`key = value` lines) |

`~/.taskly` is `%USERPROFILE%\.taskly` on Windows and `$HOME/.taskly`
elsewhere. The application never creates a default database on its own; the
first run asks for a location (`init` on the command line, "New database"
in the app).

`planning-selection.json` is exactly:

```json
{"format":"taskly-planning-selection","version":1,"path":"C:\\Users\\me\\tasks.sqlite"}
```

It is written by the desktop app only, through a staged file that replaces
the old one after it reads back correctly. The command line reads it when
no `--db` is given and never writes it.

## 2. Database identification

The file is SQLite 3 with `PRAGMA user_version = 7` and
`PRAGMA application_id = 1414744651`. A file with other values, or not a
database, is refused with exit code 4 before any table is touched.

Databases written by 0.1–0.3 (`user_version 5` or `6`, no
`application_id`) are never opened in place. The app offers them on
startup ("Upgrade previous database") and the command line accepts
`planning upgrade OLD.sqlite --db NEW.sqlite`; both write a new,
separate copy and leave the original untouched. The copy receives a
fresh revision identity space and every row an initial revision. The
upgrade keeps every list and task column, the deadline of each task
(becoming an "anytime" plan with that deadline) and the ID counters.
It changes only what the old engines left inconsistent:

- `created_at` keeps its instant but loses fractional seconds (the
  revision format stores whole seconds).
- A task whose list had been deleted becomes unassigned instead of
  pointing at a missing list.
- A reminder time without a deadline is dropped; it never fired.
- A completed task keeps no completion day when the old engine recorded
  none; none is invented.

A database that fails validation (for example an impossible deadline)
is refused as a whole and no copy is written.

Connections use `journal_mode = WAL`. WAL is for local crash recovery only.
Devices exchange revisions as described in `SYNC-REVISIONS.md`; a live
database file itself is never copied between machines.

## 3. Schema

```sql
CREATE TABLE lists (                     -- projects
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL, icon TEXT, color INTEGER, created_at TEXT NOT NULL);

CREATE TABLE tasks (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  list_id INTEGER REFERENCES lists(id),  -- NULL = no project
  text TEXT NOT NULL,                    -- title
  due_date TEXT, due_time TEXT,          -- deadline and reminder time
  completed INTEGER DEFAULT 0,
  created_at TEXT NOT NULL,              -- local ISO-8601 round-trip
  notes TEXT, priority INTEGER DEFAULT 0,
  tags TEXT,                             -- JSON array of strings
  subtasks TEXT,                         -- JSON array of {"text","done"}
  url TEXT);

CREATE TABLE task_plans (
  task_id INTEGER PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE,
  schedule TEXT NOT NULL CHECK(schedule IN ('inbox','anytime','someday','dated')),
  start_date TEXT, deadline TEXT,
  recurrence TEXT NOT NULL CHECK(recurrence IN ('none','daily','weekly','monthly')),
  anchor INTEGER,                        -- day of month for monthly
  completed_on TEXT, successor_id INTEGER);

CREATE TABLE daily_focus (               -- up to three focus tasks per day
  day TEXT NOT NULL, slot INTEGER NOT NULL CHECK(slot BETWEEN 1 AND 3),
  task_id INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
  PRIMARY KEY(day,slot), UNIQUE(day,task_id));

CREATE TABLE areas (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE);
CREATE TABLE project_areas (
  project_id INTEGER PRIMARY KEY REFERENCES lists(id) ON DELETE CASCADE,
  area_id INTEGER NOT NULL REFERENCES areas(id));
CREATE TABLE task_order (
  task_id INTEGER PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE,
  rank INTEGER NOT NULL CHECK(rank>0));

CREATE INDEX idx_tasks_list_id ON tasks(list_id);
CREATE INDEX idx_tasks_completed ON tasks(completed);
CREATE INDEX idx_tasks_due_date ON tasks(due_date);

-- Revision history, see SYNC-REVISIONS.md
CREATE TABLE sync_identity (
  singleton INTEGER PRIMARY KEY CHECK(singleton=1),
  workspace TEXT NOT NULL, device TEXT NOT NULL);
CREATE TABLE sync_revisions (
  operation TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL);  -- JSON
CREATE TABLE sync_outbox (
  operation TEXT PRIMARY KEY NOT NULL REFERENCES sync_revisions(operation));
CREATE TABLE sync_task_identity (
  local_id INTEGER PRIMARY KEY, task TEXT UNIQUE NOT NULL,
  head TEXT UNIQUE NOT NULL REFERENCES sync_revisions(operation));
CREATE TABLE sync_project_identity (
  local_id INTEGER PRIMARY KEY, project TEXT UNIQUE NOT NULL,
  head TEXT UNIQUE NOT NULL REFERENCES sync_revisions(operation));
CREATE TABLE sync_entity_head (
  kind TEXT NOT NULL, entity TEXT NOT NULL,
  head TEXT NOT NULL REFERENCES sync_revisions(operation),
  PRIMARY KEY(kind,entity));
```

Every task has exactly one `task_plans` row. Dates are `yyyy-MM-dd` local
civil days; `due_time` is `HH:mm` and is only meaningful with `due_date`.
`notes` is at most 262144 characters so one revision fits the transport
limit. `completed_on` is the civil day of completion; `successor_id` points
at the next occurrence created by completing a recurring task. Plan rules
(valid schedule, deadline not before start, recurring tasks have a start)
and the uniqueness of focus slots are checked by the store on every write
and again over the whole database before a snapshot or backup is produced.

The table name `lists` is historical; in the product and in JSON it is
always called a project.

## 4. Backup JSON (`taskly-backup` version 2)

The host's `export-backup` and the store's `candidate-export-v2` produce one
JSON object:

```json
{"format":"taskly-backup","version":2,
 "sequence":[["areas",0],["lists",2],["tasks",5]],
 "lists":[[1,"Home",null,null,"2026-12-01T10:00:00+08:00"]],
 "tasks":[[...]],"areas":[[...]],"project_areas":[[...]],
 "task_plans":[[...]],"daily_focus":[[...]],"task_order":[[...]]}
```

Each table is an array of rows; each row is an array in the column order of
§3, with SQL NULL as JSON `null`. `sequence` preserves the AUTOINCREMENT
counters so restored ids are never reused. Import validates every row
(ids, text lengths, dates, plan rules, foreign keys), and the whole restore
runs in one transaction; any failure leaves the target unchanged. Limits:
5 MiB of JSON and 30 000 rows per table. A restore starts a new revision
identity space: the previous revision history and outbox are discarded and
every restored project, task, focus day and the order receive a fresh
identity and an initial revision, so other devices see the restored state
as new entities rather than edits of entities they may still hold.

Version 1 backups are not accepted.

## 5. Snapshots

A snapshot is a standalone copy of the whole database produced with
SQLite `VACUUM INTO`. It is written to a staging file and published only
after it passes `PRAGMA integrity_check`, the version check and the live
invariant check. `export` never modifies the source; `recover` never
modifies the snapshot and never overwrites an existing destination.

## 6. Exclusive access

A database is opened by one process at a time. The process first takes a
lease in `~/.taskly/planning-locks` keyed by the database path, then checks
for `-wal`, `-shm` and `-journal` sidecars. Sidecars mean another writer
did not close cleanly; the open is refused with exit code 4 and the lease
is released. The lease is held until the connection closes. A read-only
command takes the same lease.

## 7. Config (`config.ini`)

Lines of `key = value` under `[taskly]`. Only the desktop host writes it
(`set_setting`), and only for known keys: `language` (`zh` | `en`),
`theme` (`system` | `light` | `dark`), window behaviour, the global
shortcut and the update-check timestamp. Nothing in it affects the database
or its selection.

## 8. Conformance

`racket/tests/planning-store-test.rkt`, `planning-live-integrity-test.rkt`
and `planning-backup-test.rkt` pin the schema, the invariants and the
backup format. `planning-lease-test.rkt` pins §6.
