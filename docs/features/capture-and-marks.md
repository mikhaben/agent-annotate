# Capture and marks

A user picks what to capture, then draws pen strokes, arrows, rectangles and numbered pins over it. Each gesture saves a screenshot of the target with its marks.

## Sub-features

- `pick` chooses Entire screen, Window or Region in the picker and starts recording.
- `draw` arms a tool, takes one gesture and screenshots the target.
- `history` covers undo, redo, Clear marks and the eraser, across screenshots.
- `pause` stops taking gestures until Resume recording.
- `cancel` closes the session from the recording dock, or, when it holds unsaved video or a failed voice take, stops a waiting copy and opens review.

## How a user gets there

- **⇧⌘A** by default, the menu bar item `Agent Annotate…`, launching or reopening the app, or the [capture link](capture-link.md), all open the picker.
- Picker buttons `Entire screen`, `Window`, `Region`, then `Start` or Return. Esc or `Cancel` closes the picker.
- Recording dock buttons by accessibility label: the tool names, `Undo`, `Redo`, `Clear marks`, `Pause` and `Resume recording`, `Cancel`.
- With the recording dock focused, keys **P**, **A**, **B**, **N**, **E** arm pen, arrow, rectangle, pin and eraser; **⌘Z** and **⇧⌘Z** undo and redo; Esc disarms a tool. These are defaults that [Shortcuts](shortcuts.md) can change or remove.

## Where it lives

- [AnnotateApp.openPicker](../../Sources/AgentAnnotateKit/App.swift#L112) and [startCapture](../../Sources/AgentAnnotateKit/App.swift#L208): picker flow and the start of a session; [key](../../Sources/AgentAnnotateKit/App.swift#L715) routes keys through the current [Shortcuts](shortcuts.md).
- [PickerDock](../../Sources/AgentAnnotateKit/Picker.swift#L6) and [SelectionView](../../Sources/AgentAnnotateKit/Picker.swift#L57): picker controls and the window and region selection overlay.
- [CaptureSession](../../Sources/AgentAnnotateKit/Session.swift#L4): gestures, scenes (one screenshot per scene), pause and the export order.
- [NativeCapture](../../Sources/AgentAnnotateKit/Capture.swift#L96): ScreenCaptureKit lookup and screenshots, excluding Agent Annotate's own windows.
- [History](../../src/lib.rs#L93) in the Rust core: marks per scene with undo and redo, reached from Swift through [Marks](../../Sources/AgentAnnotateKit/Marks.swift#L38).

## How to prove it

Preconditions: `make check` builds; the fixture uses synthetic frames, never the screen.

- **Geometry and gestures.** `./build/AgentAnnotateFixture --check` maps a Retina region, draws on two scenes, erases, undoes, redoes, clears and pauses through the real session, overlay and dock. It also drags a region across the edge between two synthetic displays, a click without a drag and a one-point region. It prints `Swift geometry, gesture, history, review, pause and cancellation checks passed`.
- **Last gesture.** `--last-gesture` presses Return during a drag and expects both marks in the copy.
- **Picker and history regressions.** `--review-regressions` covers a display change clearing a Region selection, Esc routing, an earlier scene staying off the live overlay, and Cancel keeping an unsaved movie.
- **Rust history.** `cargo test --locked` covers scene-preserving erase, undoable clear, rectangle hit testing and the eraser reaching both ends of a pin 100 badge.
- **Live.** Owner only: grant Screen Recording, open the picker with its shortcut on each mode and draw with each tool. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check` runs all of the above except the live step.

## Gotchas

- The drawing overlay passes clicks through until a tool is armed, and again after each gesture. A click that "did nothing" with no tool armed is expected.
- A screenshot is taken after mouse-up, asynchronously. Code that acts on the session after a gesture waits through `afterCurrentGesture`, not on mouse-up.
- Erasing the last mark of a scene removes that screenshot from the export. Undo brings it back.
- Pin numbers count across the whole session, so pin 3 names one place even with several screenshots. Numbers of three or more digits widen the badge into a capsule.
