# Syncline: capabilities and permissions

Syncline is **not sandboxed** (the brief: it must reach any folder, disk or share the person picks, and run
tasks from a background agent). It runs with the Hardened Runtime and asks for nothing up front.

| Capability | Mechanism | When it's asked for | Entitlement / key |
|---|---|---|---|
| Read and write the chosen folders | Plain file access (not sandboxed) | Never asked; the person picks folders in an Open panel or by dragging | none |
| Desktop, Documents, Downloads, removable and network volumes | macOS privacy prompts (TCC "Files and Folders") | macOS asks the first time Syncline (or its agent) reads such a folder | none |
| Protected folders (Mail, Messages, Safari data…) | Full Disk Access (TCC) | Only when a chosen folder can't be read: the editor and the preview explain why and offer "Open Full Disk Access" with the live status | none (granted in System Settings) |
| Scheduled, disk and file-change runs with the window closed | `SMAppService.agent` (launchd agent in the app bundle) | Registered when a task gets an automatic trigger, removed when none has one; macOS shows "Background item added" and lists it in Login Items | `Contents/Library/LaunchAgents/com.macloving.syncline.agent.plist` |
| Open at login | `SMAppService.mainApp` | Off by default; turned on in onboarding or Settings | none |
| Notifications | `UNUserNotificationCenter` (app only; the agent leaves notifications for the app) | When a task that notifies on failure or success is saved | none |
| Watching folders | FSEvents | Part of the agent; no permission | none |
| Updates and the Macloving sign-in | MaclovingKit (Sparkle, macloving.app) | Updates once the release key exists; sign-in only if Syncline becomes a membership app | `keychain-access-groups: $(AppIdentifierPrefix)com.airlystudio.macloving` |

Not used: App Sandbox, Accessibility, Input Monitoring, Screen Recording, microphone, camera, location,
Automation, a privileged helper, administrator rights, any network access of Syncline's own.

Data stays on the Mac: `~/Library/Application Support/Syncline/` (tasks, the memory of each task's last run,
run logs, status, notification inbox). Unified logs (`com.macloving.syncline`) carry counts and outcomes, never
paths, file names or contents.
