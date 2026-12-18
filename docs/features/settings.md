# Settings

`Settings… ⌘,` in the menu bar item opens one dark window with the app icon and name above a sidebar of sections. It reopens on the last section used. This page covers the window, General, Providers and Links; [History](history.md), [Transformations](transformations.md) and [Shortcuts](shortcuts.md) cover their own sections. The sidebar follows the case order of `SettingsSection`, History first.

## Sub-features

- `window` shows the sidebar and one section page, remembers the section and hosts dialogs over a scrim.
- `general` groups Capture (`When finished`: copy, or copy and paste into the app you were in; `Dim outside the capture`), Voice (`Provider` and `Model`, or "Voice needs a provider key." with `Open Providers`), History (`Keep sessions` for 7 or 30 days, stored as `sessionRetentionDays`, default 30) and Permissions (Screen Recording, Microphone, and Accessibility while When finished pastes, each Allowed or Not allowed with `Open System Settings`).
- `providers` lists Groq, OpenAI, ElevenLabs, Mistral, Fireworks, xAI and OpenRouter, each tagged with what it is used for. A key goes through none, typing, verifying, saved (masked), refused with the provider's reason, or unreachable. A saved key that a transcription request refused shows `Refused · 401` with `Replace` until a new key verifies. The provider verifies the key before it is stored in the Keychain under service `com.mikeben.agent-annotate`, account `<provider>-api-key`. Remove wins over a verification in flight.
- `links` shows `agent-annotate://capture` with a copy button and the current picker shortcut.

## How a user gets there

- Menu bar item `Settings…`, `History…` for the History section, or ⌘, while the menu is open. Opening Settings pauses a recording.
- General's `Open Providers` and the toolbar's `Open Providers` after a refused key open Providers.
- Sidebar items by accessibility label: `History`, `General`, `Providers`, `Transformations`, `Shortcuts`, `Links`.
- Provider rows: `Add key`, the key field, `Save`, `Replace`, `Remove <Provider>`.

## Where it lives

- [SettingsWindow](../../Sources/AgentAnnotateKit/SettingsWindow.swift#L74): the window, sidebar, remembered section and dialog host.
- [AnnotateApp.showSettings](../../Sources/AgentAnnotateKit/AppSettings.swift#L10) and [makeStatusMenu](../../Sources/AgentAnnotateKit/AppSettings.swift#L203): opening a section and the menu bar menu; [openStatusMenu](../../Sources/AgentAnnotateKit/AppSettings.swift#L145) opens it on the display whose menu bar was clicked.
- [GeneralPage](../../Sources/AgentAnnotateKit/SettingsPages.swift#L29), [PermissionRow](../../Sources/AgentAnnotateKit/SettingsPages.swift#L10) and [LinksPage](../../Sources/AgentAnnotateKit/SettingsPages.swift#L156).
- [Provider](../../Sources/AgentAnnotateKit/Providers.swift#L14): the provider list, key accounts, masking, voice and text models, transcriber routes and verification.
- [ProviderKeys](../../Sources/AgentAnnotateKit/ProviderKeys.swift#L4) and [ProvidersPage](../../Sources/AgentAnnotateKit/ProvidersPage.swift#L155): key states, verification, refusals, Remove, and the Providers section.
- [KeychainKeyStore](../../Sources/AgentAnnotateKit/Providers.swift#L164): the Keychain storage behind the `KeyStore` seam.

## How to prove it

Preconditions: `make check` builds; keys live in an in-memory store and verification is scripted, so no check reaches the Keychain or the network.

- **General, Links and keys.** `--settings` drives the real pages: When finished with the Accessibility row it brings, Dim outside the capture, Keep sessions, the remembered Video mode, both Screen Recording states, the copied link, the remembered section, and each key state, including the refused reason with the key scrubbed, unreachable, masked saved keys and Remove. It also opens the status menu from a stand-in item window after a click on another display's bar and expects the menu to wait until that window has moved under the pointer. It prints `Settings general, links, remembered section, provider keys, voice choice and status menu display checks passed`.
- **Remove wins.** `--voice` removes a key while its verification is held and expects nothing stored.
- **Refused key.** `--journey` follows a 401 from transcription to `Refused · 401`, Replace and a new verified key clearing it.
- **Renders.** `make fixture OUT=build/fixture` writes `settings-<section>.png` for every section plus the dialog and shortcut states.
- **Live.** Owner only: real keys verified by each provider, a refused key, and the Keychain across launches. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`; `make fixture` for the renders.

## Gotchas

- `openai-api-key` is the account the earlier OpenAI-only key used, so an existing key keeps working.
- Replacing a saved key takes Remove, then Add key, except for a refused key, which offers Replace. If the Keychain refuses Remove, the row keeps the masked key and shows the Keychain's reason.
- The app is a menu bar accessory, so it installs a hidden main menu whose Edit menu gives Settings text fields ⌘Z, ⇧⌘Z, ⌘X, ⌘C, ⌘V and ⌘A. Dock and review shortcuts still come first because their panel handles key equivalents before the menu.
- With a menu bar on each display, a click on the item in another display's bar is what moves the bar there, and the item reaches that display about 80 ms after the click. Opening the menu at once would anchor it under the item on the display it is leaving, so the menu waits for the move, or opens anyway after one second.
- Anthropic, Google and a custom endpoint are not built; the provider list is exactly the seven above.
