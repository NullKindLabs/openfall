<div align="center">

<a href="https://github.com/NullKindLabs/openfall/releases/latest">
  <img src="assets/github/hero.svg" alt="Openfall — Say it, and your Mac does it." width="100%">
</a>

<br>

[![Version](https://img.shields.io/badge/version-v0.0.1-949DFF?style=flat-square&labelColor=1A1B1F)](https://github.com/NullKindLabs/openfall/releases/tag/v0.0.1)
[![Platform](https://img.shields.io/badge/macOS-26%2B%20Apple%20Silicon-F7F7F5?style=flat-square&labelColor=1A1B1F)](#install)
[![Speech](https://img.shields.io/badge/speech-on%20device-55D6A0?style=flat-square&labelColor=1A1B1F)](#privacy)
[![License](https://img.shields.io/badge/license-MIT-FFD59F?style=flat-square&labelColor=1A1B1F)](LICENSE)
[![Swift](https://img.shields.io/badge/SwiftUI-Native-57C2FF?style=flat-square&labelColor=1A1B1F)](#architecture)

<p><strong>Press ⌥Space, say what you want, and carry on.</strong><br>
Openfall opens your apps and sites, clicks, types and searches for you, and tells you what it found.</p>

<p>
  <a href="#install"><strong>Install</strong></a> ·
  <a href="#features"><strong>Features</strong></a> ·
  <a href="#permissions"><strong>Permissions</strong></a> ·
  <a href="#privacy"><strong>Privacy</strong></a> ·
  <a href="#keyboard-and-voice"><strong>Keyboard and voice</strong></a> ·
  <a href="#build-from-source"><strong>Build</strong></a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/github/home-dark.png">
  <img src="assets/github/home.png" alt="Openfall's window: a line that asks what to do, and the requests of this session with their results" width="640">
</picture>

</div>

> **Early release.** Openfall controls real apps and can make mistakes. Watch what it does, and keep *Ask before something serious* on.

## Features

<table>
<tr>
<td width="50%" valign="top">

### Works in the apps you have
- Reads the front window through macOS Accessibility, and checks **every step** before it happens
- Fills in a whole form from one answer of the model, and thinks again as soon as the screen changes
- Opens apps, clicks, types, presses keys, scrolls and searches
- Answers from what is on the screen
- Stops after 30 steps, after repeated failures, or when you say **"stop"**

</td>
<td width="50%" valign="top">

### Voice, or just type
- **⌥Space** opens a small bar over any app, full-screen ones included
- Apps and sites open **as soon as you stop talking**; tasks leave you a moment to call them off
- The task runs in the same bar: its steps, its questions and the answer
- It keeps listening until you say **"close"**, and "and also…" joins the last request
- Optional **"Hey Openfall"** (off by default)

</td>
</tr>
<tr>
<td width="50%" valign="top">

### Knows your sites
- "Open my CI dashboard" is matched **on your Mac** against your browser history
- Reads Brave, Chrome, Edge, Vivaldi, Arc, Firefox and Zen
- A clear match opens at once, without AI
- One switch turns it off

</td>
<td width="50%" valign="top">

### Few popups, firm limits
- Everyday steps run without asking
- Paying always asks; sending, deleting and running ask unless your request said so
- Passwords, password managers, terminals and System Settings are **off limits**
- The rules are in code, not in the prompt

</td>
</tr>
</table>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/github/bar-dark.png">
  <img src="assets/github/bar.png" alt="The bar with a typed request, a task at work, a step that needs an OK, a question and an answer" width="820">
</picture>

## Install

> **You need:** an Apple silicon Mac with **macOS 26 or later**, and an [OpenCode](https://opencode.ai) key for tasks. Voice also needs [Hex](https://github.com/anomalyco/hex) in Applications; typing works without it.

1. Download **`Openfall-0.0.1-arm64.dmg`** from [Releases](https://github.com/NullKindLabs/openfall/releases/latest).
2. Open it and drag **Openfall** into **Applications**.
3. Open Openfall. This build is **not notarized by Apple**, so macOS blocks the first launch. Go to **System Settings → Privacy & Security → Open Anyway**.
4. The window lists what is still to set up. Press **Add key**, paste your OpenCode key and press **Save**. It is kept in your Keychain.
5. Press **Allow** for Accessibility, and for the microphone if you want voice.

To check the download, put `SHA256SUMS.txt` next to it and run:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

## Permissions

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/github/permissions-dark.png">
  <img src="assets/github/permissions.png" alt="The Permissions settings with two switches for popups and the macOS access rows" width="560">
</picture>

| What | Why | When |
| --- | --- | --- |
| **Accessibility** | Read windows, click and type for you | Needed for tasks |
| **Microphone** | Hear your request | Only for voice |
| *Ask before each new app or site* | Asks before every new app, address and unusual step | Off by default |
| *Ask before something serious* | Asks before paying, and before sending, deleting or running something you did not ask for | On by default |

## Privacy

- **Speech stays on your Mac.** Hex turns it into text locally.
- **Tasks go to your AI provider.** The request, the steps so far, and the visible text and control names of the apps a task uses are sent to OpenCode with your key. This includes parts of a web page that are out of view.
- **Your browser history is read in place and not copied.** For longer tasks, up to five matching page titles and addresses, without query or fragment, go to your provider.
- **Never sent:** screenshots, password values and audio.
- Openfall has no account and no telemetry.

Text on a page can mislead an AI model. The limits above guard against mistakes; they are not a sandbox.

## Keyboard and voice

| Do this | To |
| --- | --- |
| `⌥Space` | Open or close the request bar |
| `Return` | Run the typed request |
| `Esc` | Stop the running task, drop the request, or close the bar |
| `⌘,` | Open the settings |
| `⌘W` | Close the bar, or hide the window |
| Say "stop" | Stop the running task |
| Say "never mind" | Drop the request |
| Say "close" | Close the bar |

A spoken "yes" never approves a popup.

## Architecture

```mermaid
flowchart LR
    You["Voice or typing"] --> Bar["Request bar"]
    Hex["Hex\non-device speech"] --> Bar
    Bar -->|app, site, web search| Open["Opens at once"]
    Bar -->|everything else| Loop["Agent loop"]
    Loop --> Read["Read window\nAccessibility"]
    Read --> Model["DeepSeek V4.1 Flash\nvia OpenCode"]
    Model --> Policy["AgentPolicy\nallow · ask · refuse"]
    Policy --> Act["Up to five steps\nwhile the screen stays the same"]
    Act --> Read
```

`Sources/OpenfallCore` holds the loop, the rules and the request parsing, with no UI. `Sources/Openfall` is the SwiftUI app.

## Build from source

You need Swift 6.2 or later and the macOS 26 SDK.

```sh
swift run OpenfallChecks     # offline tests
scripts/setup-signing.sh     # once: keeps the Accessibility permission across rebuilds
scripts/build-app.sh         # .build/Openfall.app
scripts/build-dmg.sh         # .build/Openfall-VERSION-arm64.dmg and SHA256SUMS.txt
```

Set `VERSION` for a specific release build (`VERSION=0.0.2 scripts/build-app.sh` then `VERSION=0.0.2 scripts/build-dmg.sh`), and set `DIST_DIR=dist` on `build-dmg.sh` to collect the DMG and `SHA256SUMS.txt` there. Pushing a `v*` tag runs `.github/workflows/release.yml` on an Apple silicon macOS runner: it runs the offline checks, builds the arm64 DMG and `SHA256SUMS.txt`, and publishes those assets to a GitHub Release (tags containing `-` are marked prerelease). Manual `workflow_dispatch` runs build and upload the same artifacts with version `0.0.1-dev`, never publish a release, and never require a tag.

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) covers the on-screen checks and the design notes.

## Limits

- Apple silicon and macOS 26 only.
- Tasks run on DeepSeek V4.1 Flash through OpenCode Go or Console. There is no other provider yet.
- Apps that expose little to Accessibility, such as games and some canvas apps, cannot be controlled.
- The build is not notarized.

## License

[MIT](LICENSE) · Copyright © 2026 [NullKindLabs](https://github.com/NullKindLabs)
