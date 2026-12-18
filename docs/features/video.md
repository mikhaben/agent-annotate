# Video

A user picks Video in the picker to record a movie of the target beside the screenshots. The laser points at things while recording, and with Voice on the voice becomes the movie's soundtrack. Finish keeps the movie in History; video never goes on the clipboard.

## Sub-features

- `record` records while the session records and stops on Pause, one clip per recording stretch. The overlay window is part of the stream, so laser strokes and marks show in the movie, and a finished screenshot's marks leave it at once while they fade on screen; when it cannot be, an alert says so instead of recording without them. A clip runs from Start or Resume to Pause or Finish, holding the last frame over a still screen. A window target is followed when it moves or resizes, and a window hanging off a display records the part on it.
- `laser` is a tool only video recording offers, on **L**.
- `soundtrack` places each stretch of voice in the movie's audio track by its capture clock when Voice is on, so paused time leaves both picture and sound.
- `history` joins the clips into `Session.mov` after the clipboard write and hands it to History; the file leaves scratch once History has it. The result notice says `Video kept in History` when nothing else was captured.
- `protect` keeps the movie on disk when History refuses it, with `Save video…` and `Discard` on the result notice, offers `Retry save` and `Discard` when the movie could not be written, and asks before Cancel discards a session that holds video.
- `scratch` keeps clips in a private temporary directory removed when the session closes or the app quits.

## How a user gets there

- Picker segment `Video` before `Start`; the picker remembers the mode.
- Recording toolbar `Laser`, and the running time with a red dot on the captures stack and in the menu bar.
- `Save video…` and `Discard` on the result notice when History could not save the session.

## Where it lives

- [SilentVideo](../../Sources/AgentAnnotateKit/Video.swift#L16) and [save](../../Sources/AgentAnnotateKit/Video.swift#L82): clips, the joined movie with its soundtrack, and the scratch directory.
- [ClipWriter](../../Sources/AgentAnnotateKit/Video.swift#L178) and [soundtrack](../../Sources/AgentAnnotateKit/Video.swift#L123): a clip's start and end on the capture clock, and the voice laid over the clips.
- [composeMovie](../../Sources/AgentAnnotateKit/AppFinish.swift#L230): builds `Session.mov` with the voice stretches.
- [startVideo](../../Sources/AgentAnnotateKit/AppRecording.swift#L331) and [NativeCapture.resolve](../../Sources/AgentAnnotateKit/Capture.swift#L175): the stream filter that includes the overlay; [followVideo](../../Sources/AgentAnnotateKit/AppRecording.swift#L361) moves it with the window.
- [saveVideo](../../Sources/AgentAnnotateKit/AppFinish.swift#L509): the save panel when History refused the movie.

## How to prove it

Preconditions: `make check` builds; the fixture writes synthetic QuickTime clips with AVAssetWriter under `build/` and never starts a screen stream.

- **Kept in History.** `--review-regressions` finishes a video session and expects History to receive a playable movie, the clipboard to hold only the screenshot, and the composed movie to leave scratch. It saves a movie with a voice soundtrack and expects an audio track.
- **History refuses.** The same mode refuses the save and expects the movie on disk with `Save video…` and `Discard`.
- **Cancel with video.** It clicks Cancel with an unsaved clip and expects the discard question with the movie still on disk; Discard then removes it.
- **Timeline.** `--journey` saves clips and takes with known clocks and reads the movie back: tones must sit where they were said within 5 ms, the picture must hold its last frame to Pause and stop at Finish, and a real paused take must line up with both clips. It also checks the part of a window that is recorded.
- **Order and failure.** The same mode expects the clipboard before the movie, Quit waiting for both, and a movie that cannot be written staying with `Retry save` and `Discard`.
- **Laser and time.** `--journey` expects Laser only in a video toolbar and the running time in the menu bar.
- **Private scratch.** `./build/AgentAnnotateFixture --video-scratch <dir>` creates the private directory and waits for SIGTERM, which must remove it. `make check` does not run this mode.
- **Live.** Owner only: record a real video with the laser and Voice on, move and resize the window and hang it off the display, finish and open it from History. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check` for every step except Private scratch and Live.

## Gotchas

- Inserting the soundtrack needs its `AVURLAsset` alive until the composition is built; a temporary asset fails the insert with AVFoundation error -11800.
- `ScreenCaptureKit` sends no frame while the screen is still, so `ClipWriter` repeats the last frame at the end and moves the first one back to the clip's start.
- Voice outside every clip, such as words said before Video's first frame when a stretch is too short to hold one, is kept in the take but not in the movie.
- A hard kill or crash can leave the scratch directory behind in the user's temporary storage. Graceful quit removes it.
