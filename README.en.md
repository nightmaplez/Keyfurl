<p align="center">
  <img src="Assets/Brand/keyfurl-logo.png" width="112" alt="Keyfurl">
</p>

<h1 align="center">Keyfurl</h1>

<p align="center">
  A lightweight native menu bar launcher for macOS. Jump straight to your favorites with a shortcut or browse apps, websites, files, and workspaces in a leader menu that leaves your current app in focus.
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <img src="docs/assets/hero.png" alt="Keyfurl leader menu and direct shortcuts" width="100%">
</p>

## Features

### Leader menu and direct shortcuts

- **Leader menu** — Press `⌥ Space` or set a double-tap modifier to open the menu. Navigate with single keys, arrow keys, or the mouse. Press `/` to search the current profile’s menu actions by name or group path.
- **Direct shortcuts** — Assign global shortcuts, including Hyper combinations, to apps, files, folders, websites, or workspaces. Limit them by frontmost app and pick from a shared palette when several items match the same shortcut.
- **Group shortcuts** — Give a group a menu key, a direct shortcut, or both. Direct shortcuts can have app scopes, and picking a group from the shared palette opens it in place.
- **Profiles and Do Not Disturb** — Keep separate shortcut sets for daily use, development, or presentations. Switch profiles from the menu bar and pause shortcuts while specified apps are in front.

<p align="center">
  <img src="docs/assets/demo.gif" alt="Keyfurl interaction demo" width="92%">
</p>

### Adding items and opening workspaces

- **Drag to add** — Drop an app, file, folder, HTTP(S) link, or `.webloc` into the Settings sidebar, or choose **Add Current App…** in the menu bar. Assign a binding and save the draft to use it.
- **Workspaces** — Open up to 12 apps, static websites, files, or folders in order with one shortcut. Pick from existing actions or drop in several items at once. Keyfurl skips duplicates.
- **App switching** — Use a direct shortcut to toggle an app, or hold it to peek and release it to return. You can also cycle through an app’s windows on the current desktop.

### Websites and customization

- **URL templates** — Use `{input}` (typed text), `{clipboard}`, or `{selection}` in path segments and query values together. For example, enter `https://example.com/docs/{input}` as the URL and `q={selection}` as the query. The scheme, host, port, and fragment stay fixed.
- **Browser routing** — Choose a browser per website. Chrome, Brave, and Edge support verified local profiles and private window requests.
- **Appearance and icons** — Configure shortcuts, organize groups, and crop custom icons in Settings. Choose Simplified Chinese or English and System, Light, or Dark appearance.

<p align="center">
  <img src="docs/assets/settings-zh-en.png" alt="Keyfurl Settings in Simplified Chinese light mode and English dark mode" width="100%">
</p>

## Installation and first launch

### Download and open

Keyfurl requires **macOS 14 Sonoma or later**. The Universal build supports Apple Silicon and Intel Macs. Download it from [GitHub Releases](https://github.com/nightmaplez/Keyfurl/releases).

1. Open the DMG or unzip the ZIP, then move `Keyfurl.app` to Applications.
2. Release builds are ad-hoc signed and unnotarized. If macOS blocks the first launch, choose **Open Anyway** in **System Settings → Privacy & Security**. If the option is unavailable, run these commands in Terminal.

```sh
xattr -cr /Applications/Keyfurl.app
open /Applications/Keyfurl.app
```

### Try the sample and grant Accessibility access

Keyfurl loads a sample configuration on first launch. Press `⌥ Space` → `A` → `S` to switch to Safari, or `⌃⌥C` to jump to Calculator.

Use the first-launch prompt or Keyfurl’s General settings to grant Accessibility access in System Settings. This enables keyboard menu navigation, search, window cycling, double-tap modifier triggers, and reading selected text. Direct shortcuts and mouse selection work without this permission.

### Check for updates

Choose **Check for Updates…** in the menu bar or under **General → About Keyfurl** to check GitHub for the latest stable release. If one is available, you can open GitHub to download it.

## Privacy and security

- Built with native macOS frameworks, with zero third-party runtime dependencies and no analytics or telemetry.
- Keyfurl runs no shell commands, scripts, AppleScript, or custom URL schemes.
- Clipboard and selected text are read only when you trigger a matching URL template. Values go to the destination website and stay out of the saved configuration.
- Configuration is saved atomically as local, plain-text JSON. Upgrades back up the original first. Damaged configurations and newer formats are protected in read-only mode.

## Building from source

Use macOS 14+ and Swift 5.9+ with Xcode or Command Line Tools. Run the command you need from the repository root.

- `make app` builds `dist/Keyfurl.app` for the current architecture.
- `make run` builds and opens the app.
- `make test` runs the core test suite.

## License

Keyfurl is released under the MIT License. See the [license](LICENSE) and [changelog](CHANGELOG.md).
