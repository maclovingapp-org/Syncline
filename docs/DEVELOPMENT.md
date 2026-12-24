# Working on Syncline

## What keeps your files safe

- A destination that isn't mounted is "not available", never "empty": each run checks that the folder exists,
  that its disk is mounted, and that it's the same disk (volume UUID) as when the folder was chosen.
- The first two-way run never deletes. A run that would delete or replace more than a set share of a side's
  files (25% by default) stops and asks; a scheduled run that trips it changes nothing and notifies you.
- Copies are written to a temporary `.syncline-partial-…` name beside the destination and renamed (or
  atomically swapped) into place, so a failed or killed copy never leaves a half-written file under the real
  name. Leftovers are cleaned up on the next run.
- Everything about a file is kept: data, modification and creation dates, permissions and flags, extended
  attributes (Finder tags, resource forks), ACLs, and symlinks as symlinks (`copyfile`, `COPYFILE_ALL`).
  APFS clones are used when both folders are on one volume.
- Optional: read each copy back and compare SHA-256 checksums; compare every same-size pair by checksum.
- Cloud placeholders (iCloud Drive files that are only online) are skipped with a note unless the task
  downloads them.

## Architecture

```
Packages/SynclineCore/
  Sources/SynclineCore/      the engine, no interface code
    SyncTask.swift           tasks, modes, filters, triggers, options
    Scanner.swift            folder walk (off the main actor; reports what it could not read), filters, placeholders, partial files
    Planner.swift            comparison: one-way, two-way three-way merge, moves by file ID, conflicts
    Plan.swift               the plan, overrides, counts, the mass-change guard, the memory records
    Executor.swift           copies, swaps, moves, deletes, archive, verification, progress, cancellation
    Archive.swift            archive location, listing, restore, pruning
    Availability.swift       volume identity: not mounted, different disk, missing folder, permission
    Storage.swift            tasks.json, memory snapshots, run logs, status, task locks, notification inbox
    Engine.swift             prepare (check, scan both sides at once, compare) and execute (run, memory, log)
    Schedule.swift           next run times
  Sources/SynclineServices/  FSEvents watcher, the agent's scheduler, distributed signals
  Tests/SynclineCoreTests/   Swift Testing suites on real fixture folders (the five acceptance journeys)
App/Sources/                 SwiftUI app: Design/ (tokens, controls, glyphs), Model/, Views/, Debug/
Agent/                       the background agent and its launchd plist
```

The app and the agent share `SyncEngine`. A per-task `flock` keeps one run at a time across both. The agent
is installed with `SMAppService.agent` only while some task runs on its own; it reloads when `tasks.json`
changes, keeps one timer for the next due task, one FSEvents stream per watching task and the workspace's mount
notifications (no polling). It hands notifications to the app through an inbox folder and a distributed
notification, starting the app hidden in the menu bar if needed.

## Data locations

`~/Library/Application Support/Syncline/`:

| Path | What |
|---|---|
| `tasks.json` | The task list (versioned JSON, atomic writes; a damaged file is set aside, a newer format is refused) |
| `Snapshots/<task>.memory` | The memory of each task's last good run (compact versioned binary, `SnapshotCodec.swift`) |
| `Logs/<task>.jsonl` | Run history, one line per run, last 500 kept |
| `Status/<task>.json` | Current state shared by the app and the agent |
| `Locks/`, `Notifications/` | Run locks, notifications waiting for the app |

Archives live beside your folders: `<folder> (Syncline Archive)/<date and time>/`.
Settings (menu bar item, text size, onboarding shown) are in the app's UserDefaults.

## Measurements

See `docs/Measurements.md`: 2 × 200,000 files compared in about 4 s, peak memory 257 MB, idle agent below measurable CPU.

## Permissions

See `docs/Permissions.md`. Not sandboxed, Hardened Runtime. Full Disk Access only when a chosen folder needs it;
notifications only when a task that notifies is saved; the background agent only while a task has a schedule.

## Build, run, test

```bash
script/build_and_run.sh            # Debug build, launch
script/build_and_run.sh --samples  # with sample folders (Debug only, never your real tasks)
script/build_and_run.sh --release  # Release build
script/test.sh                     # engine tests + app build
SYNCLINE_PERF=1 script/test.sh --core   # adds the 200,000-file benchmark
```

Requirements: Xcode 26 or later, XcodeGen (`project.yml` is the source of truth; the project is committed).
DerivedData lives in `~/Library/Developer/Xcode/DerivedData/Syncline-local` because this folder is on an SMB drive.

## Troubleshooting

- **"Not available"**: the folder's disk isn't connected, a different disk took its name, or the folder was
  moved. Connect the disk or edit the task to pick the folder again. Nothing is ever deleted because of it.
- **"Stopped for your OK"**: the mass-change guard. Open the task, preview, check the deletions, and sync
  (or raise the limit in the task's Checks).
- **Background runs don't happen**: Settings › Background shows the agent's state. If it needs approval,
  open Login Items and allow Syncline.
- **"Needs Full Disk Access"**: the folder is protected by macOS. Allow Syncline in Privacy & Security ›
  Full Disk Access.
- **Something odd**: History shows every run in plain words; `log stream --predicate 'subsystem == "com.macloving.syncline"'`
  shows the app's and agent's logs (no file names).
