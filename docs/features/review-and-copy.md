# Review and copy

A user copies the capture to the clipboard straight from recording, or opens review to look through the screenshots, remove some, type instructions and copy from there.

## Sub-features

- `copy-close` copies on Return or `Copy capture`, shows **Copied** and closes the session.
- `review` previews the exact PNGs in capture order, with `Previous capture` and `Next capture`.
- `review-edit` covers `Remove capture`, `Capture screenshot` for an unmarked frame and the `Instructions` field.
- `review-copy` copies from review and keeps review open; `Discard` closes and clears the session.
- `output` is the Capture v1 text and pasteboard contract in the README's Public interface section. Frames above 2576 pixels on a side or 4784 tiles of 28 pixels are scaled down to fit, so a full Retina screen arrives at the size high-resolution-tier Claude models read without resizing.

## How a user gets there

- Return, keypad Enter or `Copy capture` in the recording dock. Return is a default that [Shortcuts](shortcuts.md) can change.
- `Review captures` in the recording dock, or Esc while recording or paused. Esc in review resumes recording, except inside the instructions editor.
- Review buttons by accessibility label: `Copy`, `Remove capture`, `Capture screenshot`, `Resume`, `Discard`.

## Where it lives

- [AnnotateApp.copyCapture](../../Sources/AgentAnnotateKit/App.swift#L409): copy from recording, including waiting for the last gesture, unsaved video, pending voice and running [transformations](transformations.md).
- [showReview](../../Sources/AgentAnnotateKit/App.swift#L325) and [copyReview](../../Sources/AgentAnnotateKit/App.swift#L477): entering review and copying from it.
- [ReviewDock](../../Sources/AgentAnnotateKit/Review.swift#L4): review controls, the instructions editor and the spoken notes area.
- [InkDrawing.composite](../../Sources/AgentAnnotateKit/Marks.swift#L180) and [agentSize](../../Sources/AgentAnnotateKit/Marks.swift#L158): draw the marks and scale an oversized frame to the agent limits.
- [CaptureExport.copy](../../Sources/AgentAnnotateKit/Marks.swift#L219): writes the text item and one PNG item per screenshot to the pasteboard it is given.

## How to prove it

Preconditions: `make check` builds; every copy goes to a uniquely named pasteboard, never the general one.

- **Copy and close.** `--public-interface` presses Return on the real recording dock and reads back text plus two byte-exact ordered PNGs, image-only output and the empty case, then checks the capture link.
- **Agent-sized images.** `--public-interface` copies a 6000 × 3000 pixel frame and 4000 × 2500, 3024 × 1964 and 3000 × 6000 Retina frames, each with a pin, and requires each PNG at the largest size within 2576 pixels and 4784 tiles that the vendor's reference resize computes, the aspect ratio kept and the pin still 24 pixels wide. It also renders pins 9 to 1000 and requires a red margin around each number.
- **Review.** `--review-regressions` covers Esc routing into and out of review, the editor keeping Esc, Remove capture with undo, Clear and Discard.
- **Exported frames.** `make fixture OUT=build/fixture` writes an offscreen `dock.png`, a synthetic `result.json` and `dock-*.png` renders of the recording dock states, the picker and review.
- **Live.** Owner only: copy a real capture and paste it into an agent chat, checking the text arrives before the images. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`; `make fixture` for the offscreen render.

## Gotchas

- **Copied** is shown after the pasteboard write succeeds, but it is not proof of the clipboard's content. The fixture reads the pasteboard back.
- When nothing would be copied (no screenshots, no instructions, no spoken words), Copy leaves the clipboard untouched rather than clearing it.
- Each finished session is also kept in [History](history.md), where its row and `Copy session` copy the same result again.
- Copy from recording opens review instead of closing whenever video is unsaved, a voice take failed or a transformation failed. See [video](video.md), [voice notes](voice-notes.md) and [transformations](transformations.md).
