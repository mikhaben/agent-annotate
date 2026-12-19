# Shortcuts

Every keyboard shortcut is an editable default. `Settings → Shortcuts` records a new combination, removes one or restores the defaults, and the menu, the Links text and the dock tooltips follow.

## Sub-features

- `defaults` are, in the page's groups: Capture, all of which work everywhere: Open the picker ⇧⌘A; Select a window, Select a region and Capture the screen have none and show `Not set`. Tools: Use the app V (or hold Space), Pen P, Arrow A, Rectangle B, Pin N, Laser L, Eraser E, New screenshot S. Edit: Undo ⌘Z, Redo ⇧⌘Z. Session: Start, then finish Return; Pause or resume ⇧⌘P; Cancel Esc; Voice on or off M.
- `record` starts on a click. Esc cancels; Delete or the × after the key removes the shortcut. Only a changed row with a default shows a reset control, between the key and the ×, and Restore defaults resets everything with Undo.
- `rules` require ⌘, ⌃ or ⌥ for the everywhere shortcuts, or a function key F1–F20 on its own, and refuse reserved combinations. A combination another command uses shows "Already used by X" with `Reassign`.
- `global` registers the four capture shortcuts with macOS, each on its own. A removed shortcut is unregistered and the menu shows none; a failed registration shows on its row and leaves the others working. ⌘Q and the picker's own Return, Esc, Space and Tab never change.

## How a user gets there

- `Settings… ⌘,` → Shortcuts. Each row's field records on click; `Reassign`, `Reset <command> shortcut`, `Disable <command> shortcut` (the ×) and `Restore defaults` act on the rows.
- The menu bar menu shows the current keys beside `Annotate…`, `Select a window`, `Select a region` and `Capture the screen`, and Links names the picker shortcut.

## Where it lives

- [KeyCombo](../../Sources/AgentAnnotateKit/Shortcuts.swift#L4), [Command](../../Sources/AgentAnnotateKit/Shortcuts.swift#L117) and [Shortcuts](../../Sources/AgentAnnotateKit/Shortcuts.swift#L217): combinations, commands, defaults, reserved keys and storage under `shortcuts` in user defaults. Letters match by character, with the key code as the fallback on non-Latin layouts.
- [CarbonHotKeys](../../Sources/AgentAnnotateKit/Shortcuts.swift#L274): the global registration, behind the [HotKeys](../../Sources/AgentAnnotateKit/Shortcuts.swift#L268) seam.
- [AnnotateApp.applyShortcuts](../../Sources/AgentAnnotateKit/AppSettings.swift#L180): registers the capture shortcuts and updates the menu, Links and dock tooltips.
- [AnnotateApp.key](../../Sources/AgentAnnotateKit/App.swift#L195): routes dock and picker keys through the current shortcuts.
- [ShortcutsPage](../../Sources/AgentAnnotateKit/ShortcutsPage.swift#L176): recording, conflicts, reset, remove and restore.

## How to prove it

Preconditions: `make check` builds; `FakeHotKeys` in [VoiceRig](../../Tests/AgentAnnotateFixture/VoiceRig.swift) records registrations, so no check registers a real global hot key.

- **Edit and register.** `--shortcuts` records new combinations, refuses reserved ones and a modifier-less everywhere shortcut, reassigns a conflict, removes and resets rows, checks that only changed rows offer reset with × next to the key, restores defaults with Undo, and checks the registrar, the menu, Links and the tooltips after each step. It then assigns, reassigns, refuses and removes the three shortcuts that start unset. `--select` presses all four. It prints `Shortcuts record, reserve, reassign, remove, reset, restore, register, fail visibly and cover the four global actions passed`.
- **Live.** Owner only: the real global registration of the four capture shortcuts from another app. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`.

## Gotchas

- A default never takes a key the user gave to another command. When S or M is already in use, New screenshot or Voice has no shortcut until the user records one.
- Stored shortcuts decode one at a time; an unreadable entry falls back to its default alone.
- Recording pauses the global shortcuts so pressing one records instead of opening the picker; leaving the page, closing the window or switching away from it ends recording and registers them again.
