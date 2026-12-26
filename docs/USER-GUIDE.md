# Taskly User Guide

**English** · [简体中文](USER-GUIDE.zh-CN.md)

Taskly is a local-first planning tool: capture things into the Inbox, schedule them for today or a later date, group them by project, and keep a Logbook of what is done. The data is one SQLite file at a location you pick.

## Current status

Development preview, not for sale. Commercial terms will be published when an official desktop release goes on sale.

## Platforms and installation

Preview builds are provided for macOS, Windows and Linux. Pick the asset that names your system and CPU; mobile and watch apps are not delivered yet.

Download from the [product page](https://taskly.jrtx.site/), which serves the files through `dl.jrtx.site`, or from [official Releases](https://github.com/turlamai-labs/taskly/releases) when that host is unreachable; choose an asset that names your system and architecture, read the release notes and verify the bundled checksum file. Assets or platforms that are not listed are not delivered. Preview builds may lack an operating-system publisher signature or notarization; do not turn off system security protection to install them.

- Windows: the x64 MSI integrates with the Start menu and Apps & Features; the ZIP is portable. The preview MSI is not Authenticode-signed (no code-signing certificate has been purchased), so publisher trust and SmartScreen reputation are below a production standard. Installing the MSI replaces Taskly 0.2.x (the line before 0.1.0): the old entry and its files are removed first; data under your user directory is kept.
- macOS: open the DMG and drag Taskly to Applications. Packages are Developer ID signed and notarized; if Gatekeeper still refuses, do not disable Gatekeeper.
- Linux: use the deb on Debian/Ubuntu, the rpm on Fedora-compatible systems, run the AppImage portably, or use the Flatpak (`flatpak --user install ./taskly-<version>-linux-<arch>.flatpak`; the bundle contains only the app and pulls the GNOME Platform runtime from the Flatpak remote on first install). System packages install a desktop entry and icon; upgrade and remove with the same package manager (or `flatpak --user update`).

## First use

1. The first start opens the main window in the "Welcome" state. Choose "Create new database" and pick a folder and file name; the app creates a new empty database there and never overwrites an existing file. "Manage database" opens an existing Taskly database instead. A new database opens straight into the Inbox; no account or cloud service is involved.
2. Type a task without sensitive information into "＋ Add task…" and press Enter. Open it, set a date and a project, click "Save". Quit and reopen Taskly and confirm the task and its date are still there.

## Day to day

- Sidebar: Inbox (unscheduled), Today, Upcoming (anything with a future date), Anytime (actionable, unscheduled), Someday (deferred, no deadline), Logbook (completed) and All. Below are areas and projects; "＋ New project" creates one, and "Edit" on a project row renames it, moves it to another area or deletes it (deleting a project keeps its tasks).
- Quick add: plain text is captured into the current view. A date command in the text becomes a deadline: a trailing `@10am`, `@10am tomorrow` or `@5pm fri`, or a `+30m`, `+2h`, `+1d`, `+2w` anywhere in the text. The task then goes to Anytime with that deadline and reminder time.
- Task details: the "Today / Tomorrow / Anytime / Someday" buttons schedule quickly; start and deadline are separate dates; "More options" holds repeat (daily / weekly / monthly), priority, tags, reminder time, link and subtasks. Completing a repeating task keeps the finished record in the Logbook and creates exactly one next occurrence.
- Today: up to three tasks can be marked as focus; "Review today" lists what was completed, what remains and what is still in the Inbox. Review never reschedules or completes anything by itself.
- Search includes completed tasks. Sorting offers default, manual, priority or date order; manual order moves a task only within its visible group.

## Data, backup and recovery

Tasks live in one SQLite file at the location you chose when creating or opening the database. The "Database" button at the top right of the main window offers: open an existing database, create a new database, export a full database backup, restore a backup as a new database, and upgrade a database written by Taskly 0.1–0.3 to a new copy. Every operation writes a separate file, never overwrites an existing one, and never switches the current database without your choice. When upgrading from 0.1–0.3, the start page shows "Previous database found"; click "Upgrade previous database", pick the old file once and choose where to save the copy. The old file is kept as it was, and lists, tasks, deadlines and notes carry over; switch to the copy with "Open existing database" afterwards. Older backup files cannot be imported directly: restore them with the old version first, then upgrade.

The selection record lives under `~/.taskly/`. To back up, quit all Taskly processes and copy the whole `~/.taskly/` directory together with the folder that holds the database file. Placing a database in a cloud-synced folder does not make simultaneous editing on several devices supported; multi-device sync is not provided.

## Keyboard and editing

The circle on a task row completes it; the title opens the details. In the details dialog "Save" or Enter submits, "Cancel" or Escape discards the draft; a failed save shows the error inside the form and keeps the draft. After deleting a task, "Undo deletion" appears at the bottom and restores the same task.

## Network, keys and privacy

The core features run locally and need no account. The update check and links you open yourself contact external services; database and diagnostic files may contain task titles and notes.

## Known limitations

Reminders are checked by the app once a minute and delivered as system notifications; automated acceptance covers the decision and hand-off logic, while the actual display of a system notification still needs confirmation on a real machine. Multi-device sync, boards and team collaboration are out of scope for now. Desktop packages do not yet ship a standalone CLI; see the README for the source CLI.

## Updates and uninstall

Back up your data, then read the target release notes. The app checks silently for updates after launch (automatic checking can be turned off in Settings → About) and can be checked manually there. When a newer version exists, the Settings button shows "Update" and the About section links to the releases page; the app does not download or install for you. Download the package for your platform, verify it against `SHA256SUMS`, then run the installer or unpack over the old version — upgrade deb/rpm and Flatpak copies with the system package manager (or `flatpak --user update`). Never bypass a failed signature check or overwrite the program with a file of unknown origin.

The DMG, MSI, deb/rpm and portable archives replace only the application files and must not modify `~/.taskly/`. If an update fails, quit all Taskly processes and reinstall the previous trusted build in the same installation form; the portable version can simply go back to the previous program folder. The complete rollback table per installation form is in the [update notes](../shared/spec/UPDATE.md).

Uninstall the Windows MSI from Apps & Features, delete Taskly from Applications on macOS, or use the package manager you installed with on Linux; the AppImage and ZIP are removed by deleting their files or folder. These operations deliberately keep `~/.taskly/` and never touch a database file you placed elsewhere; delete personal data only after confirming a backup.

## Getting help

Report problems in [GitHub Issues](https://github.com/turlamai-labs/taskly/issues), in Chinese or English. Include the version, system and architecture, installation channel, reproduction steps, expected and actual results. Reproduce with synthetic samples first; do not attach keys, license files, databases, original private documents or complete logs. Public support comes without a response-time commitment.

## Further reading

- [Detailed manual](../site/manual.html) (some sections still describe the 0.1 list interface and are being updated)
- [Data format](../shared/spec/DATA-FORMAT.md)
- [Update notes](../shared/spec/UPDATE.md)
- [Project notes and development entry points](../README.md)
- [Current license](../LICENSE)
