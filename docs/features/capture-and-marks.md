# Capture and marks

A user picks what to capture, then draws pen strokes, arrows, rectangles and numbered pins over it. Each gesture saves a screenshot of the target with its marks.

## Sub-features

- `pick` dims every display and starts recording with one action. In Window, the window under the pointer is lit, outlined and named, and a click starts. In Region, a drag shows its size beside the pointer and releasing it starts; a drag under 4 points in either direction selects nothing. In Screen, the display under the pointer is lit and a click starts. Return starts whatever is lit.
- `last used` lights the target of the last capture, marked `Last used`, when the picker opens in that mode, until the pointer moves 4 points. A window is found again by its number and app, else by its app. The mode, Screenshots or Video, and Voice are remembered across launches.
- `pick outcomes` cover a window that closed before the click (the bar names it and the next window lights up), a display change (the drag is dropped and the overlay covers the new layout) and missing Screen Recording permission (the first start closes the picker and leaves only the macOS prompt).
- `draw` arms a tool that stays armed after each gesture and screenshots the target. `Use the app`, or holding Space, passes clicks through to the app underneath until Space is released, even over another app.
- `screenshots` decides which marks share a screenshot. While a tool stays armed, every mark joins the same one, whatever moves underneath, and it keeps the picture behind the newest mark. A visit to the app (Use the app, Space, or Pause and Resume) ends it: its marks fade as soon as a tool is armed again and the next mark starts a new screenshot. A change of the captured size ends it too. `New screenshot`, the + beside the captures stack, does the same without a visit and is off while no marks are on screen. The first mark of each screenshot flashes the target and raises the count.
- `history` covers undo, redo and the eraser across screenshots. Undo or redo that reaches a screenshot no longer on screen first shows its marks, and the next press changes them. The eraser removes the marks a drag crosses. `Clear marks on this screen`, off while there are none, removes them all, and Undo brings them back.
- `pause` stops taking gestures, video and audio until Resume recording. The button turns into a red play button and the menu bar item says Paused; no notice appears. Opening Settings or History pauses too.
- `cancel` closes a session with no work at once and asks `Discard …?` with Keep and Discard when it holds screenshots, video, a voice take or instructions. While it asks, any toolbar button only answers Keep.
- `outcomes` covers a closed target window (pause, keep the screenshots, offer `Capture the screen` or `Finish`), an unplugged display (move to another display, pause and say so) and quitting while recording. Quit waits for a mark whose screenshot is still being taken, then pauses, hides the overlay and asks: finish and copy, quit and keep in History with the live take's audio and the text so far, or cancel, which resumes. When a finish is declined the app stays open and says why.

## How a user gets there

- **⇧⌘A** by default, `Annotate…` in the menu bar menu, launching or reopening the app, or the [capture link](capture-link.md), all open the picker in the last mode. A second ⇧⌘A while the picker is open does nothing.
- `Select a window` and `Select a region` open it in that mode, or switch it when it is open. `Capture the screen` starts at once on the display under the pointer and leaves the picker's mode and last target alone. All three are in the menu bar menu and can get a [shortcut](shortcuts.md). While a capture runs they do nothing.
- The bar at the bottom of the display with the pointer holds `Window`, `Region`, `Screen`, then `Screenshots` and `Video`, then `Voice` when a provider key is saved, then `Cancel`. It fades out during a drag. Space or Tab steps through the modes. During a drag, holding Space moves the region and Shift makes it square. Esc drops a drag first, then closes the picker.
- The recording toolbar is two bars side by side at the bottom of the display being captured. The left one holds, by accessibility label, `Use the app`, the tool names, `Eraser`, `Undo`, `Redo` and `Clear marks on this screen`. The right one holds `Captures`, `New screenshot`, `Voice` when a provider key is saved, `Pause` or `Resume recording`, `Cancel` and `Finish`, with the notice above both. The notice is for failures, refusals and results. A state shows on its button: `Resume recording` is red, `Voice` is a red crossed microphone while off, and `Finish` spins while it waits, with what it waits for in its label and tooltip. Review and the result notice replace both bars. Tooltips name each shortcut, such as `Pen · P`.
- With the recording dock focused, keys **V**, **P**, **A**, **B**, **N**, **L**, **E** arm Use the app, pen, arrow, rectangle, pin, laser (video only) and eraser; **S** starts a new screenshot; **M** turns [Voice](voice-notes.md) on or off; **⌘Z** and **⇧⌘Z** undo and redo; **⇧⌘P** pauses; Space held passes clicks through; Esc cancels. These are defaults that [Shortcuts](shortcuts.md) can change or remove.

## Where it lives

- [AnnotateApp.openPicker](../../Sources/AgentAnnotateKit/AppPicker.swift#L16), [captureScreen](../../Sources/AgentAnnotateKit/AppPicker.swift#L20), [lastPick](../../Sources/AgentAnnotateKit/AppPicker.swift#L111), [pickerKey](../../Sources/AgentAnnotateKit/AppPicker.swift#L186) and [start](../../Sources/AgentAnnotateKit/AppPicker.swift#L241): picker flow, the remembered target, the picker's keys and the start of a session; [key](../../Sources/AgentAnnotateKit/App.swift#L188) routes keys through the current [Shortcuts](shortcuts.md).
- [PickerDock](../../Sources/AgentAnnotateKit/Picker.swift#L50): the picker's bar.
- [SelectionOverlay](../../Sources/AgentAnnotateKit/Selection.swift#L89), [RegionDrag](../../Sources/AgentAnnotateKit/Selection.swift#L34) and [SelectionView](../../Sources/AgentAnnotateKit/Selection.swift#L313): what is lit, the drag's geometry and the mouse events of one display.
- [SpotlightView](../../Sources/AgentAnnotateKit/Spotlight.swift#L61) and [SpotlightPane](../../Sources/AgentAnnotateKit/Spotlight.swift#L234): the dim, hole, ring and labels of one display as Core Animation layers in its own panel.
- [RecordingDock](../../Sources/AgentAnnotateKit/RecordingDock.swift#L105): both bars of the recording toolbar in one view, with the captures stack and the Voice button, in the dock's [OverlayPanel](../../Sources/AgentAnnotateKit/Dock.swift#L156).
- [DrawingOverlay](../../Sources/AgentAnnotateKit/Overlay.swift#L4) and [InkView](../../Sources/AgentAnnotateKit/InkCanvas.swift#L156): the drawing surface. Finished marks are one picture in [InkSheet](../../Sources/AgentAnnotateKit/InkCanvas.swift#L79); the stroke being drawn and marks under the eraser are their own layers. A mark that lands or fades in stays a layer until the picture holding it is painted off the main actor.
- [InkEffects](../../Sources/AgentAnnotateKit/InkCanvas.swift#L360) and [Motion](../../Sources/AgentAnnotateKit/Motion.swift#L5): fading marks and the screenshot flash, in a window that screenshots and video leave out, and the durations, the curve and the Reduce Motion rule every animation shares.
- [DimPanel](../../Sources/AgentAnnotateKit/Spotlight.swift#L265): the dim outside the target, which takes over the picker's panels when a capture starts.
- [CaptureSession](../../Sources/AgentAnnotateKit/Session.swift#L4): gestures, the armed tool, scenes (one screenshot per scene), pause and the export order.
- [SceneShots](../../Sources/AgentAnnotateKit/SceneShots.swift#L29): the PNG, the marked export image and the small toolbar image of each screenshot, made off the main actor and reused until its marks or its picture change. A mark that lands replaces the picture as a whole, so work on an older one cannot come back. [PixelBudget](../../Sources/AgentAnnotateKit/PixelBudget.swift#L4) bounds the decoded screenshots a session holds at once.
- [dockNotice](../../Sources/AgentAnnotateKit/AppRecording.swift#L132), [targetLost](../../Sources/AgentAnnotateKit/AppRecording.swift#L409) and [screensChanged](../../Sources/AgentAnnotateKit/AppRecording.swift#L451): the notice above the toolbar, a closed window and a display change.
- [decideQuit](../../Sources/AgentAnnotateKit/AppFinish.swift#L574): quitting while recording or while History saves.
- [NativeCapture](../../Sources/AgentAnnotateKit/Capture.swift#L132): the on-screen window list, ScreenCaptureKit lookup and screenshots, excluding Annotate's own windows.
- [History](../../src/lib.rs#L130) in the Rust core: marks per scene with undo, redo and trail erase, reached from Swift through [Marks](../../Sources/AgentAnnotateKit/Marks.swift#L51).

## How to prove it

Preconditions: `make check` builds; the fixture uses synthetic frames, never the screen.

- **Geometry and gestures.** `./build/AgentAnnotateFixture --check` maps a Retina region, draws on two scenes with a tool that stays armed, passes clicks through with Use the app, erases a trail, clears the screen, undoes, redoes and pauses through the real session, overlay and dock. It prints `Swift geometry, gesture, history, review, pause and cancellation checks passed`.
- **Picker.** `--select` sends mouse events and keys to the real overlay on two synthetic displays: overlapping windows, a window across two displays, drags over a display edge, small drags, Space, Shift and Esc, `Last used`, the crosshair, keyboard focus, 200 drag steps without a redraw and Reduce Motion. Through the app it starts each mode, reopens it after a relaunch on the same defaults, closes a window before the click, changes displays during a drag, refuses permission, fades and moves the bar, presses the four global shortcuts, and checks that recording keeps the overlay's panels. It prints `Window, region and screen selection, … passed`.
- **Picker renders.** `make fixture OUT=build/fixture` writes `overlay-*.png`: each mode, a drag, `Last used` and the moment after the start.
- **Screenshots and the toolbar.** `--toolbar` changes the picture between two marks and requires one screenshot with both marks and the newest picture; moves and resizes the target; visits the app in each of the three ways and requires the old marks gone at once and a new screenshot for the next mark; drives S and +; undoes across screenshots and draws again, which must leave the finished one's picture alone; compares the drawing layers with the exported marks; requires a drag over 100 marks to leave the finished picture and the toolbar alone and prints its timings; and covers what each bar holds and where it stands, Clear and its Undo, the paused, Voice off and waiting buttons with no notice, the countdown and the fades. [Voice](voice-notes.md) and the [preview](history.md) have cases there too.
- **Last gesture.** `--last-gesture` presses Return during a drag and expects both marks in the copy.
- **Regressions.** `--review-regressions` covers Esc asking before discarding work, an earlier scene staying off the live overlay, Cancel with video and the eraser trail.
- **Outcomes.** `--journey` covers the window closing, the display being unplugged, quit while recording, from review, with a live take and while a result lands, the pause and hidden overlay behind the quit question, Settings pausing, a rebuilt dim after a display change, Space passing clicks through, Laser only in video, the menu bar label and the microphone level.
- **Screenshots.** `--screenshots` pushes 12 captures through a budget of 2.5 captures and requires the peak under the limit, every decoded capture released, and each image with its own pixels and marks. It also makes the first of two pictures finish last and draws, undoes and finishes before an older image is done; the result must hold the newest picture each time.
- **Rust history.** `cargo test --locked` covers scene-preserving trail erase, rectangle hit testing and the eraser reaching both ends of a pin 100 badge.
- **Live.** Owner only: grant Screen Recording, open the picker with its shortcut on each mode and draw with each tool. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check` runs all of the above except the live step.

## Gotchas

- The pen is armed as soon as a capture starts, so the second half of a double-click on a window or screen is ignored within the system's double-click time.
- A non-activating panel can take the keyboard while another app stays active. The overlay panel under the pointer is the key window, because AppKit applies a view's crosshair only in the key window, and it gives the keyboard back before it fades out.
- A tool stays armed after a gesture. Clicks reach the app underneath only with Use the app or while Space is held.
- The video stream records the drawing window, so nothing half-faded may live there. Fades belong in `InkEffects`.
- Undo can show a screenshot that has ended. It never takes new marks, because its picture is from before the visit: its marks leave as the next stroke starts.
- A screenshot is taken after mouse-up, asynchronously. Code that acts on the session after a gesture waits through `afterCurrentGesture`, not on mouse-up.
- A landed screenshot is kept compressed, plus one 100-pixel image for the toolbar. A capture that would pass the 256 MB decoded budget waits for an earlier one to be encoded, so its gesture stays pending a little longer.
- Erasing the last mark of a scene removes that screenshot from the export. Undo brings it back.
- Pin numbers count across the whole session, so pin 3 names one place even with several screenshots. Numbers of three or more digits widen the badge into a capsule.
- Any display change pauses recording. Only a removed target display moves the session.
