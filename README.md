# Agent Annotate

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Agent Annotate marks a Mac display, window, or region and copies annotated screenshots to the clipboard. The macOS 15+ interface uses AppKit and ScreenCaptureKit. Its Rust core tracks mark history and capture order and places spoken words next to screenshots. Voice notes are recorded and transcribed through [Viky Engine](https://github.com/mikhaben/viky-engine).

## Build and open

Use Swift 6.2 or newer and the Rust toolchain. The build needs a Viky Engine checkout at `../Viky/viky-engine` relative to this folder, and fails naming that path when it is missing:

```sh
mkdir Viky
git clone https://github.com/mikhaben/viky-engine.git Viky/viky-engine
git clone https://github.com/mikhaben/agent-annotate.git
cd agent-annotate
```

`make`, `make check` and `make fixture` run the engine's `scripts/build-rust-bridge.sh` first, then build with SwiftPM. The first build resolves the engine's package dependencies. `make` signs the app bundle with your Apple Development identity when you have one. Without one it signs ad hoc, and macOS asks for screen and microphone access again after every rebuild.

```sh
make
open "build/Agent Annotate.app"
```

Open the picker with **⇧⌘A** or the Agent Annotate menu bar item. Choose **Settings…** (**⌘,**) in the menu bar item for History, General, Voice, Providers, Transformations, Shortcuts and Links. Entire screen chooses the display under the pointer when the picker opens. For Window, click the highlighted window. For Region, drag inside one display and click Start. macOS grants capture access under **System Settings → Privacy & Security → Screen & System Audio Recording**. Reopen Agent Annotate after granting permission.

The display is click-through until you choose a tool. After one gesture or **Clear marks**, it returns to click-through. With the recording dock focused, use **P** for pen, **A** for arrow, **B** for rectangle, **N** for pin, or **E** for eraser. Use **⌘Z** and **⇧⌘Z** for undo and redo. These are the defaults: **Settings → Shortcuts** changes or removes any of them, and the menu, the dock tooltips and Links show the current keys. Picking a combination another command uses names that command and offers **Reassign**; the picker shortcut works in every app, so it needs ⌘, ⌃ or ⌥, or a function key F1–F20 on its own. Press **Return** or click **Copy capture** to copy the capture and show **Copied**. If the capture has unsaved video, review opens with **Save video** and **Discard**. **Cancel** closes the capture at once, except with unsaved video or a failed voice take, where it stops any copy still waiting on **Transcribing…** or **Transforming…** and opens that same review. The dock closes when all video has been saved or the capture has no video. Use **Review captures** to preview or edit the capture before copying. **Esc** disarms an active tool, opens review from recording or pause, and resumes recording from review. In the picker it cancels. The instructions field retains its native editing shortcuts.

If the display configuration changes while the picker is open, select the target again. The picker keeps your capture mode and waits for a new selection.

Review previews the exact PNGs in capture order. Choose **Remove capture** to remove the displayed screenshot and its marks. Undo mark removals after resuming. Edit the instructions and choose **Copy** to place the text and PNGs on the clipboard while review stays open. For an unmarked screenshot, open review and choose **Capture screenshot**. **Discard** closes the session and clears its captures.

Voice is off by default. Turn it on before Start or in **Settings → Voice**; both share one remembered choice. Voice needs a provider key: in **Settings → Providers**, paste a key for Groq, OpenAI, ElevenLabs, Mistral, Fireworks, xAI or OpenRouter and click **Save**. Agent Annotate verifies the key with that provider and stores it only in the macOS Keychain, under service `com.mikeben.agent-annotate` and account `<provider>-api-key`; a saved key shows masked. **Remove** deletes it. **Settings → Voice** picks the provider, from those with a saved key, and its model; the default is OpenAI `gpt-transcribe`, and when the first key you save is for another provider, that provider becomes the choice. The choice changes only when you pick another one. Turning Voice on without a saved key opens Providers. macOS asks for microphone access under **System Settings → Privacy & Security → Microphone**. If access is denied, Voice stays off for that capture and the recording dock says so.

While Voice is on, a take starts when recording starts or resumes from review and ends when you open review, copy or close. Audio stops the moment you press Return, **Copy** or open review, even while the last screenshot is still being saved; if that screenshot is interrupted, recording continues. Pause stops taking audio at the moment you click and resume continues the same take, so nothing said while paused is recorded or sent, except audio the microphone already delivered when Pause lands in the instant a take reaches its limit. Audio is sent to the chosen provider and model only while Voice is on, or when you choose **Transcribe again** in History, with the key saved at the moment of each request. Removing the chosen provider's key stops any request in flight: the take fails, names that provider and keeps its audio for **Retry** once a key is added. Audio is never sent to another provider instead. While a session runs its audio stays in memory; when it finishes, the takes are kept in History on this Mac (see below). A take stops 300 seconds after it started, pauses included, the dock names the limit, and recording continues in a new take. Short and quiet takes are still transcribed; a take under 0.1 seconds is dropped because providers refuse shorter audio. When nothing but blank transcripts would be copied, **Copy** leaves the clipboard untouched and the dock says **No speech heard**. Copy waits for takes that are still transcribing and shows **Transcribing…**; review and resume wait until that copy is done. If a take fails, review opens with the engine's error and **Retry**; **Copy** in review still copies what was transcribed. If the microphone fails, what it recorded before the failure is still transcribed, the dock and review name the failure without **Retry**, and the microphone stays closed until you resume. Review shows the spoken notes under the instructions exactly as they will be copied. The saved video stays silent.

**Settings → Transformations** holds an ordered list of instructions that rewrite spoken notes before they are shown in review or copied, such as "Fix grammar" or "Translate to English". Each runs on a text model from a provider with a saved key, in list order, one request per spoken line, and the result replaces that line with its `[n]` prefix kept. Typed instructions are never transformed. While the list has entries, transcribed text is sent to each entry's provider; with an empty list nothing is sent. Copy waits while they run and the dock says **Transforming…**. If one fails, its provider's key was removed, its provider or model is unknown to this version, or the saved list cannot be read, review opens with the provider's reason, **Retry** and the untransformed notes, and **Copy** in review copies what review shows.

Video is off by default. Enable it before Start and use **Save video** in review to save a silent QuickTime file. Completed clips remain available after a save error. Agent Annotate removes its private temporary video directory when the capture closes or the app quits gracefully. A hard kill or crash can leave that directory in the user's temporary storage.

## History

Every finished session is kept on this Mac in **Settings → History**: its screenshots, video, voice audio, transcript, typed text and the result that was copied. Sessions live in `~/Library/Application Support/Annotate/Sessions`, readable only by your account, and nothing in History is uploaded. They are kept for 30 days by default, or 7 under **Keep sessions** in General, then moved to the Trash at launch, once a day, when History opens or right after the setting changes; a session open in History or the viewer waits until it is closed. A row's Copy puts that session's result on the clipboard again, exactly as it was copied. A session's page has the screenshots, the video, a voice player and the transcript, where each `[n]` opens the full-screen viewer on that screenshot with the words said over it. **Transcribe again** sends the kept audio to the current voice provider and model and replaces the transcript, with Undo. **Delete** moves the session to the Trash after a six-second Undo. A session History cannot read is listed as unreadable with Delete and is never removed except by retention. If History cannot save a session, the result is still copied and the message says why, such as a full disk.

## Public interface

- **Capture v1, the data.** Optional plain text, then ordered PNGs, each a full annotated frame. A frame wider or taller than 2576 pixels, or larger than 4784 tiles of 28 × 28 pixels, is scaled down to the largest size within both limits, keeping its aspect ratio, which is the size a high-resolution-tier Claude model would resize it to; smaller frames keep their native pixels. Marks on a scaled frame get at least one pixel per point of their on-screen size, so a pin stays at least 24 pixels wide. The text is the typed instructions, if any. When Voice transcribed any words, a blank line follows the instructions (none when there are no instructions), then the line `Spoken notes:`, then one line per group in screenshot order: words spoken before the first screenshot as a line without a prefix, then `[n] words`, where `n` is the 1-based position of the image among the copied PNGs. A screenshot with no words gets no line. Words of a removed screenshot belong to the previous remaining one. With fewer than two images, all words form one line without a prefix. A take whose transcript has no per-word times, whose capture timing drifted more than 500 ms, or that was paused, is one line without a prefix in spoken order. Line breaks inside transcribed text become spaces. When transformations exist, each line carries the transformed words, keeping its `[n] ` prefix. OpenAI transcripts carry no per-word times through Viky Engine today, so each OpenAI take is currently one such line.
- **Pasteboard contract, the output.** General pasteboard. First item `public.utf8-plain-text` when text is non-empty. Then one item per image as `public.png`, in capture order. Nothing else.
- **`agent-annotate://capture`, the verb.** Opens the picker, same as the hotkey. No parameters in v1. Registered through LaunchServices so Annotate is its own Screen Recording permission subject.
- Display name "Agent Annotate", bundle ID `com.mikeben.agent-annotate`.

Copied screenshots are visible to clipboard managers and can travel over Universal Clipboard.

## Isolated verification

```sh
timeout 1800 make check
timeout 900 make fixture OUT=build/fixture
```

`make check` compiles the app and runs isolated checks without signing. The checks use synthetic frames and uniquely named pasteboards. Voice, Settings, transformation and shortcut checks use scripted audio, scripted transcription, scripted text replies, an in-memory key store and a fake hot key registrar; they open no audio device, Keychain or network connection and register no global hot key. History checks write sessions under `build/` instead of Application Support and never use the Trash. `make fixture` writes an offscreen `dock.png`, synthetic `result.json`, and `settings-*.png`, `dock-*.png` and `viewer-*.png` renders of each Settings section, History state, recording dock state and the viewer in `OUT`.

## License

Agent Annotate is available under the [MIT license](LICENSE).
