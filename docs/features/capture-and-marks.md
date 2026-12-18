# Capture and marks

A user picks what to capture, then draws pen strokes, arrows, rectangles and numbered pins over it. Each gesture saves a screenshot of the target with its marks.

## Sub-features

- `pick` chooses Screen, Window or Region, Screenshots or Video, and Voice in the picker, preselects the last used target, dims outside it, and starts recording. Return pressed while the window list loads starts once the remembered window is found. The first Start without Screen Recording permission closes the picker and leaves only the macOS prompt.
- `draw` arms a tool that stays armed after each gesture and screenshots the target. `Use the app`, or holding Space, passes clicks through to the app underneath until Space is released, even over another app.
- `history` covers undo, redo and the eraser across screenshots. The eraser removes the marks a drag crosses; `Clear marks on this screen` clears the rest with an Undo notice.
- `pause` stops taking gestures, video and audio until Resume recording; the menu bar item says Paused. Opening Settings or History pauses too.
- `cancel` closes a session with no work at once and asks `Discard …?` with Keep and Discard when it holds screenshots, video, a voice take or instructions.
- `outcomes` covers a closed target window (pause, keep the screenshots, offer `Capture the screen` or `Finish`), an unplugged display (move to another display, pause and say so) and quitting while recording. Quit pauses, hides the overlay and asks: finish and copy, quit and keep in History with the live take's audio and the text so far, or cancel, which resumes. When a finish is declined the app stays open and says why.

## How a user gets there

- **⇧⌘A** by default, the Annotate menu bar item, launching or reopening the app, or the [capture link](capture-link.md), all open the picker. A second ⇧⌘A while the picker is open does nothing.
- Picker tabs `Screen`, `Window`, `Region`, the `Screenshots` and `Video` segments, `Voice`, then `Start` or Return. Esc or `Cancel` closes the picker.
- Recording toolbar buttons by accessibility label: `Captures`, `Use the app`, the tool names, `Eraser`, `Undo`, `Redo`, `Pause` and `Resume recording`, `Cancel`, `Finish`. Tooltips name each shortcut, such as `Pen · P`.
- With the recording dock focused, keys **V**, **P**, **A**, **B**, **N**, **L**, **E** arm Use the app, pen, arrow, rectangle, pin, laser (video only) and eraser; **⌘Z** and **⇧⌘Z** undo and redo; **⇧⌘P** pauses; Space held passes clicks through; Esc cancels. These are defaults that [Shortcuts](shortcuts.md) can change or remove.

## Where it lives

- [AnnotateApp.openPicker](../../Sources/AgentAnnotateKit/AppPicker.swift#L17), [restoreLastTarget](../../Sources/AgentAnnotateKit/AppPicker.swift#L68) and [startCapture](../../Sources/AgentAnnotateKit/AppPicker.swift#L241): picker flow, the remembered target and the start of a session; [key](../../Sources/AgentAnnotateKit/App.swift#L182) routes keys through the current [Shortcuts](shortcuts.md).
- [PickerDock](../../Sources/AgentAnnotateKit/Picker.swift#L38) and [SelectionView](../../Sources/AgentAnnotateKit/Picker.swift#L96): picker controls and the window and region selection overlay with its dimming.
- [RecordingDock](../../Sources/AgentAnnotateKit/RecordingDock.swift#L110): the recording toolbar, the captures stack and the microphone level.
- [DrawingOverlay](../../Sources/AgentAnnotateKit/Overlay.swift#L119) and [DimPanel](../../Sources/AgentAnnotateKit/Overlay.swift#L184): the drawing surface and the dim outside the target.
- [CaptureSession](../../Sources/AgentAnnotateKit/Session.swift#L4): gestures, the armed tool, scenes (one screenshot per scene), pause and the export order.
- [SceneShots](../../Sources/AgentAnnotateKit/SceneShots.swift#L48): the PNG, the marked export image and the small toolbar image of each screenshot, made off the main actor and reused until its marks change. [PixelBudget](../../Sources/AgentAnnotateKit/PixelBudget.swift#L4) bounds the decoded screenshots a session holds at once.
- [dockNotice](../../Sources/AgentAnnotateKit/AppRecording.swift#L116), [targetLost](../../Sources/AgentAnnotateKit/AppRecording.swift#L408) and [screensChanged](../../Sources/AgentAnnotateKit/AppRecording.swift#L450): the notice above the toolbar, a closed window and a display change.
- [decideQuit](../../Sources/AgentAnnotateKit/AppFinish.swift#L573): quitting while recording or while History saves.
- [NativeCapture](../../Sources/AgentAnnotateKit/Capture.swift#L114): ScreenCaptureKit lookup and screenshots, excluding Annotate's own windows.
- [History](../../src/lib.rs#L130) in the Rust core: marks per scene with undo, redo and trail erase, reached from Swift through [Marks](../../Sources/AgentAnnotateKit/Marks.swift#L45).

## How to prove it

Preconditions: `make check` builds; the fixture uses synthetic frames, never the screen.

- **Geometry and gestures.** `./build/AgentAnnotateFixture --check` maps a Retina region, draws on two scenes with a tool that stays armed, passes clicks through with Use the app, erases a trail, clears the screen, undoes, redoes and pauses through the real session, overlay and dock. It also drags a region across the edge between two synthetic displays, a click without a drag and a one-point region. It prints `Swift geometry, gesture, history, review, pause and cancellation checks passed`.
- **Last gesture.** `--last-gesture` presses Return during a drag and expects both marks in the copy.
- **Regressions.** `--review-regressions` covers a display change clearing a Region selection, Esc asking before discarding work, an earlier scene staying off the live overlay, Cancel with video and the eraser trail.
- **Outcomes.** `--journey` covers the window closing, the display being unplugged, quit while recording, from review, with a live take and while a result lands, the pause and hidden overlay behind the quit question, Settings pausing, the first permission request, Return before the window list, a rebuilt dim after a display change, Space passing clicks through, Laser only in video, the menu bar label, the microphone level and the picker keys and last target.
- **Screenshots.** `--screenshots` pushes 12 captures through a budget of 2.5 captures and requires the peak under the limit, every decoded capture released, and each image with its own pixels and marks.
- **Rust history.** `cargo test --locked` covers scene-preserving trail erase, rectangle hit testing and the eraser reaching both ends of a pin 100 badge.
- **Live.** Owner only: grant Screen Recording, open the picker with its shortcut on each mode and draw with each tool. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check` runs all of the above except the live step.

## Gotchas

- A tool stays armed after a gesture. Clicks reach the app underneath only with Use the app or while Space is held.
- A screenshot is taken after mouse-up, asynchronously. Code that acts on the session after a gesture waits through `afterCurrentGesture`, not on mouse-up.
- A landed screenshot is kept compressed, plus one 100-pixel image for the toolbar. A capture that would pass the 256 MB decoded budget waits for an earlier one to be encoded, so its gesture stays pending a little longer.
- Erasing the last mark of a scene removes that screenshot from the export. Undo brings it back.
- Pin numbers count across the whole session, so pin 3 names one place even with several screenshots. Numbers of three or more digits widen the badge into a capsule.
- Any display change pauses recording. Only a removed target display moves the session.
