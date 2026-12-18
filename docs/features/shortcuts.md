# Shortcuts

Every keyboard shortcut is an editable default. `Settings → Shortcuts` records a new combination, removes one or restores the defaults, and the menu, the Links text and the dock tooltips follow.

## Sub-features

- `defaults` are: Open the picker (everywhere) ⇧⌘A; Pen P, Arrow A, Rectangle B, Pin N, Eraser E; Undo ⌘Z, Redo ⇧⌘Z; Copy capture Return; Disarm tool or open review Esc.
- `record` starts on a click. Esc cancels; Delete or the row's × removes the shortcut. A changed row shows a reset control, and Restore defaults resets everything with Undo.
- `rules` require ⌘, ⌃ or ⌥ for the everywhere shortcut, or a function key F1–F20 on its own, and refuse reserved combinations. A combination another command uses shows "Already used by X" with `Reassign`.
- `global` registers the picker shortcut with macOS. A removed shortcut is unregistered and the menu shows none; a failed registration shows on its row. ⌘Q and the picker's own Return and Esc never change.

## How a user gets there

- `Settings… ⌘,` → Shortcuts. Each row's field records on click; `Reassign`, `Reset <command> shortcut`, `Disable <command> shortcut` (the ×) and `Restore defaults` act on the rows.
- The menu bar item `Agent Annotate…` shows the current picker shortcut, and Links names it.

## Where it lives

- [KeyCombo](../../Sources/AgentAnnotateKit/Shortcuts.swift#L4), [Command](../../Sources/AgentAnnotateKit/Shortcuts.swift#L117) and [Shortcuts](../../Sources/AgentAnnotateKit/Shortcuts.swift#L180): combinations, commands, defaults, reserved keys and storage under `shortcuts` in user defaults. Letters match by character, with the key code as the fallback on non-Latin layouts.
- [HotKeys and CarbonHotKeys](../../Sources/AgentAnnotateKit/Shortcuts.swift#L224): the global registration behind a seam.
- [AnnotateApp.applyShortcuts](../../Sources/AgentAnnotateKit/AppSettings.swift#L239): registers the picker shortcut and updates the menu, Links and dock tooltips.
- [AnnotateApp.key](../../Sources/AgentAnnotateKit/App.swift#L715): routes dock and picker keys through the current shortcuts.
- [ShortcutsPage](../../Sources/AgentAnnotateKit/ShortcutsPage.swift#L183): recording, conflicts, reset, remove and restore.

## How to prove it

Preconditions: `make check` builds; `FakeHotKeys` in [VoiceRig](../../Tests/AgentAnnotateFixture/VoiceRig.swift) records registrations, so no check registers a real global hot key.

- **Edit and register.** `--shortcuts` records new combinations, refuses reserved ones and a modifier-less everywhere shortcut, reassigns a conflict, removes and resets rows, restores defaults with Undo, and checks the registrar, the menu, Links and the tooltips after each step. It prints `Shortcuts record, reserve, reassign, remove, reset, restore, register, fail visibly and keep picker keys passed`.
- **Live.** Owner only: the real global registration of the picker shortcut from another app. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`.

## Gotchas

- Stored shortcuts decode one at a time; an unreadable entry falls back to its default alone.
- Recording pauses the global shortcut so pressing it records instead of opening the picker; leaving the page, closing the window or switching away from it ends recording and registers it again.
