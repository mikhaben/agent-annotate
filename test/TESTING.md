# Annotate testability contract

Features and how to prove each: [docs/features/README.md](../docs/features/README.md).

## Unit

- Rust core: `cargo test --locked`, tests inline in `src/lib.rs` and `src/notes.rs`. `make rust-check` adds `cargo fmt --check` and clippy with warnings denied.
- Swift has no XCTest or Swift Testing target. Swift behavior is checked by the `AgentAnnotateFixture` executable below, built with `-enable-testing` so it can `@testable import AgentAnnotateKit`.
- `make source-check` runs [check-source.py](../scripts/check-source.py): no comments in Swift, Rust or the C header, and no source file over 1000 lines.

## Targets

### fixture

Platform: macos
Driver: the `AgentAnnotateFixture` executable, offscreen AppKit with synthetic frames. No playbook in the test skill covers it.

**Launch** `timeout 2400 heavy -- make check` builds the Viky Engine bridge, the Rust library and the fixture, then runs every mode. Ready means each mode printed its pass line and the command exited 0. `heavy` is the maintainer's limiter for heavy jobs on one machine; without it, drop the prefix. `make fixture-binary` builds the fixture alone.
**Doctor** `./build/AgentAnnotateFixture --check` exits 0 on a fresh build.
**Auth** Not applicable.
**Seed / reset** Not applicable. Each check builds its own `AnnotateApp`, session and uniquely named pasteboard.
**Fixture** Synthetic CGImage frames stand in for ScreenCaptureKit. Uniquely named pasteboards stand in for the general pasteboard. For voice, [VoiceRig](../Tests/AgentAnnotateFixture/VoiceRig.swift) supplies scripted audio packets through a real engine lease, scripted transcription, scripted key verification, a scripted text transport for transformations, an in-memory key store, `FakeHotKeys` for the global shortcut, scripted microphone, screen and Accessibility permission, a scripted Space key, a scripted paste target and quit answer, a `RecordedArchive` standing in for History that can hold or refuse a save, a `RefusingPasteboard` for a failed clipboard write, recorded URL opens and isolated defaults. Video uses synthetic QuickTime clips written under `build/`. History checks use a `SessionStore` rooted under `build/history-fixture-*` that deletes instead of moving to the Trash, and the `reveal` seam records Show in Finder. It cannot play live ScreenCaptureKit streams, real microphone routes, real provider responses, the Keychain, a real ⌘V into another app or a real global hot key.
**Routes** One mode per area:

| Mode | Feature |
| --- | --- |
| `--check` | [Capture and marks](../docs/features/capture-and-marks.md): geometry, gestures, the armed tool, trail erase, review, pause |
| `--last-gesture` | [Review and finish](../docs/features/review-and-copy.md): Return during a drag, the result notice and what History receives |
| `--review-regressions` | [Review and finish](../docs/features/review-and-copy.md), [Video](../docs/features/video.md) in History and its soundtrack, picker regressions |
| `--public-interface` | [Review and finish](../docs/features/review-and-copy.md) output, [Capture link](../docs/features/capture-link.md) routing |
| `--voice` | [Voice notes](../docs/features/voice-notes.md) |
| `--settings` | [Settings](../docs/features/settings.md): General, Links, provider keys; [Voice notes](../docs/features/voice-notes.md) provider and model |
| `--transformations` | [Transformations](../docs/features/transformations.md) |
| `--journey` | Capture outcomes: paste back, clipboard failure, slow History save, quit, window closed, display unplugged, provider errors, refused key, toolbar, level meter, picker keys, result focus, Settings pausing, the first permission request, the menu bar, review's spoken lines, and the [Video](../docs/features/video.md) timeline and soundtrack |
| `--screenshots` | [Capture and marks](../docs/features/capture-and-marks.md) decoded capture budget, [Review and finish](../docs/features/review-and-copy.md) image order, late marks and a failed image |
| `--shortcuts` | [Shortcuts](../docs/features/shortcuts.md) |
| `--history` | [History](../docs/features/history.md): store, replace, saves off the main actor, crash recovery, saving again, save failures, unreadable sessions, retention, page, detail, viewer, Transcribe again |
| `--frames [pen, finish, eraser, laser, voice, video or history]` | Main-thread time per event and frame, described under [Frame times](#frame-times) |
| `--check-bundle-info <plist> <binary> <icon>` | [Capture link](../docs/features/capture-link.md) registration and bundle metadata |
| `--export <dock.png>` | Offscreen dock render plus a synthetic Capture v1 JSON on stdout |
| `--export-settings <dir>` | Offscreen `settings-*.png` renders of every Settings section, the History states, the transformation dialog and shortcut states, `viewer-history.png`, `viewer-unplaced.png` and `viewer-live.png`, and `dock-*.png` renders of the recording dock states, the result notices, the picker and review; run by `make fixture`, not `make check` |
| `--video-scratch <dir>` | [Video](../docs/features/video.md) scratch cleanup on SIGTERM; not run by `make check` |

**Handles** Accessibility labels set through `DockButton` and `setAccessibilityLabel` in `Sources/AgentAnnotateKit`. Fixtures find buttons by those labels.
**Run** `timeout 2400 heavy -- make check`. For the render: `timeout 900 heavy -- make fixture OUT=build/fixture`.
**Artifacts** `make check` writes only build output (`build/`, `.build/`, `target/`) and its console log. `make fixture` writes `$(OUT)/dock.png`, `$(OUT)/result.json`, `$(OUT)/settings-*.png`, `$(OUT)/viewer-*.png` and `$(OUT)/dock-*.png`.
**Cleanup** Nothing stays running. Video checks write their clips under `build/`, and History checks remove their `build/history-fixture-*` folders; `build/` is disposable.
**Evidence standards** Drive the real app objects (`AnnotateApp`, docks, `CaptureSession`, `VoiceRecorder`) through their actions and key handler, then read the result back from the pasteboard, files or the take. Replace only the system boundaries listed under Fixture.

### Frame times

`./build/AgentAnnotateFixture --frames` drives the real overlay, dock, History and viewer with 120 mouse events a second and prints the main-thread time of each event together with the layout, drawing and Core Animation commit it causes. One group runs alone when named, such as `--frames pen`. Windows are never ordered in: `CATransaction.flush()` still draws their layers at the scale of the display their frame is on, so nothing appears. A display scale that no connected display has is skipped and named.

- It fails over a limit: 10 MB held per screenshot, 100 ms of main-thread work for Finish or opening the viewer with 30 screenshots, 200 ms for opening review on them, 500 ms for opening 100 sessions, 60 views drawn per scroll step, 10 per viewer step, and any view drawn when History is focused with nothing changed. Time limits count processor time, so a busy machine does not trip them. Drawing with a tool has no limit.
- `make check` runs the `finish` and `history` groups.
- `longest work between` is the longest stretch the main thread worked between two events, such as a screenshot landing.
- `views drawn` counts `draw(_:)` calls of Annotate's views per event, and `overlay redrawn` the share of the drawing overlay they covered.
- It counts this process only. Work that layers hand to WindowServer needs a live run.
- The shipped app is a release build. Build the release fixture apart from the debug one, then run it alone on a quiet machine:

```sh
heavy -- swift build -c release --scratch-path .build/frames --product AgentAnnotateFixture -Xswiftc -enable-testing
heavy -- .build/frames/release/AgentAnnotateFixture --frames
```

## Decisions and learned rules

- Fixtures never open an audio device, touch the Keychain, make a network request, register a global hot key, write the general pasteboard, capture the screen, request a permission or launch the app bundle. The seams are `AnnotateApp.init(pasteboard:presentDock:environment:)` and `AppEnvironment`, which carries the key store, key verification, the text transport, voice services, defaults, window presentation, permission probes and requests, the Space key state, URL opening, the paste target and paste back, the quit question, the session archive, `reveal` for Show in Finder and the hot key registrar.
- `make check` never signs. Only `make` and `make bundle` sign: with the first Apple Development identity in the keychain, or ad hoc when there is none.
- Proving a new check fails happens in a `git archive` export under `/tmp` with a sibling `Viky` symlink, never by editing tracked files in a shared checkout.
- A modal `NSAlert` hangs a fixture, so outcomes report through dock notices. Replace `AnnotateApp.showAlert` before driving an error that `alert` shows. A failed start has no fixture coverage.

## Not covered

### Owner-only checks

These need the owner's machine, accounts or permissions. Agents do not run them.

- A live app run of the signed bundle from `make`: picker, every tool, Finish, the result notice and review on real screens.
- Screen Recording permission: first-run prompt with nothing of Annotate's over it, denial and the relaunch after granting.
- The quit question over a Screen target with the pen armed: visible, clickable, and answered by Return and Esc.
- Keyboard focus: typing reaches the app pasted into and stays there while the result saves; Esc closes the notice while it has focus.
- Holding Space, clicking another app and releasing Space arms the tool again.
- The real general pasteboard: paste a copy into an agent chat and confirm the text item comes before the PNGs.
- Paste back into the app you were in with Accessibility granted, and the Allow paste back path without it.
- The app and menu bar icons in Finder, the Dock and the menu bar.
- Opening `agent-annotate://capture` through LaunchServices with the app quit and while it runs.
- Signing with the Apple Development identity.
- The real microphone and its permission prompt, including denial.
- Editing keys in the signed app: ⌘V into a provider key field and the transformation dialog, ⌘Z in the dialog, and ⌘Z on the recording dock still undoing a mark.
- Real provider keys: verification in `Settings → Providers` for each provider, a rejected key, and a real transcription request on each voice provider.
- A real transformation request on each text provider.
- The real Keychain for each provider: save, read on the next launch, Remove, and an existing `openai-api-key` from an earlier install.
- The real global hot key: the picker shortcut from another app, a changed and a removed shortcut, and a combination macOS refuses.
- A live ScreenCaptureKit video stream with the laser, marks and a voice soundtrack, saved into History: the picture and voice in step across a pause, and a window target moved, resized, moved to another display and hung off an edge.
- Dimming and its opening after a display is added or removed.
- History on the real disk: a session saved after a real Finish, its voice and video playing, Show in Finder, Delete and retention reaching the Trash, scrolling a long transcript in the viewer, and Transcribe again against a real provider.
- With two displays, the menu bar item's first click on the display whose menu bar is not active opens the menu under that click, not on the other display.
