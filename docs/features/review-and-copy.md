# Review and finish

A user finishes from recording to put the result on the clipboard, or pastes it into the app they were in, and can open review to look through the screenshots, remove some, type instructions and copy again.

## Sub-features

- `finish` lands the result on Return or `Finish`: it waits for the last gesture, pending voice, running transformations and the last marked images, writes the clipboard, pastes back when set, shows the result notice and then saves the session to History.
- `aside` is how Finish waits for voice or transformations: the marks, the dim and the toolbar leave the screen at once and a pill says `Transcribing…` or `Transforming…` without taking the keyboard, so the Mac stays usable. Video stops at Finish. The pill turns into the result, which does not take the keyboard either. If the user has moved to another app by then, paste back waits for `Paste into <app>` instead of pulling them away. A take that fails while Finish waits shows in the pill with its actions and `Back to capture`, as does `No speech heard`; a failed transformation opens review without taking the keyboard.
- `paste-back` copies and then pastes into the app that was in front when the picker opened, when **Settings → General → When finished** says so. Without Accessibility it copies and offers `Allow paste back`; if that app quit it says so. A capture opened by the [capture link](capture-link.md) only copies.
- `result` is the notice that names what landed, such as `Copied 2 screenshots and notes`, with `Review` and `History`. It says `Couldn’t write to the clipboard.` with `Retry copy`, `Saving to History…` after a second, and `Not saved to History: …` with `Retry save`, plus `Save video…` while a video is not in History and `Discard` while closing would lose work. It takes the keyboard when the result was copied, not after a paste or on a refresh.
- `review` previews the exact PNGs in capture order with thumbnails, `Remove screenshot` with Undo and a five-second countdown, `Capture screenshot`, the `Instructions` field, the spoken notes as lines whose numbers open their screenshot, `Discard`, `Resume` and `Copy`.
- `output` is the Capture v1 text and pasteboard contract in the README's Public interface section. Frames above 2576 pixels on a side or 4784 tiles of 28 pixels are scaled down to fit, so a full Retina screen arrives at the size high-resolution-tier Claude models read without resizing.

## How a user gets there

- Return, keypad Enter or `Finish` in the recording toolbar. Return is a default that [Shortcuts](shortcuts.md) can change.
- `Review` on the result notice, or `Captures` in the recording toolbar. Esc in review resumes recording, or returns to the result notice once a result has landed. Inside the instructions editor it stays with the editor.
- Review buttons by accessibility label: `Copy`, `Remove screenshot`, `Remove this screenshot` on a thumbnail, `Capture screenshot`, `Resume`, `Discard`.

## Where it lives

- [AnnotateApp.finish](../../Sources/AgentAnnotateKit/AppFinish.swift#L46) and [land](../../Sources/AgentAnnotateKit/AppFinish.swift#L149): waiting, the clipboard write, paste back and the result.
- [finishAside](../../Sources/AgentAnnotateKit/FinishAside.swift#L4), [showAside](../../Sources/AgentAnnotateKit/FinishAside.swift#L14) and [pasteLanded](../../Sources/AgentAnnotateKit/FinishAside.swift#L51): the pill while Finish waits, `Back to capture` and the later paste.
- [whenExportIsReady](../../Sources/AgentAnnotateKit/AppExport.swift#L4): Finish, review and the viewer wait here until every marked image is made.
- [saveToHistory](../../Sources/AgentAnnotateKit/AppFinish.swift#L212): the History save after the clipboard, its slow notice and its failure.
- [FinishedSession](../../Sources/AgentAnnotateKit/FinishedSession.swift#L3) and [SessionArchive](../../Sources/AgentAnnotateKit/FinishedSession.swift#L28): what History receives.
- [LivePaste](../../Sources/AgentAnnotateKit/PasteBack.swift#L35): the Accessibility check and the ⌘V sent to the app you were in.
- [showReview](../../Sources/AgentAnnotateKit/AppFinish.swift#L446) and [copyReview](../../Sources/AgentAnnotateKit/AppFinish.swift#L534): entering review and copying from it.
- [ReviewDock](../../Sources/AgentAnnotateKit/Review.swift#L64): review controls, the instructions editor and the spoken notes area.
- [InkDrawing.composite](../../Sources/AgentAnnotateKit/Marks.swift#L233) and [agentSize](../../Sources/AgentAnnotateKit/Marks.swift#L211): draw the marks and scale an oversized frame to the agent limits.
- [CaptureExport.copy](../../Sources/AgentAnnotateKit/Marks.swift#L272): writes the text item and one PNG item per screenshot to the pasteboard it is given.

## How to prove it

Preconditions: `make check` builds; every copy goes to a uniquely named pasteboard, never the general one, and History is an in-memory recorder.

- **Finish and the result.** `--public-interface` presses Return on the real recording dock and reads back text plus two byte-exact ordered PNGs, image-only output and the empty case, then checks the capture link. `--last-gesture` checks the result notice, Review, History and the session History receives.
- **Agent-sized images.** `--public-interface` copies a 6000 × 3000 pixel frame and 4000 × 2500, 3024 × 1964 and 3000 × 6000 Retina frames, each with a pin, and requires each PNG at the largest size within 2576 pixels and 4784 tiles that the vendor's reference resize computes, the aspect ratio kept and the pin still 24 pixels wide. It also renders pins 9 to 1000 and requires a red margin around each number.
- **Outcomes.** `--journey` covers the pill while Finish waits (no keyboard, the paste waiting for `Paste into <app>` after the user moved on, a failed take with `Back to capture`), paste back, missing Accessibility, a paste target that quit, the link only copying, a clipboard write that fails with Retry copy, a slow History save, a result that reached neither place, the keyboard focus of the result notice, and the numbered spoken lines in review.
- **Image order and failure.** `--screenshots` adds marks while Finish prepares and requires an untouched clipboard until all six images are ready, then each with its latest marks in order. It presses Finish, Review and Quit while the last mark's picture is captured and while it is encoded, and requires both marks and the newest picture from each. A screenshot that cannot be made shows an alert and leaves the clipboard and the session alone.
- **Review.** `--review-regressions` covers Esc routing into and out of review, the editor keeping Esc, Remove screenshot with Undo and Discard.
- **Exported frames.** `make fixture OUT=build/fixture` writes `dock-result-*.png`, `dock-review.png` and `dock-review-discard.png` among the renders.
- **Live.** Owner only: finish a real capture, paste it into an agent chat and check the text arrives before the images; set When finished to paste and check it lands in the app you were in. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`; `make fixture` for the offscreen render.

## Gotchas

- The result notice says Copied only after the pasteboard write succeeds, but that is not proof of the clipboard's content. The fixture reads the pasteboard back.
- Finish and review open in a later turn when a screenshot's marks changed since its image was made. `CaptureSession.exportIsReady` says whether they can act at once.
- Review decodes its preview and thumbnails off the main actor, so they can appear just after the dock. `ReviewDock.isLoading` says when they are all in.
- When nothing would be copied (no screenshots, no instructions, no spoken words), Finish leaves the clipboard untouched and says `Nothing captured yet` or `No speech heard`.
- A take that fails while Finish waits stops it in the pill, and one that failed earlier stops it above the toolbar; a failed transformation opens review. See [voice notes](voice-notes.md) and [transformations](transformations.md).
- The session closes only once History has it, or once nothing would be lost by closing. Quit waits for a landing in flight.
- Each finished session is also kept in [History](history.md), where its row and `Copy session` copy the same result again.
