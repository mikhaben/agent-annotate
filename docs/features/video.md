# Video

A user turns Video on in the picker to record a silent movie of the target beside the screenshots, then saves it from review. Video never goes on the clipboard.

## Sub-features

- `record` records while the session records and stops on Pause, one clip per recording stretch.
- `save` joins the clips into one QuickTime file through `Save video` in review.
- `protect` opens review with `Save video` and `Discard` when Copy or Cancel would otherwise close a session holding unsaved clips.
- `scratch` keeps clips in a private temporary directory removed when the session closes or the app quits.

## How a user gets there

- Picker button `Video` before `Start`.
- Review button `Save video`; Return or `Copy capture` with unsaved video opens review.

## Where it lives

- [SilentVideo](../../Sources/AgentAnnotateKit/Video.swift#L6): clips, which ones a successful save covered, saving and the scratch directory.
- [AnnotateApp.saveVideo](../../Sources/AgentAnnotateKit/App.swift#L580): the save panel and export, and its error path.
- [copyCapture](../../Sources/AgentAnnotateKit/App.swift#L409): the unsaved-video check before closing.

## How to prove it

Preconditions: `make check` builds; the fixture writes synthetic QuickTime clips with AVAssetWriter under `build/` and never starts a screen stream.

- **Unsaved video survives Copy.** `--review-regressions` presses Return with an unsaved clip, after a failed save and resume, and after recording another clip following a save. The movie must still exist each time; after the final save Return closes and removes the scratch file.
- **Unsaved video survives Cancel.** `--review-regressions` clicks Cancel with an unsaved clip and expects review with Save video and Discard and the movie still on disk; Discard then removes it.
- **Private scratch.** `./build/AgentAnnotateFixture --video-scratch <dir>` creates the private directory and waits for SIGTERM, which must remove it. `make check` does not run this mode.
- **Live.** Owner only: record a real video, save it and open the file. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check` for the first step.

## Gotchas

- A save that fails keeps every clip. Only clips included in a successful save count as saved, so a clip recorded after a save is protected again.
- A hard kill or crash can leave the scratch directory behind in the user's temporary storage. Graceful quit removes it.
