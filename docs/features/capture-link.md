# Capture link

A host app or script opens `agent-annotate://capture` to show the picker, exactly as ⇧⌘A does. This link and the clipboard are the only ways a host talks to Annotate.

## Sub-features

- `route` accepts only `agent-annotate://capture` with no path, user, port or fragment; query strings are ignored.
- `registration` declares the scheme in the bundle, so LaunchServices launches the app and the app is its own Screen Recording permission subject.

## How a user gets there

- `open "agent-annotate://capture"` from a terminal or a host. It launches the app if needed.

## Where it lives

- [AnnotateApp.application(_:open:)](../../Sources/AgentAnnotateKit/App.swift#L146): parses the link and opens the picker.
- [CFBundleURLTypes](../../Sources/Info.plist#L25): the scheme declaration and the bundle ID.

## How to prove it

Preconditions: `make check` builds.

- **Routing.** `--public-interface` calls the real URL delegate offscreen, expecting accepted links to open the picker and other schemes, hosts and paths to be ignored.
- **Bundle.** `--check-bundle-info Sources/Info.plist build/agent-annotate build/AppIcon.icns` requires the bundle ID, the display name Annotate, the app icon and its catalog name, the single `agent-annotate` scheme, the microphone text and a matching executable. macOS 26 and later show `assets/Assets.car`; after changing `assets/AppIcon.icon`, rebuild it with `make icon-catalog`, which needs Xcode.
- **Live.** Owner only: with the signed bundle built by `make`, run `open "agent-annotate://capture"` with the app quit and again while it runs. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`.

## Gotchas

- The link takes no parameters in v1. Adding one is a Public interface change, so it updates the README contract.
- The fixture calls the delegate directly. It proves the parsing, not that LaunchServices delivers the link; only the live step does.
