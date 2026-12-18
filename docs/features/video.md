# Video

A user picks Video in the picker to record a movie of the target beside the screenshots. The laser points at things while recording, and with Voice on the voice becomes the movie's soundtrack. Finish keeps the movie in History; video never goes on the clipboard.

## Sub-features

- `record` records while the session records and stops on Pause, one clip per recording stretch. The overlay window is part of the stream, so laser strokes show in the movie.
- `laser` is a tool only video recording offers, on **L**.
- `soundtrack` joins the voice takes into the movie's audio track when Voice is on.
- `history` joins the clips into `Session.mov` at Finish and hands it to History; the file leaves scratch once History has it. The result notice says `Video kept in History` when nothing else was captured.
- `protect` keeps the movie on disk when History refuses it, with `Save video…` and `Discard` on the result notice, and asks before Cancel discards a session that holds video.
- `scratch` keeps clips in a private temporary directory removed when the session closes or the app quits.

## How a user gets there

- Picker segment `Video` before `Start`; the picker remembers the mode.
- Recording toolbar `Laser`, and the running time on the captures stack and in the menu bar.
- `Save video…` and `Discard` on the result notice when History could not save the session.

## Where it lives

- [SilentVideo](../../Sources/AgentAnnotateKit/Video.swift#L6) and [save](../../Sources/AgentAnnotateKit/Video.swift#L68): clips, the joined movie with its soundtrack, and the scratch directory.
- [composeMovie](../../Sources/AgentAnnotateKit/AppFinish.swift#L214): builds `Session.mov` with the voice samples at Finish.
- [startVideo](../../Sources/AgentAnnotateKit/AppRecording.swift#L290) and [NativeCapture.resolve](../../Sources/AgentAnnotateKit/Capture.swift#L166): the stream filter that includes the overlay.
- [saveVideo](../../Sources/AgentAnnotateKit/AppFinish.swift#L483): the save panel when History refused the movie.

## How to prove it

Preconditions: `make check` builds; the fixture writes synthetic QuickTime clips with AVAssetWriter under `build/` and never starts a screen stream.

- **Kept in History.** `--review-regressions` finishes a video session and expects History to receive a playable movie, the clipboard to hold only the screenshot, and the composed movie to leave scratch. It saves a movie with a voice soundtrack and expects an audio track.
- **History refuses.** The same mode refuses the save and expects the movie on disk with `Save video…` and `Discard`.
- **Cancel with video.** It clicks Cancel with an unsaved clip and expects the discard question with the movie still on disk; Discard then removes it.
- **Laser and time.** `--journey` expects Laser only in a video toolbar and the running time in the menu bar.
- **Private scratch.** `./build/AgentAnnotateFixture --video-scratch <dir>` creates the private directory and waits for SIGTERM, which must remove it. `make check` does not run this mode.
- **Live.** Owner only: record a real video with the laser and Voice on, finish and open it from History. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check` for the first four steps.

## Gotchas

- Inserting the soundtrack needs its `AVURLAsset` alive until the composition is built; a temporary asset fails the insert with AVFoundation error -11800.
- The soundtrack is cut to the length of the video.
- A hard kill or crash can leave the scratch directory behind in the user's temporary storage. Graceful quit removes it.
