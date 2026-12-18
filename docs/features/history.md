# History

Every finished session is kept on this Mac so the user can look at it again, copy it again or transcribe its voice again. History is the first section of Settings, and the viewer shows one session's screenshots full screen with the words said over each one.

## Sub-features

- `store` saves a finished session into its own folder: screenshots as PNGs in copy order, each voice take as AAC audio, the video moved in, and `session.json` with the times, target, copied text, instructions, spoken notes, voice provider and model, screenshot times and take timing. Finishing the same session again (same start time) replaces its entry in place. Encoding and writing run off the main actor; saves run one at a time in call order, and the video is in the session folder before `save` returns.
- `retention` deletes sessions older than Keep sessions (7 or 30 days, default 30, the `sessionRetentionDays` default) at launch, once a day, when History opens and right after the setting changes. A session open in the detail or the viewer is skipped until it closes. History says how many went, once.
- `list` groups sessions by Today, Yesterday and weekday date, each row with its first screenshot, target, contents (`N screenshots · Video m:ss · Voice m:ss · Text`, or `Voice not transcribed`), time and Copy. Copy puts the stored result on the clipboard as Capture v1, exactly as it was copied then.
- `detail` shows one session: Copy session, Show in Finder and Delete in the header; the screenshot gallery with Copy image and Show in Finder on hover; the video with an inline player; the voice player bar and the transcript with `[n]` chips that open the viewer on that screenshot; Copy text and Transcribe again.
- `delete` hides the session at once and moves its folder to the Trash after six seconds unless the user presses Undo. Deleting the open session returns to the list.
- `transcribe-again` sends the kept audio to the current voice provider and model with the key read at that moment, dims the old text while it runs, places the new words under the screenshots they were said over, saves them and offers Undo. A refused key leads to Providers, other failures offer Retry, and a result with no words changes nothing.
- `viewer` shows screenshots full screen with Back and Forward (← →), Copy image, Show in Finder, Transcribe again and Esc to close. For a voice session it shows the words said over the shown screenshot and a player bar; playback moves to the screenshot on screen at that moment. Opened from the captures stack while still recording, it shows images only and says the words appear at the finish.
- `failures` covers a save that fails (the error names a full disk with the free space, or the folder it can't write), an unreadable or newer `session.json` (listed as unreadable with Delete, never deleted except by retention), and missing audio (the player says unavailable and Transcribe again is disabled with the reason).

## How a user gets there

- `Settings…` → `History`, the first sidebar item; `Kept 30 days` at the top right opens General.
- Rows by accessibility label: `session <id>` opens it, `Copy session from <time>`; an unreadable row has `Delete session from <time>`. ↑ ↓ move the selection, Return opens, Esc returns to the list.
- Detail: `History` (back), `Newer session`, `Older session`, `Copy session`, `Show session folder in Finder`, `Delete session`, `screenshot <n>`, `Copy image <n>`, `Show image <n> in Finder`, `Show image <n>` (the `[n]` chip), `Play`, `Position`, `Copy text`, `Transcribe again`.
- Viewer: `Back`, `Forward`, `Copy image`, `Show in Finder`, `Transcribe again`, `Close`; Space plays or pauses.
- The capture flow opens the viewer through `AnnotateApp.showViewer` and History through `AnnotateApp.showHistory`, both set by `installHistory` at launch.

## Where it lives

- [SessionStore](../../Sources/AgentAnnotateKit/SessionStore.swift#L31): staged save and rename, replace by start time, failure messages, listing, unreadable sessions, removal and the thumbnail cache. Its root is `~/Library/Application Support/Annotate/Sessions` in the app and a folder under `build/` in fixtures.
- [SessionManifest](../../Sources/AgentAnnotateKit/SessionManifest.swift#L3), [StoredSession](../../Sources/AgentAnnotateKit/SessionManifest.swift#L78) and [SpokenLine](../../Sources/AgentAnnotateKit/SessionManifest.swift#L105): the `session.json` format, row contents and per-screenshot subtitles.
- [SessionAudio](../../Sources/AgentAnnotateKit/SessionAudio.swift#L8): AAC encoding and decoding of voice takes.
- [HistoryKeeper](../../Sources/AgentAnnotateKit/HistoryKeeper.swift#L12): retention, pinning open sessions, delete with Undo, and [transcribeAgain](../../Sources/AgentAnnotateKit/HistoryKeeper.swift#L197).
- [HistoryPage](../../Sources/AgentAnnotateKit/HistoryPage.swift#L119) and [SessionDetail](../../Sources/AgentAnnotateKit/SessionDetail.swift#L128): the list and the session page.
- [SessionViewer](../../Sources/AgentAnnotateKit/Viewer.swift#L12), [SessionPlayer](../../Sources/AgentAnnotateKit/SessionPlayer.swift#L5) and [AudioTimeline](../../Sources/AgentAnnotateKit/SessionPlayer.swift#L124): the viewer, voice playback and the audio-to-screenshot mapping.
- [AnnotateApp.installHistory](../../Sources/AgentAnnotateKit/HistoryApp.swift#L19): wiring at launch, notices, copy and reveal.

## How to prove it

Preconditions: `make check` builds. History checks use a `SessionStore` rooted under `build/history-fixture-*`, removed afterwards, that deletes instead of moving to the Trash; Show in Finder goes through the `reveal` seam and copies go to a uniquely named pasteboard.

- **Store.** `--history` saves a session with two screenshots, a voice take and a synthetic movie, then requires the PNGs byte for byte in order, the video moved, AAC voice that decodes to the same length and keeps the signal, the timing fields, an owner-only folder and no staging leftovers. Saving the same start time again must replace the entry in place. Two saves of one session started together, the first with a 900-second take, must end as one entry holding the later finish while the main actor never stalls 250 ms.
- **Failures.** It saves with a missing video and into a read-only folder and requires a named error, no half session and the video back where it was; it maps a full disk to `the disk is full, 180 MB free.`; damaged, newer and missing `session.json` must list as unreadable with the reason and stay until deleted.
- **Retention.** It requires launch to delete sessions past 30 days except an open one, the deferred one to go when it closes, a change to 7 days to purge at once, the count to be reported once, and an unknown value to mean 30.
- **Page and detail.** It drives the real page: empty state and its retention line, day groups, row contents, row Copy read back from the pasteboard, ↑ ↓ Return Esc, Kept 30 days, the purge line shown once, Copy session, Copy text, Copy image, Show in Finder, the player time and scrubbing, missing audio, Delete with Undo and after the Undo time, the video section and an unreadable row's Delete.
- **Transcribe again.** It holds a scripted transcription to see the running line and the old text, then requires the new words placed `[1] first look` and `[2] second`, the key read at request time, Undo restoring the old manifest exactly, Open Providers for a 401, Retry for a network failure, an empty result changing nothing and a missing key saying so.
- **Viewer.** It opens the viewer from the captures stack hook and from a stored session and checks the counter, the waiting line, ← and Esc, subtitles per screenshot, seeking to a screenshot's words, playback moving the screenshot, Copy image, Show in Finder, notices in the viewer and releasing the session on close.
- **Renders.** `make fixture OUT=build/fixture` writes `settings-history.png`, `settings-history-empty.png`, `settings-history-purge.png`, `settings-history-session.png`, `settings-history-transcribing.png`, `settings-history-deleted.png`, `viewer-history.png` and `viewer-live.png`.
- **Live.** Owner only: a real session saved after Finish, playing its voice and video, Show in Finder, the Trash after Delete and retention, and Transcribe again against a real provider. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`; `make fixture` for the renders.

## Gotchas

- Start time is the session's identity: the capture lane saves again after Review → Resume → Finish, and a second row would be a duplicate.
- `session.json` stores dates as Foundation reference-date seconds so the start time compares exactly after a round trip.
- Transcribe again replaces the spoken notes with the raw new transcript; transformations are not run again.
- A video holds the voice soundtrack, so a video session's detail has no separate voice player; the viewer still plays the kept takes.
