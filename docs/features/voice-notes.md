# Voice notes

A user turns Voice on in the picker, or at any moment while recording, and talks while marking. Each recording stretch becomes a take that the chosen provider transcribes, and Finish adds the words as a `<spoken_notes>` block, each part in a `<screenshot index="n">` tag for the image it describes.

## Sub-features

- `choice` picks the voice provider, from those with a saved key, and its model in **Settings → General**; keys themselves live in [Settings](settings.md). Without a choice the first saved voice key sets it, and nothing but the user changes it after that.
- `take` records one take from start or resume until review, finish or close; Pause gates audio at the click. The microphone stays open however long the user talks. When the take ends, audio longer than 300 seconds is split into takes of at most that, so each upload stays under the provider limits. The cut falls in the quietest tenth of a second of the last ten seconds, and each part keeps its own time.
- `switch` is the `Voice` button in the recording toolbar, shown only when a provider key is saved. Turning it off ends the take and sends it for transcription; turning it on starts another. While off it shows a red crossed microphone, and while on but not hearing anything a gray one. While paused, turning it on takes effect at Resume. The choice is remembered for the next session. A missing key, a refused key, a denied microphone or a failed input leaves Voice off with a notice and never ends the capture; the first use brings up the macOS prompt with Annotate's windows out of its way.
- `level` shows the microphone level in the `Voice` button as five bars in the accent color, only while sound arrives. They rise fast, fall softly and rest in a steady room, whose noise sets the bottom of the range. The gray microphone takes their place while the microphone opens, while paused, while finishing, and once it has delivered nothing or exact silence, as a muted one does, for a second. With Reduce Motion the bars hold still and brighten instead.
- `transcribe` sends each take's audio with the key saved at that moment. Transcribe again, or Retry in review, resends a failed take.
- `notes` formats the words into Capture v1 text, grouped by screenshot. Words carry no clock times: the images are the only thing a reader could match them to, and the tags already do that. The exact rules are in the [README](../../README.md).
- `word times` come from Groq, which needs a request option, and from xAI and ElevenLabs, which send them unasked. Words the provider spelled differently in its word list are placed between their neighbours.
- `silent` says above the toolbar that the microphone is sending no sound when nothing but exact silence has arrived for three seconds since Voice started, as a muted or sleeping one does. Voice stays on, and the notice goes as soon as sound arrives.
- `lid` keeps Voice off while the MacBook's lid is closed and no other wired microphone is connected, because macOS switches its microphone off but still lists it. With one connected, Voice uses it, also when the lid closes during a take. The picker shows Voice off with the reason and follows the lid and the connected microphones while it is open; a capture started without the picker shows the reason above the toolbar. The remembered choice does not change, so the next capture with the lid open listens again. Closing the lid during a take with no other microphone ends it, keeps what was said and turns Voice off for the rest of the capture unless the user turns it on again. A Mac with no microphone is treated the same way.
- `failures` covers a denied microphone, a missing key, a failed input and a failed transcription. A failed take stops Finish above the toolbar, or in the pill that stands in for it while Finish waits, with the reason, `The audio is kept.`, `Transcribe again` or `Open Providers`, and `Copy without voice`; the microphone stays closed until the user acts. Provider replies are named: a refused key (401 or 403, which also marks the key `Refused · 401` in Providers and makes the picker name it), out of credit (402, or a 429 that will not clear), a rate limit with its wait, a timeout and a lost network.
- `history` hands each take's audio, transcript, timing and screenshot to History when the session finishes, and the audio becomes the soundtrack of a video recording. Quit and keep hands over the live take's audio without waiting for its transcript.

## How a user gets there

- Picker button `Voice`; it remembers the choice. Without a saved key the picker shows no Voice control.
- `Settings… ⌘,` → General: `Provider` and `Model` dropdowns, or "Voice needs a provider key." with `Open Providers`, and the Microphone permission row.
- Recording toolbar `Voice` (**M** by default), `Pause` and `Resume recording`, and the notice above the toolbar.
- Review shows `Spoken notes` as lines with their screenshot numbers and `Voice status`, with `Retry` only for a failed take that still holds audio.

## Where it lives

- [VoiceRecorder](../../Sources/AgentAnnotateKit/Voice.swift#L104): the one serial driver that starts, gates, stops and collects takes and runs transcription.
- [VoiceMeter](../../Sources/AgentAnnotateKit/VoiceMeter.swift#L58): the bars, their range and motion, drawn as layers on the display's own clock, which stops when they rest. The engine sends one level per microphone packet, about 12 a second.
- [VoiceProblem](../../Sources/AgentAnnotateKit/Voice.swift#L17): turns an engine failure into the message and action the toolbar shows.
- [Provider.transcriber](../../Sources/AgentAnnotateKit/Providers.swift#L102): the Viky Engine cloud route for each provider, with compression off so the upload writes no temporary audio file. Finished takes are kept as AAC in [History](history.md), which can transcribe them again.
- [AnnotateApp.voiceCredential](../../Sources/AgentAnnotateKit/AppSettings.swift#L76) and [GeneralPage](../../Sources/AgentAnnotateKit/SettingsPages.swift#L29): the chosen provider, model and key, and where the user picks them.
- [AnnotateApp.switchVoice](../../Sources/AgentAnnotateKit/AppVoice.swift#L58): the toolbar button, the microphone prompt and the notices that leave Voice off.
- [AnnotateApp.holdVoice](../../Sources/AgentAnnotateKit/AppFinish.swift#L36): closes the audio gate the moment Return, Finish or Review is accepted.
- [voiceFailureNotice](../../Sources/AgentAnnotateKit/AppRecording.swift#L149): the failed-take notice and its actions.
- [WordTimes](../../Sources/AgentAnnotateKit/WordTimes.swift): asks for word times, reads them and matches them to the written text.
- [SpokenNotes](../../Sources/AgentAnnotateKit/SpokenNotes.swift#L62) and [plan](../../src/notes.rs#L61): the text format and the Rust rule that assigns timed words to screenshots.

## How to prove it

Preconditions: `make check` builds against the Viky Engine checkout. The voice rig in [VoiceRig.swift](../../Tests/AgentAnnotateFixture/VoiceRig.swift) feeds scripted packets through a real engine lease, with scripted transcription and an in-memory key store.

- **Notes and pause.** `--voice` runs the named cases in [checkVoice](../../Tests/AgentAnnotateFixture/VoiceRegression.swift#L6). Speech injected right after Pause or after Return must not reach a take; resumed speech must. Speech across the 300-second limit must be kept whole, once and in order, with the microphone opened once, and Pause, Voice off, Return and Quit at the limit must let nothing in after the click. History must receive each take's audio, transcript, timing and screenshot.
- **Switching.** `--toolbar` joins a recording late, leaves gaps between takes and requires the words, the soundtrack and History to keep their own times, toggles quickly, switches while paused and right before Finish, denies the microphone, starts with the lid closed, closes it during a take and in the open picker, refuses the key, and rebuilds the app on the same defaults to find Voice as it was left.
- **Level.** `--toolbar` steps the bars through a loud sound, its end and levels that stop coming, holds them at rest in steady rooms, requires a level from every packet, and requires the gray microphone before the first sound, while paused, after a switch, and for a microphone that stops or is muted. It also covers Reduce Motion, the accent color and the stopped clock.
- **Failures.** `--voice` covers capture failure, a failed take with Transcribe again and Copy without voice, a take over the limit, voice-only Finish, Cancel with a failed take including while a finish waits, blank results, and short or quiet takes. `--toolbar` requires that a take of exact silence is never uploaded and that the result says the microphone sent no sound, and that a silent microphone is reported during the recording but not while paused or after sound was heard.
- **Provider replies.** `--journey` classifies 401, 402, 429 with and without a wait, a timeout and a lost network; finishes into out of credit and a rate limit; and follows a refused key to `Refused · 401`, Replace and the picker notice. It also checks the microphone level reaches the toolbar.
- **Keys.** `--voice` covers a key change mid-request, a removed key failing the take while another provider has a key, Retry after adding a key, Remove beating an in-flight verification, and the shipping transcriber uploading WAV through an injected transport.
- **Soundtrack.** `--journey` checks that takes line up with the clips; see [video](video.md).
- **Word placement.** `cargo test --locked` covers the screenshot rule, the sentence rule, removed screenshots and the 500 ms timing trust limit. The `word times` case of `--voice` answers a real request with Groq and ElevenLabs replies and with a plain one.
- **Provider and model.** `--settings` covers General offering only providers with a saved key, the catalog models, the OpenAI `gpt-transcribe` default, the first saved key setting the choice, a removed key leaving the choice in place, and the needs-key row.
- **Live.** Owner only: the real microphone and its permission prompt, a real key and request for each provider, and the Keychain. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`.

## Gotchas

- A take whose chosen provider has no key fails and keeps its audio for Retry. It never goes to another provider with a saved key.
- Audio after the user's click must never reach a take. Any new action that ends or pauses recording closes the gate synchronously in its click handler, before any await, the way `holdVoice` does.
- The engine holds one capture at a time and closes the microphone before it can open again, so ending a take while the user talks loses speech. Split collected audio instead; the engine's own take limit stays off.
- A microphone that works always has some noise, so a take in which every sample is zero means none reached the app. It is not uploaded, because providers can answer silence with invented words.
- The parts of a long take are all transcribed once it ends, so Finish waits for them together.
- A device change that drops audio moves everything said after it in the same take earlier by that gap.
- A take with a pause inside has no timing, so History gets no screenshot index for it and its words form one untimed line.
- OpenAI, Fireworks, Mistral and OpenRouter takes have no word times, so each is one line without a tag. Viky Engine drops the word times it receives, so `WordTimes` reads them from the same answer.
- The `--voice` mode prints one line only when every case passes; a failure lists each failing case by name.
