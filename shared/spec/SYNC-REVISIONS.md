# Revisions and device exchange

Status: part of the product since 0.4.0 (#213, #228). Every planning
database carries its revision history; the desktop host and the command
line exchange revisions through a directory. Server mode is not built.

## What a revision is

Every task, project, daily focus list and the manual task order is an
entity with a stable random 32-hex identity. A revision is one immutable
JSON object with exactly these fields:

| Field | Meaning |
| --- | --- |
| `version` | always `1` |
| `kind` | `task`, `project`, `focus` or `order` |
| `workspace` | 32-hex ID shared by all devices of one workspace |
| `entity` | 32-hex entity ID; for `focus` it is derived from the day, for `order` it equals the workspace ID |
| `operation` | 32-hex ID of this revision |
| `device` | 32-hex ID of the device that made the change |
| `parents` | sorted unique operation IDs this revision replaces; a first revision has `[]` |
| `value` | the complete entity value, or `null` for a deletion |

Values are complete snapshots, never patches. A task value holds the
editable detail (`project`, `title`, `notes`, `priority`, `tags`,
`subtasks`, `url`, `dueTime`, `plan`), the store-owned fields
(`createdAt`, `completed`, `completedOn`) and `successor` (the global ID
of the next occurrence of a repeating task, or `null`). A project value
holds `name`, `icon`, `color`, `area` and `createdAt`. A `focus` value
holds `day` and the focused task IDs in slot order; an `order` value
holds the ordered task IDs. Local integer IDs never travel.

Notes are limited to 262144 characters so one revision always fits in
the 1 MiB transport limit.

## Reconciliation

Revisions with all parents present are ready; others stay pending until
the missing parents arrive. Ready revisions that no other ready revision
references are the heads of their entity. One live head is active, one
tombstone is deleted, two or more heads are a conflict. Delete against
edit is a conflict, never an automatic deletion. Resolving a conflict
creates a new revision whose parents are exactly the observed heads; a
stale conflict set is refused. The reducer lives in `sync-revisions.rkt`
and has no SQLite, clock or filesystem dependency.

## The store

The planning database (application ID 1414744651, `user_version` 7) holds
the domain tables plus:

- `sync_identity`: the workspace and device IDs, fixed at creation;
- `sync_revisions`: every revision, keyed by operation ID;
- `sync_outbox`: local revisions not yet published;
- `sync_task_identity`, `sync_project_identity`: local row → global ID
  and the last materialized head;
- `sync_entity_head`: last materialized head for `focus` and `order`.

Every session mutation runs in one transaction with its capture: the
domain change, the new revision, the outbox entry and the identity head
commit together or not at all. A row without identity (written by a
restore or a raw import) is adopted with an initial revision on first
edit. Exact no-op edits emit no revision. A conflicting or deleted entity
cannot be edited until the conflict is resolved.

Capture covers every session command: create, quick capture, detail and
plan edits, move, complete (including the generated successor), reopen,
focus, reorder, delete, delete-with-undo and its undo, project create,
update and delete. Undoing a deletion is a new revision whose parent is
the tombstone. Deleting a project emits one revision per attached task
(project `null`) plus the project tombstone.

## Exchange

`publish` writes every outbox revision into the bound directory and
acknowledges only after the file is verified; `receive` imports every
canonical file in one transaction and materializes it. Materialization
runs projects first, then tasks, then focus and order lists; a repeating
task's successor link is resolved after all tasks of the batch exist.
Remote application never produces local revisions and never enters the
outbox. A received tombstone deletes the local row through the domain
function; a tombstone for an unseen entity allocates nothing.

Directory layout, staging and acknowledgement rules are unchanged from
the earlier transport: one `taskly-sync-v1-<workspace>` directory under a
trusted root, one immutable `<operation>.json` per revision, at most
1 MiB per file, never overwrite a different content under the same name.
This is local filesystem exchange; it is not a cloud service and carries
no authentication or encryption.

## Surfaces

| Surface | Calls |
| --- | --- |
| Session (`planning-session.rkt`) | `planning-sync-outbox`, `-state`, `-conflicts`, `-import!`, `-publish!`, `-receive!`, `-resolve!`, `-workspace` |
| Wire (`planning-rpc/json`) | `sync/outbox`, `sync/state`, `sync/conflicts`, `sync/import`, `sync/resolve` — paths never cross the wire |
| CLI | `planning sync-bind|sync-publish|sync-receive --directory ROOT`, plus the wire methods through `METHOD 'JSON'` |

Tests: `racket/tests/sync-test.rkt` runs two devices through the session,
wire and directory transport (create, lists, edit round trip, concurrent
edits, resolution, deletion, repeating completion, pending parents,
restore reset); `sync-revisions-test.rkt` covers the reducer.

## Not built

Server mode, history compaction, device rejoin after identity loss,
encryption and authentication, a conflict user interface, and materializing
a `focus` or `order` revision that lists tasks this device has not
received (those tasks are skipped until they arrive).
