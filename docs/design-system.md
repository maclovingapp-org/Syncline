# Syncline design system: Strata

Owner direction (build prompt, 13 Nov 2026): Syncline draws its own interface, not Liquid Glass or the
Macloving glass window, and must not resemble any other Macloving app. The starting idea, kept: **rock strata**.
A task is two columns of layered rock, one per side, joined across a seam like the two limbs of a fold
(a *syncline* is a fold whose layers sag in the middle). Where the folders differ, the layers don't line up
and the changes show as coloured stretches of rock. The preview list uses the same colours.

Code: `App/Sources/Design/DesignSystem.swift` (tokens: colour roles, type scale, spacing, radii, motion),
`Controls.swift` (every control), `Glyphs.swift` (the glyph set and the menu bar icon). Views never use literals.

## Where the palette comes from

The app icon (`Design/make_icon.py` → `Design/syncline-icon.svg`): strata bent into a syncline, split by a
dark seam into two sides whose layers line up. Its layers are chalk `#EFE8DA`, sandstone `#D9A976`,
ochre `#C3842F`, ironstone `#9E4E37`, slate `#4E5C67` and deep slate `#2F3A43` on bedrock `#252E36`.
The interface takes those, softened for large areas.

## Colour roles

| Role | Light | Dark | Used for |
|---|---|---|---|
| `ground` | chalk paper #F4EFE6 | bedrock #192026 | Window |
| `sidebar` | #EAE3D6 | #20282F | Task list |
| `panel` | #FBF8F2 | #252E36 | Folder plates, cards, the off segment |
| `field` | #FFFFFF | #141A1F | Text fields |
| `selectedRow` / `hoverRow` | #E2D9C8 / #EDE6D9 | #33404A / #2A343C | Selection, hover |
| `ink`, `ink2`, `ink3` | #1E252B, #465058, #525B63 | #EFE8DA, #C9C1B3, #B6AFA2 | Text: primary, secondary, tertiary |
| `hairline` | #D8CEBC | #343F48 | Rules between strata (decorative only) |
| `edge` | #7D7464 | #8A96A0 | Control outlines (3:1) |
| `focus` | dark ochre #8A5A1C | ochre #E0A552 | Focus rings, the focused task bar |
| `primary` / `onPrimary` | slate #33414C / #F6F1E7 | sand #E3C9A0 / #192026 | Primary button, switches on, selected segment and chip |
| `danger` | ironstone #9E4E37 | #C97558 | Destructive buttons, problem marks |
| `ok`, `warning` | #4F6B3A, #8A5A1C | #A6C48A, #E0A552 | Status marks (always with a word) |

**Band colours (one per kind of change):** copy sandstone, replace ochre, delete slate, move pale slate,
conflict ironstone, in step stone. Each band has its own text colour and a 1 pt edge so pale bands read
against the ground; colour is never the only cue (every band also carries its word: Copy, Replace…).

| Band | Light fill / text | Dark fill / text |
|---|---|---|
| Copy | #D9A976 / #1E252B | #C99A68 / #161C21 |
| Replace | #C3842F / #1E252B | #C3842F / #161C21 |
| Delete | #4E5C67 / #F6F1E7 | #7C8D99 / #11161A |
| Move | #AFBAC2 / #1E252B | #5E6E7A / #F6F1E7 |
| Conflict | #9E4E37 / #F6F1E7 | #C97558 / #161C21 |
| In step | #DDD5C6 / #1E252B | #3A454E / #EFE8DA |

**Increase Contrast** variants darken (light) or lighten (dark) `ink2`, `ink3`, `hairline`, `edge`, `focus`,
`primary` and `selectedRow` (`NSColor.syncline(light:dark:lightHigh:darkHigh:)`). The window is always solid,
so Reduce Transparency changes nothing.

## Contrast (WCAG 2.x), measured 13 Nov 2026

`python3 Design/contrast.py`. Text needs 4.5:1, controls and focus rings 3:1. Every pair passes. Band fills
against the ground are below 3:1 for the pale bands; they are not the only cue (word labels, edges), and text on
every band passes.

## Light
| colour | ground | sidebar | panel | field | selectedRow |
|---|---|---|---|---|---|
| ink #1E252B | 13.5 | 12.1 | 14.6 | 15.5 | 11.1 |
| ink2 #465058 | 7.2 | 6.5 | 7.8 | 8.2 | 5.9 |
| ink3 #525B63 | 6.0 | 5.4 | 6.5 | 6.9 | 4.9 |
| hairlineStrong #7D7464 | 4.0 | 3.6 | 4.4 | 4.6 | 3.3 |
| focus #8A5A1C | 5.2 | 4.6 | 5.6 | 5.9 | 4.2 |
| primary #33414C | 9.2 | 8.2 | 9.9 | 10.5 | 7.5 |
| switchOff #7D7465 | 4.0 | 3.6 | 4.3 | 4.6 | 3.3 |

| band | fill vs ground | text on band |
|---|---|---|
| copy #D9A976 | 1.9 | 7.3 |
| replace #C3842F | 2.8 | 4.9 |
| delete #4E5C67 | 6.0 | 6.1 |
| move #AFBAC2 | 1.7 | 7.8 |
| conflict #9E4E37 | 5.1 | 5.2 |
| same #DDD5C6 | 1.3 | 10.6 |

onPrimary on primary: 9.3

## Dark
| colour | ground | sidebar | panel | field | selectedRow |
|---|---|---|---|---|---|
| ink #EFE8DA | 13.5 | 12.3 | 11.3 | 14.4 | 8.7 |
| ink2 #C9C1B3 | 9.2 | 8.4 | 7.7 | 9.8 | 6.0 |
| ink3 #B6AFA2 | 7.6 | 6.9 | 6.3 | 8.1 | 4.9 |
| hairlineStrong #8A96A0 | 5.4 | 4.9 | 4.6 | 5.8 | 3.5 |
| focus #E0A552 | 7.6 | 6.9 | 6.4 | 8.1 | 4.9 |
| primary #E3C9A0 | 10.3 | 9.3 | 8.6 | 11.0 | 6.7 |
| switchOff #8B969F | 5.5 | 5.0 | 4.6 | 5.8 | 3.5 |

| band | fill vs ground | text on band |
|---|---|---|
| copy #C99A68 | 6.5 | 6.8 |
| replace #C3842F | 5.2 | 5.5 |
| delete #7C8D99 | 4.8 | 5.3 |
| move #5E6E7A | 3.1 | 4.7 |
| conflict #C97558 | 4.8 | 5.0 |
| same #3A454E | 1.7 | 8.0 |

onPrimary on primary: 10.3

## Type

Work Sans (bundled variable font, SIL OFL 1.1, `App/Resources/Fonts`), one family for everything; numbers use
its tabular figures (`.monospacedDigit()`). Sizes scale with Dynamic Type and the app's Text Size setting
(Standard, Large, Larger). Sentence case everywhere, no uppercase labels.

| Token | Size / weight | Use |
|---|---|---|
| `display` | 28 semibold | First-launch heading |
| `title` | 20 semibold | Task name, sheet titles, dialog titles |
| `heading` | 15 semibold | Section headings, empty states |
| `body` / `bodyMedium` | 13 regular / medium | Text, buttons |
| `label` | 12 medium | Field labels, chips, segments |
| `small` | 12 regular | Secondary lines |
| `caption` / `captionMedium` | 11 | Third lines, band labels |
| `number`, `bigNumber` | 13 / 22 medium, tabular | Counts |

## Space, shape, motion

4-point grid: 2, 4, 8, 12, 16, 24, 32. Sidebar 248 pt. Rows 34 to 38 pt. Controls 28 pt high (24 compact).
Corners are small because rock is flat: 3 pt (bands, chips), 5 pt (controls), 8 pt (panels). Motion: 0.18 s
ease-out for state changes, a 0.32 s low-bounce spring for settling; Reduce Motion turns both off.

## Controls (all in `Controls.swift`)

- **Buttons** (`SynclineButtonStyle`): primary is a filled slate block (sand at night), one per screen;
  secondary is a panel block with a 1 pt `edge` outline; quiet has no fill until pressed; destructive is
  ironstone. Disabled controls fade to 45% and the reason is shown beside them.
- **Switch** (`SynclineSwitchStyle`, the default toggle style in forms): 34 × 20; off is an outlined panel
  track with a `switchOff` knob; on is a solid `primary` track with a light knob. Keeps the toggle role.
- **Segmented** (`Segmented`): two to four options; the selected one is a filled slate block.
- **Fields** (`.synclineField()`): a white (bedrock at night) field, 1 pt `edge`, 2 pt `focus` while editing.
- **Number stepper** (`NumberStepper`): − value + with a unit; adjustable for VoiceOver.
- **Band chips** (`BandChip`): the change filter, each with its band swatch, word and count.
- **Status** (`StatusLabel`): a shape and a word: dot (ok), diamond (warning), square (problem), ring (neutral),
  arc (busy). Never colour alone.
- **Progress** (`StrataProgress`): a 4 pt stratum filling with slate; indeterminate while reading folders.
- **Decision card** (`DecisionCard`): over a dimmed window, for the mass-change guard and deleting a task.
- **Menus** use the system menu with Syncline's button as the label (`SynclineMenu`).

## Glyphs

`Glyphs.swift`: Syncline's own set on one 16 pt grid with one 1.5 pt stroke and round ends: plus, minus,
play, stop, pause, eye, folder, disk, network, arrows, shield, clock, pulse, plug, gear, archive, filter,
check, cross, warning, skip, reverse, chevrons, search, list, restore, finder, strata, edit, trash, bell.
The menu bar icon is three sagging strata split by a seam, drawn as a template image.

## The window

- **Sidebar**: the tasks, each with a mini strata mark (aligned when in step, offset when something needs
  attention), name, state in words, and mode and schedule. The background agent's state sits at the foot.
- **Header**: task name, mode tag, Edit, and Preview (or Cancel and Sync while a preview is up, or Stop).
  Below it the two folder plates (side, volume, folder, path, availability) joined by the mode's arrow.
- **Strata**: one layer per top-level folder (the eight biggest, then "Everything else"), thickness by the
  number of files on that side, joined across the seam by a fold. Changes grow from the seam outwards in band
  colours. Without a preview it shows the memory of the last run, all in step. Small windows get a shorter stack.
- **Changes / History / Archive** tabs (⌘1 to ⌘3). Changes is the preview: band chips with counts, a name
  filter, then one row per change (band edge, kind, name, folder and size, direction, the person's override),
  and a footer with the totals and Sync. History is the run log in plain words. Archive lists archived runs
  and their files with Restore and Show in Finder.

## What stays system-drawn

Menus and context menus, Open panels, the window's traffic lights and scroll bars, alerts for errors, the
shared About window (MaclovingKit, never restyled), and the onboarding template's icons (it takes SF Symbol
names only) and its completion tile.

## Accessibility

Custom controls keep native roles (button, toggle, adjustable), labels and values. The strata canvas exposes one
element per layer ("Photos: 108 files on the left, 108 on the right, in step"). Every change row is one
element with its kind, name, direction and override, and its menu as actions. Keyboard: arrows move in the
task list and the change list, Space skips or includes, ⌥⌘S skip, ⌥⌘R reverse, ⌘R preview, ⌘↩ sync, ⌘.
stop, Return and Escape in dialogs. Undo (⌘Z) reverts overrides.

## Decisions

- 13 Nov 2026: Strata look, Work Sans, colours from the icon (this document). The owner reviews it later;
  screenshots are in `docs/design-review/`.
