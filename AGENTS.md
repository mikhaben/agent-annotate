# Agent Annotate

## North star

Agent Annotate is a standalone Mac app for marking up the screen and handing the result to a coding agent: annotated screenshots, typed instructions and spoken notes, delivered through the clipboard. It knows nothing about any agent host. A host reaches it only by opening `agent-annotate://capture` and reading what Copy puts on the pasteboard. Everything the user captures stays visible to them until they copy, save or discard it. Every finished session (screenshots, video, voice audio, transcript, typed text and the copied result) is kept on this Mac in History for 30 days by default, or 7 if the user chooses, and then deleted; nothing in History is uploaded. The only things that leave the Mac over the network are a provider key sent to its provider for verification when the user saves it, voice audio sent to the chosen provider for transcription while Voice is on or when the user chooses Transcribe again in History, and transcribed text sent to the chosen text provider when the user has set up transformations.

## Orientation

- What each feature does, where its code lives and how to prove it: read [the feature map](docs/features/README.md) before changing or testing a feature.
- How to build, check and drive the app, and which checks only the owner can run: read [the testing guide](test/TESTING.md) before running anything beyond `make check`.
- The Swift app is the `AgentAnnotateKit` target. The Rust crate in `src/` owns mark history and spoken-note placement and is linked as a static library through [AnnotateCore.h](Sources/AnnotateCore/AnnotateCore.h). A change to an exported Rust function changes that header in the same commit.
- Voice comes from Viky Engine, a separate checkout expected at `../Viky/viky-engine`. Treat it as read-only. `make` runs its bridge script before every build, and `Package.swift` stops naming that path when it is missing.
- The README's Public interface section is the contract hosts build against: the Capture v1 text, the pasteboard items, the capture link and the bundle ID. A change there breaks hosts, so it updates the README and the `--public-interface` and `--check-bundle-info` fixture checks with it.

## Rules

- Keep every host's name out of this repository, including docs, tests and fixtures. The connector that pairs this app with a host lives in its own repository.
- Never turn a failure, refusal, cutoff or missing result into a silent empty success, and never close or clear a session that still holds unsaved video, untranscribed audio or a failed take. Show it instead: a dock notice, review with Retry, or Save video and Discard.
- Fixtures and checks never open an audio device, read or write the Keychain, make a network request, write the general pasteboard, capture the screen, register a global hot key, request a permission, launch the app bundle, or write Application Support or the Trash. History uses a `SessionStore` rooted under `build/`. Go through the seams in [AnnotateApp.init](Sources/AgentAnnotateKit/App.swift#L52) and [AppEnvironment](Sources/AgentAnnotateKit/Environment.swift#L5) and use synthetic frames.
- `make` and `make bundle` sign with the owner's Apple Development identity, or ad hoc on a machine without one. Agents run `make check` or `make fixture`, which never sign.

## Checks

`heavy` is the maintainer's limiter for heavy jobs on one machine; without it, drop the prefix.

```sh
timeout 2400 heavy -- make check
```

The [Makefile](Makefile) `check` target is the gate. `make source-check` runs only the comment ban and the 1000-line cap from [check-source.py](scripts/check-source.py), in under a second and without the engine.

Delivery: direct to main.
