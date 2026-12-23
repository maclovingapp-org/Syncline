<p align="center">
  <a href="https://macloving.app/apps/syncline"><img src="docs/icon.png" width="128" height="128" alt="Syncline app icon"></a>
</p>

<h1 align="center">Syncline for Mac</h1>

<p align="center"><strong>Keep two folders in step on your Mac, an external disk or a network share, and see every change before it happens.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/syncline"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/syncline">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

Mirror, two-way or backup sync between two folders, with a full preview of every copy, replacement and deletion before anything changes.

<!-- screenshot: docs/screenshot-light.png and docs/screenshot-dark.png go here once they exist -->

## What it does

Syncline keeps two folders in step. Pick a left and a right folder, on this Mac, an external disk or a network share, and choose how they relate: Mirror makes the right an exact copy of the left, Two-way carries changes in both directions, and Backup copies new and changed files without ever deleting on the right.

Every manual run starts with a preview that lists each copy, replacement, deletion, move and conflict. You can filter it, skip or reverse any item, and settle conflicts before you choose Sync. Replaced and deleted files go to a dated archive beside the folder, or to the Trash, so you can restore them later.

Tasks can also run on their own: every few minutes or hours, at set times of day, when a disk is connected, or when files change. A small background agent runs them with the window closed, and a disk that isn't connected is reported as not available, never treated as empty.

Use it to:

- Keep a backup disk or network share matching your working folder
- Work on two Macs' folders and bring the changes together
- Know exactly what will be copied, replaced or deleted before it happens
- Get back a file that a sync replaced or removed

## Features

- **Three modes:** Mirror makes the right folder an exact copy of the left. Two-way copies changes from either side to the other. Backup copies new and changed files to the right and never deletes there.
- **Preview every change:** Before a manual run you see each copy, replacement, deletion, move and conflict. Filter by kind or name, and skip or reverse any item.
- **Conflicts handled your way:** When a file changed on both sides in two-way mode, keep both, let the newer one win, or leave it for you to decide.
- **Archive instead of losing files:** Replaced and deleted files go to a dated archive folder beside your folder, or to the Trash. Restore them from the Archive tab, and old archives can be removed after a set number of days.
- **Schedules and triggers:** Run a task every few minutes or hours, at times of day, when a disk is connected, or when files change. Scheduled runs work with the window closed, and can ask for your review first.
- **Safety checks:** A missing disk is reported as not available, never as empty. The first two-way run never deletes, and a run that would delete or replace more than a set share of files (25% by default) stops and asks.
- **Safe copying:** Files are written under a temporary name and moved into place, so an interrupted copy never leaves a half-written file. Renamed files and folders are moved instead of copied again.
- **Everything about a file is kept:** Dates, permissions, Finder tags, extended attributes, resource forks and symlinks survive the copy. You can also verify each copy with a checksum.
- **Filters:** Include or exclude files by name, extension, size or folder, and choose whether hidden files are synced.
- **Menu bar and history:** See each task's state from the menu bar, get a notification when a run fails or finishes, and read every past run in plain words in History.

## Install

1. [Download Syncline](https://macloving.app/download/syncline) from macloving.app.
2. Open the disk image and drag Syncline to Applications.
3. Open it. Syncline checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon

### Permissions

| Permission | Why |
| --- | --- |
| Files and Folders | macOS asks the first time Syncline reads a folder in Desktop, Documents, Downloads, or on a removable or network volume you chose. |
| Full Disk Access | Only if a folder you chose is protected by macOS and can't be read. Syncline explains why and opens the right System Settings pane. |
| Background item (Login Items) | Added when a task gets a schedule, disk or file-change trigger, so it can run with the window closed. Removed when no task needs it. |
| Notifications | Asked when you save a task that notifies you when a run fails or finishes. |

## Privacy

- **Network:** Syncline makes no network connections of its own. It reaches network shares only when you choose one as a folder, and checks macloving.app for app updates.
- **Your data:** Your tasks, run history and the record of each task's last run stay on your Mac. The run history names files that had a problem, and it stays on your Mac too.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### What happens if my backup disk isn't connected when a task runs?

Syncline checks that the folder exists and that it's on the same disk as when you chose it. If not, the task shows as not available and nothing is copied or deleted.

### Can I get back a file that a sync replaced or deleted?

Yes. Replaced and deleted files go to a dated archive folder beside your folder (or to the Trash, if you choose). Restore them from the task's Archive tab.

### Does Syncline need to stay open for scheduled tasks?

No. A small background agent runs scheduled, disk and file-change tasks with the window closed, and only while some task has one of those triggers.

### Will a two-way sync delete files the first time?

No. The first two-way run never deletes anything, and any run that would delete or replace more than the task's limit stops and asks you first.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/Syncline.git
cd Syncline
open Syncline.xcodeproj
```

Pick the **Syncline** scheme, choose your own team under Signing & Capabilities, and press Run.

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) explains how the code is laid out and tested.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/Syncline/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [ArchiveKit](https://macloving.app/apps/archivekit): A focused archive studio for the Mac.
- [DietPDF](https://macloving.app/apps/dietpdf): Make PDFs smaller without losing what matters.
- [Maestro PDF](https://github.com/maclovingapp-org/maestropdf): Read, edit and sign PDFs, all on your Mac.
- [Mountwell](https://github.com/maclovingapp-org/Mountwell): Put S3 buckets, SFTP servers and WebDAV shares in Finder's sidebar and work with them like a drive.

See [all apps](https://macloving.app/apps).

## License

Syncline is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and Syncline names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
