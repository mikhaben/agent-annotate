# Voice notes

A user turns Voice on in the picker and talks while marking. Each recording stretch becomes a take that the chosen provider transcribes, and Copy adds the words as a `Spoken notes:` block placed next to the screenshots they describe.

## Sub-features

- `choice` picks the voice provider, from those with a saved key, and its model; keys themselves live in [Settings](settings.md). Without a choice the first saved voice key sets it, and nothing but the user changes it after that.
- `take` records one take from start or resume until review, copy, close or the 300-second limit; Pause gates audio at the click.
- `transcribe` sends each take's in-memory audio with the key saved at that moment, and Retry resends a failed take.
- `notes` formats the words into Capture v1 text, grouped by screenshot.
- `failures` covers a denied microphone, a missing key for the chosen provider, a failed input and a failed transcription, each named in the dock or review.

## How a user gets there

- Picker button `Voice` before `Start`; it remembers the choice. Turning it on without a key opens Settings at Providers.
- `Settings… ⌘,` → Voice: the same switch, `Provider` and `Model` dropdowns. With no voice key it shows only "Voice needs a provider key." and `Open Providers`; with microphone access denied it adds a Microphone row.
- Recording dock `Pause` and `Resume recording`; the `Voice status` notice names limits and failures.
- Review shows `Spoken notes` and `Voice status`, with `Retry` only for a failed take that still holds audio.

## Where it lives

- [VoiceRecorder](../../Sources/AgentAnnotateKit/Voice.swift#L46): the one serial driver that starts, gates, stops and collects takes and runs transcription.
- [Provider.transcriber](../../Sources/AgentAnnotateKit/Providers.swift#L102): the Viky Engine cloud route for each provider, with compression off so the upload writes no temporary audio file. Finished takes are kept as AAC in [History](history.md), which can transcribe them again.
- [AnnotateApp.voiceCredential](../../Sources/AgentAnnotateKit/AppSettings.swift#L67) and [VoicePage](../../Sources/AgentAnnotateKit/ProvidersPage.swift#L175): the chosen provider, model and key, and the Voice section.
- [AnnotateApp.holdVoice](../../Sources/AgentAnnotateKit/App.swift#L360): closes the audio gate the moment Return, Copy or Review is accepted.
- [SpokenNotes](../../Sources/AgentAnnotateKit/SpokenNotes.swift#L51) and [plan](../../src/notes.rs#L33): the text format and the Rust rule that assigns timed words to screenshots.

## How to prove it

Preconditions: `make check` builds against the Viky Engine checkout. The voice rig in [VoiceRig.swift](../../Tests/AgentAnnotateFixture/VoiceRig.swift) feeds scripted packets through a real engine lease, with scripted transcription and an in-memory key store.

- **Notes and pause.** `--voice` runs the named cases in [checkVoice](../../Tests/AgentAnnotateFixture/VoiceRegression.swift#L6). Speech injected right after Pause or after Return must not reach a take; resumed speech must.
- **Failures and Retry.** The same mode covers capture failure, failed transcription with Retry, the take limit, voice-only Copy, Cancel with a failed take including while a copy waits, blank results, and short or quiet takes.
- **Keys.** It covers a key change mid-request, a removed key failing the take while another provider has a key, Retry after adding a key, Remove beating an in-flight verification, and the shipping transcriber uploading WAV through an injected transport.
- **Word placement.** `cargo test --locked` covers the screenshot rule, removed screenshots and the 500 ms timing trust limit.
- **Provider and model.** `--settings` covers the Voice section offering only providers with a saved key, the catalog models, the OpenAI `gpt-transcribe` default, the first saved key setting the choice, a removed key leaving the choice in place, and the needs-key row.
- **Live.** Owner only: the real microphone and its permission prompt, a real key and request for each provider, and the Keychain. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`.

## Gotchas

- A take whose chosen provider has no key fails and keeps its audio for Retry. It never goes to another provider with a saved key.

- Audio after the user's click must never reach a take. Any new action that ends or pauses recording closes the gate synchronously in its click handler, before any await, the way `holdVoice` does.
- Pause inside the instant a take hits its 300-second limit can still admit audio the microphone already delivered. The engine refuses the gate once its timer has asked to stop; the README states this exception.
- OpenAI transcripts carry no per-word times through Viky Engine today, so every real OpenAI take is one untimed line. Timed placement is reachable only through the fixture and the Rust tests.
- The `--voice` mode prints one line only when every case passes; a failure lists each failing case by name.
