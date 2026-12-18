# History

Every finished session is kept on this Mac so the user can look at it again, copy it again or transcribe its voice again. History is the first section of Settings, and the viewer shows one session's screenshots full screen with the words said over each one.

## Sub-features

- `store` saves a finished session into its own folder: screenshots as PNGs in copy order, each voice take as AAC audio, the video moved in, and `session.json` with the times, target, copied text, instructions, spoken notes, voice provider and model, screenshot times and take timing. Finishing the same session again (same start time) replaces its entry in place. Encoding and writing run off the main actor; saves run one at a time in call order, and the video is in the session folder before `save` returns.
- `recovery` runs at launch, before retention. A session set aside by an interrupted replace comes back when its folder is missing. A save that had written everything is finished. A video left in an unfinished save becomes its own session, `Recovered video`, with the screenshots that were written. Only then are leftover folders removed, and one that can't be recovered stays for the next launch with an alert.
- `retention` deletes sessions older than Keep sessions (7 or 30 days, default 30, the `sessionRetentionDays` default) at launch, once a day, when History opens and right after the setting changes. A session open in the detail or the viewer is skipped until it closes. History says how many went, once.
- `list` groups sessions by Today, Yesterday and weekday date, each row with its first screenshot, target, contents (`N screenshots · Video m:ss · Voice m:ss · Text`, or `Voice not transcribed`), time and Copy. Copy puts the stored result on the clipboard as Capture v1, exactly as it was copied then. Only rows near the viewport exist, and thumbnails appear as they decode off the main actor.
- `detail` shows one session: Copy session, Show in Finder and Delete in the header; the screenshot gallery with Copy image and Show in Finder on hover; the video with an inline player; the voice player bar and the transcript with `[n]` chips that open the viewer on that screenshot; Copy text and Transcribe again.
- `delete` hides the session at once and moves its folder to the Trash after six seconds unless the user presses Undo. Deleting the open session moves to the next older one, or the newer one when it was the oldest, and to the list when none is left. Deleting more inside the six seconds restarts them for all, and one Undo brings every one back; the toast says how many. A session saved again inside its Undo window is kept.
- `transcribe-again` sends the kept audio to the current voice provider and model with the key read at that moment, dims the old text while it runs, places the new words under the screenshots they were said over, saves them and offers Undo. A refused key leads to Providers, other failures offer Retry, and a result with no words changes nothing. If the session was saved again meanwhile, the newer save stays and Retry is offered; Undo leaves a newer save alone too. The section heading names the provider that made the transcript.
- `viewer` shows screenshots full screen with Back and Forward (← →), Copy image, Show in Finder, Transcribe again and Esc to close. For a voice session it shows the words said over the shown screenshot and a player bar; playback moves to the screenshot on screen at that moment. When some words carry no screenshot label, as in transcripts without word times, a screenshot without words of its own shows the whole transcript, scrolling when long; it says nothing was said only when every word is placed. Opened from the captures stack while still recording, it shows images only and says the words appear at the finish.
- `failures` covers a save that fails (the error names a full disk with the free space, or the folder it can't write), an unreadable or newer `session.json` (listed as unreadable with Delete, never deleted except by retention), and missing audio (the player says unavailable and Transcribe again is disabled with the reason). An alert stays until its action or `Dismiss`.

## How a user gets there

- `Settings…` → `History`, the first sidebar item; `Kept 30 days` at the top right opens General.
- Rows by accessibility label: `session <id>` opens it, `Copy session from <time>`; an unreadable row has `Delete session from <time>`. ↑ ↓ move the selection, Return opens, Esc returns to the list.
- Detail: `History` (back), `Newer session`, `Older session`, `Copy session`, `Show session folder in Finder`, `Delete session`, `screenshot <n>`, `Copy image <n>`, `Show image <n> in Finder`, `Show image <n>` (the `[n]` chip), `Play`, `Position`, `Copy text`, `Transcribe again`.
- Toast: `Undo`, `Retry` or `Open Providers`, and `Dismiss` on an alert.
- Viewer: `Back`, `Forward`, `Copy image`, `Show in Finder`, `Transcribe again`, `Close`; Space plays or pauses.
- The capture flow opens the viewer through `AnnotateApp.showViewer` and History through `AnnotateApp.showHistory`, both set by `installHistory` at launch.

## Where it lives

- [SessionStore](../../Sources/AgentAnnotateKit/SessionStore.swift#L35): staged save and rename, replace by start time, [recover](../../Sources/AgentAnnotateKit/SessionStore.swift#L327) at launch, queued manifest updates, failure messages, listing, unreadable sessions, removal and the thumbnail cache. Its root is `~/Library/Application Support/Annotate/Sessions` in the app and a folder under `build/` in fixtures.
- [SessionManifest](../../Sources/AgentAnnotateKit/SessionManifest.swift#L3), [StoredSession](../../Sources/AgentAnnotateKit/SessionManifest.swift#L85) and [SpokenLine](../../Sources/AgentAnnotateKit/SessionManifest.swift#L112): the `session.json` format, row contents and per-screenshot subtitles.
- [SessionAudio](../../Sources/AgentAnnotateKit/SessionAudio.swift#L8): AAC encoding and decoding of voice takes.
- [HistoryKeeper](../../Sources/AgentAnnotateKit/HistoryKeeper.swift#L12): retention, pinning open sessions, delete with Undo, and [transcribeAgain](../../Sources/AgentAnnotateKit/HistoryKeeper.swift#L213).
- [HistoryPage](../../Sources/AgentAnnotateKit/HistoryPage.swift#L140) and [SessionDetail](../../Sources/AgentAnnotateKit/SessionDetail.swift#L127): the list and the session page. [HistoryList](../../Sources/AgentAnnotateKit/HistoryList.swift#L3) places the rows and mounts those in view.
- [SessionViewer](../../Sources/AgentAnnotateKit/Viewer.swift#L12), [SessionPlayer](../../Sources/AgentAnnotateKit/SessionPlayer.swift#L5) and [AudioTimeline](../../Sources/AgentAnnotateKit/SessionPlayer.swift#L124): the viewer, voice playback and the audio-to-screenshot mapping.
- [AnnotateApp.installHistory](../../Sources/AgentAnnotateKit/HistoryApp.swift#L20): wiring at launch, notices, copy and reveal.

## How to prove it

Preconditions: `make check` builds. History checks use a `SessionStore` rooted under `build/history-fixture-*`, removed afterwards, that deletes instead of moving to the Trash; Show in Finder goes through the `reveal` seam and copies go to a uniquely named pasteboard.

- **Store.** `--history` saves a session with two screenshots, a voice take and a synthetic movie, then requires the PNGs byte for byte in order, the video moved, AAC voice that decodes to the same length and keeps the signal, the timing fields, an owner-only folder and no staging leftovers. Saving the same start time again must replace the entry in place. Two saves of one session started together, the first with a 900-second take, must end as one entry holding the later finish while the main actor never stalls for half of the save.
- **Crash recovery.** It copies the store at every `SaveStep` of a replace with a video, launches History on each copy and requires the session under its own id, the video's bytes in History and no leftover folder; it also restores a set-aside session whose replacement is gone and keeps a video that can't go back after a failed save.
- **Saved again.** It saves a session again while Transcribe again runs, before its Undo, inside its delete window and while that window ends during the save, and requires the newer save each time.
- **Failures.** It saves with a missing video and into a read-only folder and requires a named error, no half session and the video back where it was; it maps a full disk to `the disk is full, 180 MB free.`; damaged, newer and missing `session.json` must list as unreadable with the reason and stay until deleted.
- **Retention.** It requires launch to delete sessions past 30 days except an open one, the deferred one to go when it closes, a change to 7 days to purge at once, the count to be reported once, and an unknown value to mean 30.
- **Page and detail.** It drives the real page: empty state and its retention line, day groups, row contents, row Copy read back from the pasteboard, ↑ ↓ Return Esc, Kept 30 days, the purge line shown once, Copy session, Copy text, Copy image, Show in Finder, the player time and scrubbing, missing audio, Delete moving to the next session, with Undo, after the Undo time and twice in a row, `Dismiss` on alerts, the video section and an unreadable row's Delete.
- **Long list.** It opens 60 sessions and requires opening not to wait for thumbnails, 240-pixel thumbnails, a placeholder for a missing screenshot, rows covering the viewport at every scroll step without ever building more than fit, a focused row kept while it is scrolled away, every session in accessibility order and openable from there, the same rows after focusing the window with nothing changed, and a new thumbnail when a session is saved again.
- **Transcribe again.** It holds a scripted transcription to see the running line and the old text, then requires the new words placed `[1] first look` and `[2] second`, the key read at request time, Undo restoring the old manifest exactly, Open Providers for a 401, Retry for a network failure, an empty result changing nothing and a missing key saying so.
- **Viewer.** It opens the viewer from the captures stack hook and from a stored session and checks the counter, the waiting line, ← and Esc, subtitles per screenshot, a long unplaced transcript shown whole, seeking to a screenshot's words, playback moving the screenshot, Copy image, Show in Finder, notices in the viewer and releasing the session on close.
- **Renders.** `make fixture OUT=build/fixture` writes `settings-history.png`, `settings-history-empty.png`, `settings-history-purge.png`, `settings-history-session.png`, `settings-history-transcribing.png`, `settings-history-deleted.png`, `settings-history-alert.png`, `viewer-history.png`, `viewer-unplaced.png` and `viewer-live.png`.
- **Live.** Owner only: a real session saved after Finish, playing its voice and video, Show in Finder, the Trash after Delete and retention, and Transcribe again against a real provider. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`; `make fixture` for the renders.

## Gotchas

- `HistoryPage.refresh` keeps the rows when nothing it shows changed. A new thing that rows or the header show belongs in its `Shown` value, or the list goes stale.
- A row is 80 points high in `HistoryList`, which computes positions without layout. Changing the row's content height changes that constant.
- AppKit redraws every view with a `draw(_:)` inside a scroll view on each scroll step, even out of view, so placeholders for rows must not draw.
- Start time is the session's identity: the capture lane saves again after Review → Resume → Finish, and a second row would be a duplicate.
- `session.json` stores dates as Foundation reference-date seconds so the start time compares exactly after a round trip.
- Transcribe again replaces the spoken notes with the raw new transcript; transformations are not run again.
- A video holds the voice soundtrack, so a video session's detail has no separate voice player; the viewer still plays the kept takes.
