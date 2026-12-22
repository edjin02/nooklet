# Nooklet

A little nook for music, files, and AI usage at the top of your Mac.

| Tab | What you can do |
| --- | --- |
| **Home** | Control playback, switch audio outputs, adjust volume and brightness, and see calendar events. |
| **Shelf** | Drop files, links, images or text. Preview, copy, annotate, and share items. |
| **AI Usage** | Check Codex and Claude Code limits, usage, credit balances, and reset times when available. |

## Build and run

Use macOS 14 or later and a recent full Xcode installation. The first build downloads the pinned Swift packages.

```sh
./scripts/build-app.sh
open .build/Nooklet.app
```

The build script uses `/Applications/Xcode.app` by default. Set `DEVELOPER_DIR` if Xcode is installed elsewhere. The Xcode project and scheme retain their upstream `boringNotch` names.

## Getting started

Move your pointer to the notch to expand it. Use the house, tray, and bar-chart icons to switch tabs. You can use Home and Shelf without signing into either AI provider.

- **Home:** Play something in a macOS Now Playing app. Choose a player under Settings → Media if needed. Hold Option before entering the notch and scroll on the left for brightness or on the right for volume.
- **Shelf:** Drag items onto the notch. Use **Paste image** for a clipboard screenshot. To import new screenshots automatically, choose a folder under Settings → Shelf → Screenshot Pocket. Use **Stop watching** to disconnect it.
- **Codex:** Install the Codex CLI and sign in. Opening AI Usage queries the CLI through the bundled helper. If account history is incomplete, Nooklet reads local Codex session token counters for missing days. Totals use UTC. Click the available reset count to see reported expiration dates. The view is read-only.
- **Claude Code:** Open AI Usage → Claude Code → Connect Claude Code. Copy the status-line command into your Claude Code configuration. The panel also provides a wrapper for an existing status line. Recopy the command if you move the app.

## Local data and permissions

Shelf metadata, managed copies, and the Claude usage snapshot are stored under `~/Library/Application Support/Nooklet/`. The Claude status-line reader stores selected usage fields, not the input payload. The last Codex usage snapshot is cached in app preferences. The Codex CLI may contact its provider. Nooklet does not need a separate API key.

Depending on enabled features, macOS may ask for camera, calendar, reminders, automation, or accessibility access. You can review these in System Settings → Privacy & Security.

Before uninstalling, save anything you keep only on the Shelf and remove the Nooklet command from your Claude Code status line. Quit the app and remove the bundle. Delete the Nooklet support folder only if you also want to remove its stored data.

## Tests

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
./scripts/test-shelf.sh
```

## Credits and licensing

Nooklet is an independent fork of [boring.notch](https://github.com/TheBoredTeam/boring.notch/tree/b7611bbf32c627a3427408fc142486900d71a23f). The combined application is distributed under the [GNU GPL v3](LICENSE). The [original MIT notice](LICENSE-MIT) and [third-party notices](BoringNotch/THIRD_PARTY_LICENSES) are retained. Changes include the AI usage view, Shelf tools, Home controls, and Nooklet branding.
