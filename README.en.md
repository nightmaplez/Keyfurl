<p align="center">
  <img src="Assets/Brand/keyfurl-logo.png" width="112" alt="Keyfurl">
</p>

<h1 align="center">Keyfurl</h1>

<p align="center">
  A lightweight native macOS menu bar launcher for macOS 14+: jump straight to targets with global shortcuts, or unfurl a non-activating leader menu for apps, websites, files, and workspaces.
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple" alt="macOS 14.0+">
  <img src="https://img.shields.io/badge/Arch-Universal%20(Apple%20Silicon%20%26%20Intel)-4A5568" alt="Universal Binary">
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+">
  <img src="https://img.shields.io/badge/Dependencies-Zero%20Runtime-2E7D32" alt="Zero Runtime Dependencies">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License"></a>
</p>

<p align="center">
  <img src="docs/assets/hero.png" alt="Keyfurl Leader Menu and Direct Global Shortcuts for Apps and Websites" width="100%">
</p>

---

## Why Keyfurl

Built natively with SwiftUI, AppKit, and macOS system services with **zero third-party runtime dependencies**, Keyfurl lets you configure everything through a clean GUI while prioritizing **foreground focus preservation, instant responsiveness, safe configuration storage, and strict privacy boundaries**.

<p align="center">
  <img src="docs/assets/demo.gif" alt="Keyfurl Interactive Demo" width="92%">
</p>

## Key Features

- **Dual Launch Workflows**:
  - **Leader Menu**: Press `⌥ Space` (or an optional double-tap modifier) to show a non-activating translucent HUD and navigate nested groups up to 8 levels deep using single keys or arrow keys. Press `/` to search menu actions across the active profile with full key sequences.
  - **Direct Global Shortcuts**: Bind global hotkeys—including Hyper combinations (`⌃⌥⇧⌘` + key)—to apps, files, folders, websites, and workspaces. Multiple actions can **share the same shortcut**: when only one applies to the current frontmost app it launches immediately; otherwise a paginated numeric palette appears.
- **Profiles, App Scopes & Do Not Disturb**:
  - Organize up to 32 profiles (e.g. *Daily*, *Development*, *Presentation*) and switch on the fly via `Tab` at the HUD root or from the menu bar.
  - Scope direct shortcuts to *Global*, *Include specific apps*, or *Exclude specific apps*, with a live foreground preview in Settings and per-shortcut status diagnostics in the menu bar.
  - Global Do Not Disturb app list automatically pauses shortcuts while excluded apps are frontmost and resumes upon switching away, independent of manual pause.
- **Quick Peek, Window Cycling & Workspaces**:
  - **Quick Peek**: Hold a direct app shortcut longer than 140 ms to temporarily reveal the app; release to return immediately to your previous window.
  - **Smart Toggle & Window Cycling** — Keyfurl unhides a hidden app first, leaving minimized windows alone. If no normal window is visible on the current Space, Keyfurl asks the app to reopen, much like clicking its Dock icon. The app decides which window to restore. Trigger the shortcut again with a window in front to hide the app, or enable *Cycle Windows* to cycle through its visible standard windows on the current Space.
  - **Workspaces**: Launch up to 12 apps, websites, files, or folders in order with a single action, with batch selection from existing actions.
- **Browser Routing & Dynamic Queries**:
  - Route specific websites to Safari, Chrome, Arc, Brave, Edge, Firefox, or Orion, including verified local profile selection and private/incognito windows for Chrome, Brave, and Edge.
  - Compose dynamic query templates with `{input}` (non-activating prompt), `{clipboard}` (plain text), and `{selection}` (Accessibility selected text), UTF-8 percent-encoded per value.
- **Bilingual UI, Appearance & Custom Icons**:
  - Instant switching between Simplified Chinese and English, plus System, Light, and Dark appearance modes.
  - Interactive square image cropping into 128×128 PNG thumbnails, alongside on-demand HTTPS `/favicon.ico` caching for websites using automatic icons.

<p align="center">
  <img src="docs/assets/settings-zh-en.png" alt="Keyfurl Settings in Simplified Chinese Light Mode and English Dark Mode" width="100%">
</p>

---

## Privacy & Security Boundaries

Keyfurl is intentionally constrained to stay predictable and safe:

- **No Arbitrary Command Execution**: No shell commands, scripts, terminal launchers, AppleScript execution, or custom URL schemes. Every app, file, and folder target resolves symlinks and verifies its real type before launch, blocking executable scripts and disguised wrappers.
- **Zero Telemetry & Minimal Event Access**: No analytics or background tracking. Single-key capture runs only while the HUD or palette is open and Accessibility is granted; keystrokes are never logged or persisted. Clipboard and selection values are read only on demand when a dynamic query fires.
- **Safe Atomic Configuration**: Stored as formatted UTF-8 JSON at `~/Library/Application Support/Keyfurl/config.json` (currently `schemaVersion: 5`). Upgrading legacy configs (`v1`–`v4`) always writes a verified backup (`config-v<source>-<UUID>.bak`) first, and malformed or future-version configs stay strictly read-only.

---

## Installation & First Launch

### 1. Download a Release (Recommended)

Download the latest Universal Binary (supports both **Apple Silicon** and **Intel** Macs running **macOS 14.0 Sonoma or later**) from [GitHub Releases](../../releases):

- `Keyfurl-<version>-universal.dmg`: Open the disk image and drag `Keyfurl.app` into `Applications`.
- `Keyfurl-<version>-universal.zip`: Unzip and move `Keyfurl.app` into `/Applications`.

After installing, choose **Check for Updates…** from the menu bar or **General → About Keyfurl**. Keyfurl contacts GitHub Releases only when you request a check and compares versions locally. If a newer stable version is available, choose **Download on GitHub** to read the release notes and pick an installer. Checks never upload your configuration or automatically download or install updates.

> [!NOTE]
> **About Open-Source Code Signing (Ad-hoc / Unnotarized)**
>
> Prebuilt releases from GitHub Actions use ad-hoc signing and are not notarized with an Apple Developer ID. On first launch, macOS Gatekeeper may warn that the developer cannot be verified or that the app is damaged.
>
> Move `Keyfurl.app` to `/Applications`, then clear the quarantine attribute in Terminal:
>
> ```sh
> xattr -cr /Applications/Keyfurl.app
> open /Applications/Keyfurl.app
> ```
>
> Alternatively, open **System Settings → Privacy & Security** and click **Open Anyway**.

### 2. First Launch & Accessibility Permission

On first launch, Keyfurl loads a ready-to-try sample configuration:

| Action | Default Sample |
| --- | --- |
| Open Leader Menu | `⌥ Space` |
| Toggle Safari | `⌥ Space` → `A` → `S` |
| Open GitHub | `⌥ Space` → `W` → `G` |
| Open Downloads | `⌥ Space` → `D` |
| Toggle Calculator | `⌃ ⌥ C` |
| Toggle Reminders | `⌃ ⌥ R` |

To use a common macOS shortcut such as `⇧⌘3` to open an app, turn off the corresponding shortcut in **System Settings → Keyboard → Keyboard Shortcuts → Screenshots**. Record it in Keyfurl and click **Save**. The reminder shows what the shortcut usually does. Keyfurl blocks new bindings while macOS still uses the shortcut. When you switch away from System Settings, Keyfurl suspends shortcuts taken over by macOS and tries to restore any that macOS has released.

Without Accessibility permission, direct global shortcuts and mouse selection in the HUD still work. Granting Accessibility enables single-key HUD navigation, menu search, window cycling, double-tap modifier triggers, and `{selection}` queries.

<details>
<summary>Accessibility is toggled on, but keyboard navigation still doesn't work?</summary>

After moving the app or installing an updated build with a different signature, macOS may keep an outdated TCC entry:

1. Open Keyfurl **General Settings** and click **Reveal Current App in Finder**.
2. Open **System Settings → Privacy & Security → Accessibility**.
3. Remove the old Keyfurl entry (`-`), add the current `/Applications/Keyfurl.app` (`+`), and enable it.
4. Return to Keyfurl and verify the status shows **Accessibility Granted**.

If the HUD warns that **Secure Input is active**, leave the password field or secure input session before opening the menu.

</details>

---

## Building from Source

Requires macOS 14+ and Swift 5.9+ (either Xcode or standalone Command Line Tools; no third-party packages required for app builds).

### Local Build

```sh
git clone https://github.com/nightmaplez/Keyfurl.git
cd Keyfurl

# Build a release app bundle for the current architecture (dist/Keyfurl.app)
make app
open dist/Keyfurl.app
```

> When developing repeatedly on one Mac, sign with a stable local identity via `make app SIGN_IDENTITY="YourSigningIdentity"` at a fixed path to avoid re-granting Accessibility permissions after every rebuild.

### Testing & Bundle Verification

```sh
# Run KeyfurlCore unit tests (automatically builds pinned swift-corelibs-xctest on CLT-only machines)
make test

# Run offline smoke checks using isolated temporary configs
bash Scripts/Smoke.sh offline

# Rebuild and verify bundle structure, Info.plist, signature, test-framework isolation, and icons
make verify
```

### Universal Binary Release Packaging

```sh
# Build arm64 + x86_64 separately, combine with lipo, sign, and produce .zip, .dmg, and SHA256SUMS.txt
bash Scripts/release.sh
```

Artifacts are generated in `release/`. Pass `SIGN_IDENTITY="Developer ID Application: ..."` when signing with an Apple Developer certificate.

---

## License

Released under the [MIT License](LICENSE). See [CHANGELOG.md](CHANGELOG.md) for release history.
