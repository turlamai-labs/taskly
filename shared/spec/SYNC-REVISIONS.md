# Task revision reconciliation — internal implementation slice

Status: experimental host-neutral core for #213, not an external or
persistent wire-format commitment. Current V6 runtime and data schema remain
unchanged. Both Directory and Server will use this logical behavior.

The first reducer accepts a finite set of immutable JSON task revisions from
one workspace. Each has exactly version (1), workspace, task, operation,
device, parents and value. IDs are 32 lowercase hexadecimal characters;
parents are a sorted unique list of operation IDs. A null value is a retained
deletion tombstone; an object is a complete logical task revision. The
future V6 adapter must allocate persistent identities and validate full
business records before application. No public import path accepts this
payload today.

Exact replays are idempotent. A reused operation ID with different content,
malformed revision, foreign workspace, cross-task parent or known cycle
is rejected. A revision with missing or incomplete ancestry remains
pending and cannot supersede a ready head. Ready revisions not referenced
by any ready child are the heads. One live head is active, one tombstone
is deleted, multiple heads are a conflict. Delete/edit is a conflict,
not an automatic deletion. Explicit resolution references all observed
heads, and any other concurrent head remains visible. Ordering is by
opaque IDs only for deterministic output, never as conflict priority.

The reducer returns sorted tasks with all heads and sorted pending
revisions. The same revision set yields the same result regardless of
arrival order or retries; pending is not synchronized success. This
whole-set reducer is the first executable model, not a scalable durable
log: transactional outbox, history compaction, identity migration, domain
validation, authentication/encryption, directory publication, transport and
actual V6 application remain separate implementation work. Do not enable
sync or claim provider support based on this test alone.
