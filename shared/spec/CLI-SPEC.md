# Taskly CLI Specification (Contract)

The command line gives people and agents the same planning model the desktop
app uses. It is one Racket module, `racket/taskly/planning-cli.rkt`, run
directly from a checkout (or from the wrapper `scripts/taskly.cmd` /
`scripts/taskly.sh`):

```
racket racket/taskly/planning-cli.rkt help
racket racket/taskly/planning-cli.rkt init --db NEW.sqlite
racket racket/taskly/planning-cli.rkt recover SNAPSHOT.sqlite --db NEW.sqlite
racket racket/taskly/planning-cli.rkt upgrade OLD.sqlite --db NEW.sqlite
racket racket/taskly/planning-cli.rkt export NEW.sqlite --db CURRENT.sqlite
racket racket/taskly/planning-cli.rkt METHOD 'JSON_OBJECT' [--db PATH | --selection FILE]
```

- Output on success is exactly one JSON value plus a newline on **stdout**.
- Output on failure is `{"ok": false, "error": "<message>", "exitCode": N}`
  on **stderr**, and nothing on stdout.
- `--` ends flag parsing; everything after it is a positional. Use it when
  the JSON object is passed by a shell that would otherwise touch it.
- Every JSON object must contain exactly the fields listed below. Missing
  and extra fields are both validation errors.
- IDs are positive integers below 2^53. Days are `yyyy-MM-dd` in the local
  time zone (1900–2100). Times are `HH:mm`.

## Choosing the database

| Target | How |
|---|---|
| Explicit file | `--db PATH` |
| The database named by a selection file | `--selection FILE` (planning methods only) |
| The database the desktop app currently uses | neither flag; reads `~/.taskly/planning-selection.json` |

`--db` and `--selection` together are a validation error. `init`, `recover`,
`upgrade` and `export` always need an explicit `--db`, because they create or copy a
file rather than operate on the selected database.

The CLI never changes the desktop selection or any preference.

## Exclusive access

A planning database has one writer at a time. Every CLI command takes the
same local lease the desktop app uses (`~/.taskly/planning-locks`) before it
opens the file, and releases it when it finishes. If the desktop app or
another command holds the lease, the command fails with exit code 4 without
touching the file. Read methods (`snapshot`, `search`, `detail`) open the
database read-only but still take the lease, because a journal left behind
by an open writer cannot be read consistently.

Close the desktop app before running a command against its database.

## Exit codes

| Code | Meaning | Examples |
|---|---|---|
| 0 | success | |
| 1 | unexpected error | internal exception |
| 2 | validation failure | unknown method, wrong JSON fields, invalid plan, bad date |
| 4 | database error | missing or non-planning file, busy lease, failed integrity check |

## File operations

| Method | Arguments | Result |
|---|---|---|
| `init` | `--db NEW.sqlite` | creates an empty database; `{"status":"prepared"}` |
| `recover` | `SOURCE.sqlite --db NEW.sqlite` | copies a verified snapshot into a new file; `{"status":"prepared"}` |
| `upgrade` | `OLD.sqlite --db NEW.sqlite` | converts a database written by Taskly 0.1–0.3 into a new verified copy (DATA-FORMAT §2); `{"status":"prepared"}` |
| `export` | `NEW.sqlite --db CURRENT.sqlite` | writes a verified standalone snapshot of `CURRENT`; `{"status":"exported"}` |

`init`, `recover` and `upgrade` never overwrite an existing destination. `export`
opens the source read-only and never modifies it. `upgrade` copies the source
and its journals before reading, so a crashed 0.2 writer cannot block it. A
source that fails verification is rejected with exit code 4.

## Planning methods

Each method takes one JSON object and returns one JSON value.

| Method | Request | Result |
|---|---|---|
| `snapshot` | `{"day","view","project","completed"?}` | the state object (below); `completed` (host only, default `false`) keeps completed tasks in the list |
| `counts` | `{"day"}` (host only) | `{"views":{"inbox":n,"today":n,"upcoming":n,"anytime":n,"someday":n,"logbook":n},"projects":[{"id":1,"count":n}]}`: open tasks per view and per project, for navigation badges |
| `search` | `{"day","keyword"}` | the state object, tasks matching the keyword |
| `detail` | `{"id"}` | one task detail |
| `create` | `{"title","project","plan"}` | the created task detail |
| `save` | `{"id","draft"}` | the saved task detail; `draft` has the detail fields except `id`, `createdAt`, `completed`, `completedOn` |
| `complete` | `{"id","day"}` | `{"successorId": <id or null>}` |
| `reopen` | `{"id"}` | `{"status": "..."}` |
| `focus` | `{"id","day"}` | `{"status": "..."}`; toggles the task's place in the day's focus list |
| `create-project` | `{"name","area"}` | `{"id"}` |
| `update-project` | `{"id","name","area"}` | `{"ok": true}` |
| `delete-project` | `{"id"}` | `{"ok": true}`; its tasks are kept and detached |
| `reorder` | `{"id","neighbor"}` | `{"ok": true}`; moves `id` after `neighbor` |
| `delete` | `{"id"}` | `{"deleted": true}` |
| `sync/outbox` | `{}` | revisions this device has not published yet (see `SYNC-REVISIONS.md`) |
| `sync/state` | `{}` | `{"entities":[...],"pending":[...]}` |
| `sync/conflicts` | `{}` | entities with more than one head |
| `sync/import` | `{"revisions":[...]}` | the new state after importing one batch |
| `sync/resolve` | `{"kind","entity","expected","chosen"}` | the new state; `expected` is the exact current head list, `chosen` the head to keep |

`project` and `area` are `null` when absent. Completing a recurring task
creates the next occurrence once and returns its id in `successorId`;
completing the same occurrence again is idempotent.

## Directory exchange

Every planning method records a revision. These commands move revisions
between devices through a folder that a file sync tool or the user copies.
The database must be selected with `--db`, `--selection` or the desktop
selection, like planning methods.

| Method | Arguments | Result |
|---|---|---|
| `sync-bind` | `--directory ROOT` | creates `ROOT/taskly-sync-v1-<workspace>`; `{"status":"bound"}` |
| `sync-publish` | `--directory ROOT` | writes every outbox revision as one JSON file; `{"published": <count>}` |
| `sync-receive` | `--directory ROOT` | imports every revision file in one transaction; `{"pending": <count of revisions waiting for parents>}` |

`sync-bind` never replaces an existing directory. `sync-publish`
acknowledges a revision only after its file is written and read back.
`sync-receive` never writes revisions to the outbox.

### Plan object

```json
{"schedule":"inbox","start":null,"deadline":null,"recurrence":"none","anchor":null}
```

- `schedule`: `inbox` | `anytime` | `someday` | `dated`
- `start`, `deadline`: a day or `null`. Only `dated` tasks have `start`.
  `deadline` may not precede `start`.
- `recurrence`: `none` | `daily` | `weekly` | `monthly`; needs `start`.
- `anchor`: day of month 1–31, only for `monthly`.
- `inbox` and `someday` tasks have neither a deadline nor a recurrence.

### Task detail

```json
{"id":1,"project":null,"title":"...","notes":null,"priority":0,"tags":[],
 "subtasks":[{"text":"...","done":false}],"url":null,"dueTime":null,
 "createdAt":"2026-12-22T09:00:00+08:00","completed":false,
 "plan":{...},"completedOn":null}
```

`priority` is 0 none · 1 low · 2 medium · 3 high. `dueTime` is a reminder
time that needs a deadline; clearing the deadline clears the time.

### Snapshot

```json
{"day":"2026-12-22",
 "tasks":[{"id":1,"project":null,"title":"...","completed":false,"priority":0,
           "rank":null,"plan":{...},"completedOn":null}],
 "projects":[{"id":1,"name":"...","icon":null,"color":null,"area":null}],
 "focus":[1,2],
 "review":{"completed":[],"remaining":[],"inbox":[1]}}
```

`view` is one of `all`, `inbox`, `today`, `upcoming`, `anytime`, `someday`,
`logbook`, `project`. With view `project`, `project` names the project.
Views other than `logbook` and `all` list open tasks only; pass
`completed: true` to include completed tasks (the desktop's "Show
completed" checkbox).
`focus` lists the day's focus tasks in order; `review` lists the task ids
completed today, still due today, and waiting in the inbox.

## Quick capture text (desktop and `quick-capture`)

The desktop quick-add field and the host-only `quick-capture` method accept
free text. One date or time expression is removed from the title and becomes
the task's deadline (an `anytime` task); plain text creates an inbox task.
Only two shapes are recognised:

| Text | Meaning |
|---|---|
| `@10am`, `@10:30pm`, `@now` at the end | a time today, or tomorrow if it has passed; may be followed by `tomorrow` or a weekday (`fri`) |
| `+30m`, `+2h`, `+1d`, `+2w`, `+1M` anywhere | minutes, hours, days, weeks or 30-day months from now |

A pure date or duration of a day or more leaves no reminder time; minutes,
hours and `@time` set it. Anything that looks like a date but does not
match stays part of the title.

## Tests

`racket/tests/planning-cli-test.rkt` covers the module through
`run-planning-cli`. `racket/tests/planning-lease-test.rkt` covers the
lease and the foreign-file refusals.
