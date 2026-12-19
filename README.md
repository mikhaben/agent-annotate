# Annotate

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Annotate marks up a Mac display, window or region and hands the result to a coding agent through the clipboard: annotated screenshots, typed instructions and spoken notes. The macOS 15+ interface uses AppKit and ScreenCaptureKit. Its Rust core tracks mark history and capture order and places spoken words next to screenshots. Voice notes are recorded and transcribed through [Viky Engine](https://github.com/mikhaben/viky-engine). The repository, bundle ID and capture link keep the earlier name `agent-annotate`.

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
open build/Annotate.app
```

## Use

Press **⇧⌘A** or click the Annotate menu bar item to open the picker. The screen dims, unless **Settings → General → Dim outside the capture** is off, and one action starts the capture:

- **Window**: the window under the pointer lights up with its name. Click it.
- **Region**: drag, with the size shown beside the pointer, and release. Hold **Space** to move the region or **Shift** to make it square.
- **Screen**: the display under the pointer lights up. Click it.

The target you used last is lit first, marked **Last used**: a window or screen until you move the pointer, a region until you drag a new one. **Return** starts whatever is lit. **Space** or **Tab** switches between the three. The bar at the bottom also picks **Screenshots** or **Video** and turns **Voice** on or off, and Annotate remembers the mode and both choices. **Esc** drops a drag, then closes the picker, and pressing ⇧⌘A again while it is open does nothing.

The menu bar menu also holds **Select a window**, **Select a region** and **Capture the screen**, which starts at once on the display under the pointer. They have no shortcut until you record one in **Settings → Shortcuts**. The first capture without access closes the picker and leaves only the macOS prompt; allow Annotate under **System Settings → Privacy & Security → Screen & System Audio Recording**, then open the picker again, with the same target lit.

While recording, two bars stand side by side at the bottom of the screen. The left one holds the tools: **Use the app** (**V**, or hold **Space**), **Pen** (**P**), **Arrow** (**A**), **Rectangle** (**B**), **Pin** (**N**), **Laser** (**L**, video only), **Eraser** (**E**), **Undo** (**⌘Z**), **Redo** (**⇧⌘Z**) and **Clear marks on this screen**. The right one runs the recording: the captures stack, **New screenshot** (+, **S**), **Voice** (**M**) as the microphone level when a provider key is saved, **Pause** (**⇧⌘P**), **Cancel** (**Esc**) and **Finish** (**Return**). Every button names its shortcut in its tooltip. A tool stays armed after each mark, and every mark joins the same screenshot, which keeps the newest picture with all of them drawn in. With **Use the app**, or while Space is held, clicks reach the app underneath. When you pick a tool again, the earlier marks fade and the next mark starts a new screenshot; **New screenshot** does the same without leaving the tool, and so does a change in the size of what you capture. The red number on the captures stack counts them. The eraser removes the marks you drag across. **Clear marks on this screen** removes them all, and **Undo** brings them back. The play button is red while the recording is paused, and the crossed microphone is red while Voice is off. The menu bar item shows **Paused** while paused and a red dot with the running time while recording video. Opening Settings or History pauses the recording. **Settings → Shortcuts** changes or removes any shortcut. **Settings → General → Accent color** changes the green of the buttons and selections to blue, purple, pink or yellow.

**Finish** copies the result, or with **Settings → General → When finished** set to paste, copies it and pastes it into the app you were in. Paste back needs Accessibility. Without it the result is copied, and the notice says so and offers **Allow paste back**. If that app quit, the result stays on the clipboard and the notice says so. A capture opened through `agent-annotate://capture` only copies. The result notice names what landed, such as **Copied 2 screenshots and notes**, and offers **Review** and **History**. If the clipboard write fails, it says so and offers **Retry copy**; a result that reached neither the clipboard nor History stays until you retry or discard it. After a paste the notice leaves the keyboard with the app you were in.

Review shows the screenshots exactly as they were copied, the instructions and the spoken notes, where a line's number opens its screenshot. **Remove screenshot**, or × on a thumbnail, drops one, with **Undo** for five seconds. **Capture screenshot** adds an unmarked shot. **Resume** goes back to recording, **Discard** asks first and then drops the session, and **Copy** (**Return**) lands the result again. During recording, the captures stack in the toolbar opens the screenshots in a panel above it, or review when there are none yet; **Esc**, × or a click outside closes it.

**Cancel** or **Esc** with captured work asks before discarding it: **Return** discards, **Esc** keeps. Quitting while recording pauses and asks whether to finish and copy, quit and keep the session in History with its voice audio, or stay. If the target window closes, recording pauses, the screenshots so far are kept, and the dock offers **Capture the screen** or **Finish**. If the target display is unplugged, the capture moves to another display, pauses and says so.

Voice needs a provider key. In **Settings → Providers**, paste a key for Groq, OpenAI, ElevenLabs, Mistral, Fireworks, xAI or OpenRouter and click **Save**. Annotate verifies the key with that provider and stores it only in the macOS Keychain, under service `com.mikeben.agent-annotate` and account `<provider>-api-key`. Without a saved key the picker shows no Voice control, and **Settings → General** says Voice needs a provider key. **Settings → General** picks the provider, from those with a saved key, and its model; the default is OpenAI `gpt-transcribe`. macOS asks for microphone access under **System Settings → Privacy & Security → Microphone**; if it is denied, the capture goes on without voice and the toolbar says why.

While Voice is on, Annotate records from the start of the capture until Finish, Cancel or review, and stops taking audio while paused. **Voice** in the toolbar turns it on or off at any moment, and Annotate remembers the choice. A long recording is split into takes of at most 300 seconds without interrupting you. Finish waits while takes transcribe, with a spinner on the button and **Transcribing…** in its tooltip. If a take fails, nothing is copied: the toolbar names the reason, keeps the audio and offers **Transcribe again**, or **Open Providers** when the key was refused or the account is out of credit, next to **Copy without voice**. A refused key shows **Refused · 401** with **Replace** in Providers, and the picker names it the next time Voice is on. A rate limit shows how long to wait. When nothing but silence was heard, the screenshots land and the notice says no speech was heard. Audio is sent only to the chosen provider and model, while Voice is on or when you choose **Transcribe again** in History, with the key saved at the moment of each request; removing that key stops any request in flight and keeps the audio. In video mode, the voice becomes the movie's soundtrack, placed where you said it.

**Settings → Transformations** holds an ordered list of instructions that rewrite spoken notes before they are shown in review or copied, such as "Fix grammar" or "Translate to English". Each runs on a text model from a provider with a saved key, in list order, one request per spoken line, and the result replaces the words while their `<screenshot>` tag stays. Typed instructions are never transformed. While the list has entries, transcribed text is sent to each entry's provider; with an empty list nothing is sent. **Transcribe and transform** in History sends the new transcript the same way. Finish waits while they run and the toolbar says **Transforming…**. If one fails, review opens with the provider's reason, **Retry** and the untransformed notes, and **Copy** in review copies what review shows.

## History

Every finished session is kept on this Mac in **Settings → History**: its screenshots, video, voice audio, transcript, typed text and the result that was copied. Sessions live in `~/Library/Application Support/Annotate/Sessions`, readable only by your account, and nothing in History is uploaded. They are kept for 30 days by default, or 7 under **Keep sessions** in General, then moved to the Trash at launch, once a day, when History opens or right after the setting changes; a session open in History or the viewer waits until it is closed. A row's Copy puts that session's result on the clipboard again, exactly as it was copied. A session's page has the screenshots, the video, a voice player and the transcript, where each `[n]` opens the viewer on that screenshot with the words said over it. When transformations rewrote the notes, the page switches between **Original** and **Transformed**, and **Copy text** copies the one it shows. **Transcribe again** sends the kept audio to the current voice provider and model and replaces the transcript, with Undo; with transformations set up it offers **Transcribe** and **Transcribe and transform**. If a transformation fails there, the new transcript is kept and **Retry** runs only the transformation. Each screenshot, the video, and the voice and text can be deleted on their own; the files go to the Trash at once, and spoken lines follow the screenshots that stay. Deleting the last one deletes the session. **Delete** moves the session to the Trash after a six-second Undo. A session History cannot read is listed as unreadable with Delete and is never removed except by retention. Annotate saves the session after the result is on the clipboard; if saving takes more than a second the notice says **Saving to History…**. If History cannot save it, the notice gives the reason, such as a full disk, with **Retry save**, and a video stays on disk with **Save video…** and **Discard** until you choose.

## Public interface

- **Capture v1, the data.** Optional plain text, then ordered PNGs, each a full annotated frame. A frame wider or taller than 2576 pixels, or larger than 4784 tiles of 28 × 28 pixels, is scaled down to the largest size within both limits, keeping its aspect ratio, which is the size a high-resolution-tier Claude model would resize it to; smaller frames keep their native pixels. Marks on a scaled frame get at least one pixel per point of their on-screen size, so a pin stays at least 24 pixels wide. The text is the typed instructions, if any. When Voice transcribed any words, a blank line follows the instructions (none when there are no instructions), then the words between a `<spoken_notes>` line and a `</spoken_notes>` line. With two or more images, the words said over an image are one line `<screenshot index="n">words</screenshot>`, where `n` is the 1-based position of the image among the copied PNGs; a screenshot with no words gets no line. Words spoken before the first screenshot belong to it. A screenshot taken in the middle of a sentence takes that sentence from its start, if the sentence began within 3 seconds before it; a sentence ends at `.`, `!`, `?`, `…` or a pause of 1.5 seconds. Words of a removed screenshot belong to the previous remaining one, or to the next when it was the first. With fewer than two images, all words form one line without a tag. A take whose transcript has no per-word times, whose capture timing drifted more than 500 ms, or that ended while paused, is one line without a tag in spoken order: that is every OpenAI, Fireworks, Mistral and OpenRouter take, while Groq, xAI and ElevenLabs return word times. Line breaks inside transcribed text become spaces. When transformations exist, each line carries the transformed words inside the same tag.
- **Pasteboard contract, the output.** General pasteboard. First item `public.utf8-plain-text` when text is non-empty. Then one item per image as `public.png`, in capture order. Nothing else.
- **`agent-annotate://capture`, the verb.** Opens the picker, same as the hotkey. No parameters in v1. Registered through LaunchServices so Annotate is its own Screen Recording permission subject.
- Display name "Annotate", bundle ID `com.mikeben.agent-annotate`.

Copied screenshots are visible to clipboard managers and can travel over Universal Clipboard.

## Isolated verification

```sh
timeout 1800 make check
timeout 900 make fixture OUT=build/fixture
```

`make check` compiles the app and runs isolated checks without signing. The checks use synthetic frames and uniquely named pasteboards. Voice, Settings, transformation, shortcut and journey checks use scripted audio, scripted transcription, scripted text replies, an in-memory key store, an in-memory History, a scripted paste target and a fake hot key registrar; they open no audio device, Keychain or network connection, paste into no app and register no global hot key. History checks write sessions under `build/` instead of Application Support and never use the Trash. `make fixture` writes an offscreen `dock.png`, synthetic `result.json`, and `settings-*.png`, `dock-*.png`, `overlay-*.png` and `viewer-*.png` renders of each Settings section, History state, recording dock state, the picker's overlay and the viewer in `OUT`.

## Contributing

Open a pull request to `main`, and run `make check` before you do. `make source-check` covers the source and doc rules alone, without Viky Engine.

## License

Annotate is available under the [MIT license](LICENSE). The app and menu bar icons use [Lucide](https://lucide.dev) icons under the [ISC license](https://github.com/lucide-icons/lucide/blob/main/LICENSE).
