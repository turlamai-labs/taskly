# Contributing to Taskly

Thank you for looking under the hood. Taskly is source-available
(BUSL-1.1, see [LICENSE](LICENSE)): by submitting a pull request you
agree your contribution is licensed under BUSL-1.1, with the same MIT
change date as the rest of the Work.

## Ground rules

1. **The host contract is generated.** The typed route surface lives in
   `backend/main.rkt`. Changing it regenerates the checked-in client and
   route baseline with `raco glaze schema write` (`glaze-schema.json`) and
   `python3 scripts/gen-rpc-types.py` (`packages/core/src/rpc.ts`) in the
   same commit, and keeps `scripts/check-rpc-surface.py` green — generated
   files are build inputs, never hand-edit them. Tray strings live in
   `shared/i18n/{zh,en}.json`; both languages must keep exact key parity
   (`scripts/sync-i18n.sh --check`).
2. **One core, three callers.** The desktop worker, the command line and
   the tests all go through `planning-session.rkt` and `planning-wire.rkt`.
   Business rules never move into `apps/desktop/` or `backend/main.rkt`,
   and only `planning-store.rkt` issues SQL. A change to a JSON method
   updates `shared/spec/CLI-SPEC.md`, `planning-cli-test.rkt` and
   `planning-wire-test.rkt` in the same commit. Never weaken a requirement
   in `taskly-acceptance.rktd` to make a change green.
3. **Fail honestly.** Unopenable or busy databases exit 4 with the error on
   stderr; a denied notification permission disables reminders for the
   process; a failed update verification aborts and the running version
   keeps working. Report what failed and what to do next. No silent
   fallbacks.
4. **Privacy is a feature.** The signed update feed is the
   application's only network use. No telemetry, no accounts. New
   storage stays under the platform data directory (`~/.taskly/`,
   contract: `shared/spec/DATA-FORMAT.md`).
5. **Tests pin contracts.** If you change behavior a test covers,
   change the test in the same commit and say why.

## Before you push

```bash
raco test racket/tests backend/tests                        # core and host tests
scripts/sync-i18n.sh --check
bash scripts/check-release-version.sh
python3 scripts/check-update-feed-urls.py
python3 scripts/check-rpc-surface.py
bash scripts/check-dependency-pins.sh
pnpm install && pnpm -r run check && pnpm -r run build      # web UI
node --experimental-strip-types --test packages/core/tests/*.mjs apps/desktop/tests/*.mjs
```

These mirror the CI `core`, `host` and `frontend` jobs. The glaze host
builds and runs its real-window acceptance in its own CI jobs
(`acceptance.yml`); if you touch `backend/` or `apps/desktop/`, say
whether you were able to run `racket verify-planning-exclusive.rkt` and
`racket verify-planning-recovery.rkt` locally (they need a graphical
session).

## Areas that especially want help

- Production installer trust: Developer ID signing, notarization and
  the fresh-machine gates ([#80](https://github.com/turlamai-labs/taskly/issues/80))
- Keeping the Chinese user path in lockstep with the English one
  (`README.zh-CN.md`, `docs/USER-GUIDE.zh-CN.md`) — the language policy
  in [AGENTS.md](AGENTS.md) requires reciprocal updates

## Reporting issues

Include: OS + version, Taskly version (Settings → About), installation
shape (DMG / portable zip / MSI / AppImage / deb / rpm / tarball), steps
to reproduce, and for CLI issues the exact argv plus the JSON error. For
update failures, include the error text from the dialog (selectable on
macOS/Linux; "copy error" on Windows). Security issues go through
[SECURITY.md](SECURITY.md), not public issues.
