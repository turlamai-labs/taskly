# Task revision reconciliation — internal implementation slice

Status: experimental host-neutral core for #213, not an external or
persistent wire-format commitment. Current V6 runtime and data schema remain
unchanged. Both Directory and Server will use this logical behavior.

The first reducer accepts a finite set of immutable JSON entity
revisions from one workspace. An entity is a task or a project; each
revision has exactly version (1), kind ("task" or "project"), workspace,
entity, operation, device, parents and value. IDs are 32 lowercase
hexadecimal characters; parents are a sorted unique list of operation
IDs that must belong to the same kind and entity. A null value is a
retained deletion tombstone; an object is a complete logical entity
revision. The V6 adapter allocates persistent identities and validates
full business records before application. No public import path accepts
this payload today.

Exact replays are idempotent. A reused operation ID with different content,
malformed revision, foreign workspace, cross-entity parent or unknown kind or known cycle
is rejected. A revision with missing or incomplete ancestry remains
pending and cannot supersede a ready head. Ready revisions not referenced
by any ready child are the heads. One live head is active, one tombstone
is deleted, multiple heads are a conflict. Delete/edit is a conflict,
not an automatic deletion. Explicit resolution references all observed
heads, and any other concurrent head remains visible. Ordering is by
opaque IDs only for deterministic output, never as conflict priority.

The reducer returns sorted entities (tasks, then projects) with all heads and
sorted pending revisions. The same revision set yields the same result regardless of
arrival order or retries; pending is not synchronized success. This
whole-set reducer is the first executable model, not a scalable durable
log: transactional outbox, history compaction, identity migration, domain
validation, authentication/encryption, directory publication, transport and
actual V6 application remain separate implementation work. Do not enable
sync or claim provider support based on this test alone.

## Private durable journal

A separate, explicitly created local SQLite journal (application ID
1414744650, schema version 1) stores a fixed workspace/device identity,
immutable revisions keyed by operation ID, and a retryable outbox. It is
not the V6 task database and is never a cloud-synchronized file. Creation
publishes a new file without replacement; opening requires the expected
workspace/device and format. The host must allocate a private local path
and own its lifetime. Each journal operation serializes on its handle and
uses a SQLite transaction; complete input batches are reconciled before
publication. Local append atomically records a ready local revision and
its outbox entry. Imported revisions may be pending; foreign imports are
not queued again. Unknown revisions claiming the local device are refused;
exact echoes remain idempotent. Acknowledgement removes only known local
outbox entries, never revision history; retries do not recreate acknowledged
entries. Reopen validates integrity, identity and history. Outbox reads do
not acknowledge: the future transport must do so only after its durable
publication contract succeeds. No compaction, restore/rejoin, actual V6
mutation transaction, transport, encryption or cross-process coordination
is supplied by this slice. The whole-set reconciliation is intentionally
a correctness baseline, not a performance claim.

## Directory transport (local filesystem baseline)

Under an explicitly selected existing trusted directory, prepare a new
non-replacing taskly-sync-v1-<workspace ID> directory. Existing replicas
bind the same workspace directory; a missing or invalid directory is
an error, not an implicit new workspace. No provider API is used. One
immutable <operation ID>.json file contains the existing revision object;
canonical lowercase names bind the operation identity. The journal and
its SQLite sidecars remain outside this exchange. Publication stages a
file inside an owned temporary subdirectory, closes and verifies it,
then renames without replacement and reads back the canonical file.
An existing exact revision is an idempotent publication; mismatching or
invalid content is never overwritten. Acknowledge each operation only
after verified local publication. A later failure leaves the failed
operation and unprocessed outbox entries available for retry. This is
not cloud delivery acknowledgement or power-loss/fsync qualification.

Receive scans recognized canonical files, reads at most 1 MiB per
revision (plus one byte to detect overflow), rejects trailing data,
malformed objects, wrong workspace/name and invalid paths, then imports
one transaction. A child arriving before a parent remains pending.
Ignore unrelated names and staging entries. Provider conflict copies
with noncanonical names, placeholder/download availability, history
compaction and missing published files require explicit future recovery
and provider qualification; no claim that arbitrary concurrent
filesystem mutations are a security boundary. The host must select a
trusted directory, enforce platform permissions and own its lifetime.
No encryption, authenticated authorship, hostile filesystem protection,
background refresh, actual V6 mutation integration or remote receipt
status is implemented. This is a real filesystem exchange baseline,
not yet user-facing synchronization.

## Experimental task mutation capture

The first business integration uses a fresh, private experimental SQLite
file with application ID 1414744651 and version 7. Ordinary V5/V6 open
paths reject it; this is not a supported V7 release or migration. A
trusted scoped adapter reuses the actual V6 domain functions on this
connection only. The task tables, stable random 128-bit task/operation
IDs, local-to-global mapping and common revision/outbox tables live in
the same file and commit in the same transaction. A failed outbox
insert rolls back the business write, revision and identity changes.
Do not perform a second independent journal commit after a task write.

Capture covers fresh unassigned nonrecurring tasks: create, title/plan
edit, complete, reopen and delete. Full logical detail omits the local
integer ID; the local mapping survives deletion. Each change references
the prior head; exact no-op edits/completion do not emit another revision.
Refuse stale/out-of-band local edits. This intentionally excludes
project identities, recurrence/successor generation, restore, undo,
ordering/focus, remote application and directory publication from this
store. It has no registered host/API, no current V6 schema changes and
no exposed user migration. Tests use real domain commands and an injected
SQLite outbox failure to check transaction rollback across reopen.
Further work must implement actual remote application, complete domain
coverage and migration before any product enablement.

## Experimental business Directory round trip

The experimental private planning store now imports revision batches
and materializes causally complete single heads in the same transaction
as journal insertion. Validate every incoming task payload against the
currently supported exact unassigned/nonrecurring detail subset (default
notes/priority/tags/subtasks/URL/reminder time). Reject unsupported fields,
invalid completion day, creation timestamp or plan; failed application
rolls back the whole batch. Use existing create/save/complete/reopen/delete
domain functions, preserve originating creation timestamp and completion
day, and compare the final projection to the revision. Never transmit
local integer IDs or allocate a row for an unseen tombstone.

A conflict preserves the last materialized local projection (or no row
if none existed) and rejects ordinary local edits; the logical state
exposes all heads. Explicit selection of a head, including deletion,
requires the exact currently observed sorted conflict head IDs; it
creates a new revision referencing all those heads and materializes it
atomically. Imported operations never enter the local outbox. A later
concurrent head remains a conflict. No automatic field merge or conflict
UI. Local task IDs may differ across devices and a restored deleted
task may receive a new local ID. Check existing projection before
application to refuse out-of-band edits.

The same Directory publisher/reader is reused by the business store.
Verified local file publication precedes acknowledgement; receipt is an
atomic import plus materialization. The two-device disk fixture covers
different local IDs, create, concurrent edits, resolution, complete,
reopen, delete, replay and rollback. This is experimental local
filesystem functionality, not provider/phone hardware qualification,
security, migration, or production enablement.

## Full editable task detail (experimental nonrecurring, unassigned)

The trusted experimental command 'save takes local ID and the existing
editable detail shape (project, title, notes, priority, tags, subtasks,
url, dueTime, plan); project must be null and recurrence none. Local
save and remote projection use the same argument conversion and
existing V6 domain save/validation functions. Canonical strings, ordered
tags and ordered text/done subtask pairs, nullable notes/URL, priorities
0–3, and a valid HH:mm reminder only with a deadline are supported.
No extra fields, local IDs, completion/creation metadata in drafts,
noncanonical remote values or unsupported project/recurrence accepted.
Completion/reopen remain explicit commands. Whole-task revision conflict
semantics are unchanged; no field-level automatic merge. Full revision
size is bounded by the Directory transport's 1 MiB limit before local
commit or remote import, including ancestry/envelope. Invalid or
oversized input leaves task, revision history and outbox unchanged.
Test actual file exchange of all fields, clearing values, concurrent
edits/resolution, no-op, invalid pending import and oversized rollback.
Still experimental; no new public runtime, reminder delivery, project
identity, recurrence, migration, security or provider qualification.

## Project identity (experimental)

Projects are a second entity kind in the same revision envelope. The
experimental store keeps a separate project identity mapping (local row
to global project ID and head); create, rename/area change and delete are
captured as project revisions with the same one-transaction rule as
tasks. A project value is the canonical name, icon, signed ARGB color,
area name (or null) and creation timestamp. Area names are shared
strings, not synchronized entities.

A task value names its project by that global ID or null. The local
integer project ID never travels; each device resolves the global ID to
its own project row. Ordinary project deletion detaches tasks: the
deleting device emits a task revision (project null) for every attached
synchronized task besides the project tombstone, so other devices apply
the same detachment instead of rejecting the import as an out-of-band
change. A received tombstone deletes the local project through the
existing domain function.

A task revision may name a project this device has not yet received or
has already deleted; the task is unassigned locally until the project
arrives, and both sides of the out-of-band comparison drop such a
reference. Projects are materialized before tasks in every import. A
project whose name collides with a local project in the same area is
kept as a revision but not materialized until the name is free; it never
blocks the rest of the batch. Concurrent project edits are conflicts
resolved with the same explicit head selection as tasks. Still
experimental: no area identity, recurrence, ordering, migration, UI,
security or provider qualification.