# Settings

`Settings… ⌘,` in the menu bar item opens one dark window with a sidebar of sections. It reopens on the last section used. This page covers the window, General, Providers and Links; [History](history.md), [Transformations](transformations.md) and [Shortcuts](shortcuts.md) cover their own sections. The sidebar follows the case order of `SettingsSection`, History first.

## Sub-features

- `window` shows the sidebar and one section page, remembers the section and hosts dialogs over a scrim. It opens on top with the keyboard in the Space the user is in, also over a full-screen app, and is an ordinary window: while it is open Annotate has a Dock icon, a place in ⌘Tab and its menus, and the window can be made taller, zoomed and minimized. ⌘W closes it and Esc does not. Clicking the Dock icon or opening the app brings it back instead of opening the picker. Going to another app and back keeps the open session.
- `general` groups Capture (`When finished`: copy, or copy and paste into the app you were in; `Dim outside the capture`), Voice (`Provider` and `Model`, or "Voice needs a provider key." with `Open Providers`), History (`Keep sessions` for 7 or 30 days, stored as `sessionRetentionDays`, default 30), Appearance (`Accent color`: Green, Blue, Purple, Pink or Yellow, stored as `accentColor`, default Green) and Permissions (Screen Recording, Microphone, and Accessibility while When finished pastes, each Allowed or Not allowed with `Open System Settings`).
- `providers` lists Groq, OpenAI, ElevenLabs, Mistral, Fireworks, xAI and OpenRouter, each tagged with what it is used for. A key goes through none, typing, verifying, saved (masked), refused with the provider's reason, or unreachable. A saved key that a transcription request refused shows `Refused · 401` with `Replace` until a new key verifies. The provider verifies the key before it is stored in the Keychain under service `com.mikeben.agent-annotate`, account `<provider>-api-key`. Remove wins over a verification in flight.
- `links` shows `agent-annotate://capture` with a copy button and the current picker shortcut.

## How a user gets there

- Menu bar item `Settings…`, `History…` for the History section, or ⌘, while the menu is open. Opening Settings pauses a recording and closes an open picker.
- General's `Open Providers` and the toolbar's `Open Providers` after a refused key open Providers.
- Sidebar items by accessibility label: `History`, `General`, `Providers`, `Transformations`, `Shortcuts`, `Links`.
- Provider rows: `Add key`, the key field, `Save`, `Replace`, `Remove <Provider>`.

## Where it lives

- [SettingsWindow](../../Sources/AgentAnnotateKit/SettingsWindow.swift#L90): the window, sidebar, remembered section and dialog host.
- [AnnotateApp.showSettings](../../Sources/AgentAnnotateKit/AppSettings.swift#L19) and [WindowFront](../../Sources/AgentAnnotateKit/Environment.swift#L7): opening a section and bringing one of the app's windows to the front.
- [makeStatusMenu](../../Sources/AgentAnnotateKit/StatusMenu.swift#L82), [openStatusMenu](../../Sources/AgentAnnotateKit/StatusMenu.swift#L69) and [MenuBarScreen](../../Sources/AgentAnnotateKit/StatusMenu.swift#L19): the menu bar menu and where it opens.
- [GeneralPage](../../Sources/AgentAnnotateKit/SettingsPages.swift#L29), [PermissionRow](../../Sources/AgentAnnotateKit/SettingsPages.swift#L10) and [LinksPage](../../Sources/AgentAnnotateKit/SettingsPages.swift#L160).
- [Accent](../../Sources/AgentAnnotateKit/Accent.swift#L3) and [AccentPicker](../../Sources/AgentAnnotateKit/Accent.swift#L87): the accent colors, the theme colors made from them, the remembered choice and the swatches.
- [Provider](../../Sources/AgentAnnotateKit/Providers.swift#L14): the provider list, key accounts, masking, voice and text models, transcriber routes and verification.
- [ProviderKeys](../../Sources/AgentAnnotateKit/ProviderKeys.swift#L4) and [ProvidersPage](../../Sources/AgentAnnotateKit/ProvidersPage.swift#L155): key states, verification, refusals, Remove, and the Providers section.
- [KeychainKeyStore](../../Sources/AgentAnnotateKit/Providers.swift#L163): the Keychain storage behind the `KeyStore` seam.

## How to prove it

Preconditions: `make check` builds; keys live in an in-memory store and verification is scripted, so no check reaches the Keychain or the network.

- **General, Links and keys.** `--settings` drives the real pages: When finished with the Accessibility row it brings, Dim outside the capture, Keep sessions, each accent color with its contrast, the redrawn toolbar and the choice on the next launch, the remembered Video mode, both Screen Recording states, the copied link, the remembered section, and each key state, including the refused reason with the key scrubbed, unreachable, masked saved keys and Remove. It places the status menu for clicks on two display layouts, under a notch display's taller bar and with stale icon positions, and opens it from the keyboard. It checks that Settings is an ordinary window at the normal window level with a Dock icon, that ⌘H works only while it is open and nothing records, and sends it typing, ⌘A, ⌘Z, ⇧⌘Z, ⌘C, ⌘X, ⌘V and ⌘W. It prints `Settings general, links, remembered section, provider keys, voice choice, window and status menu place checks passed`.
- **Remove wins.** `--voice` removes a key while its verification is held and expects nothing stored.
- **Refused key.** `--journey` follows a 401 from transcription to `Refused · 401`, Replace and a new verified key clearing it.
- **Renders.** `make fixture OUT=build/fixture` writes `settings-<section>.png` for every section plus the dialog and shortcut states.
- **Live.** Owner only: real keys verified by each provider, a refused key, and the Keychain across launches. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`; `make fixture` for the renders.

## Gotchas

- The accent colors every primary button, selection, switch and the capture outline. Ink, the app icon and the red paused, muted and delete states keep their own colors.
- `openai-api-key` is the account the earlier OpenAI-only key used, so an existing key keeps working.
- Replacing a saved key takes Remove, then Add key, except for a refused key, which offers Replace. If the Keychain refuses Remove, the row keeps the masked key and shows the Keychain's reason.
- The app is a menu bar accessory, so its main menu shows only while Settings is open. Hidden, its Edit menu still gives text fields such as review's ⌘Z, ⇧⌘Z, ⌘X, ⌘C, ⌘V and ⌘A. Dock and review shortcuts still come first because their panel handles key equivalents before the menu.
- On macOS 27 another process draws the menu bar, and the frame of the item's window in this process can be stale. The menu opens from the click: the display that holds the pointer, 8 points below that display's bar and, when the event's offset lies inside the button, the icon's left edge. Otherwise the pointer is taken as the middle of the icon. Only the keyboard and VoiceOver open it from the button. `popUp` places the menu's first item, not its frame, at the point, and the menu has 5 points of padding above that item; closer than 6 points to the bar it is cut and opens scrolled.
- macOS may ignore an activation request from a menu bar app, and an ordinary window then gets no keyboard. `WindowFront.showInDock` makes Annotate a regular app while Settings is open and, if it is still not active after 300 ms, asks LaunchServices to bring it forward. The quit question is a non-activating panel, which takes the keyboard either way.
- Anthropic, Google and a custom endpoint are not built; the provider list is exactly the seven above.
