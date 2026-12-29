# Changelog

All notable changes to Keyfurl will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.1] - 2026-12-29

### Fixed

- 在 macOS 中关闭截屏等快捷键后，可以在 Keyfurl 中保存 `⇧⌘3` 等常用组合键。录制框仍会提示原有用途。
- 切出「系统设置」时，Keyfurl 会重新检查快捷键占用，更新注册状态和草稿提示。
- 当应用的普通窗口全部关闭或最小化时，「智能切换」会请求应用重新打开窗口。具体恢复哪个窗口由应用决定。
- 唤起已隐藏的应用时，只要有普通窗口恢复显示，其他已最小化的窗口就会保持原状。快速连续切换也不会再误报隐藏失败。

## [1.0.0] - 2026-12-28

### Added

- **Native macOS Menu Bar Launcher**: Zero third-party runtime dependencies, built with SwiftUI, AppKit, and Carbon/Accessibility system services for macOS 14 Sonoma and later (Universal Binary: Apple Silicon & Intel).
- **Two Launch Modes**:
  - **Leader Menu** (`⌥ Space` by default, optional double-tap modifier trigger): Expand a non-activating floating HUD and navigate multi-level groups (up to 8 levels) with single keys, arrow keys, or `/` menu search.
  - **Direct Global Shortcuts**: Bind global hotkeys directly to apps, files, folders, websites, and workspaces, including Hyper (`⌃⌥⇧⌘`) combinations and shared-key conflict palette pagination.
- **Profiles, Scopes & Do Not Disturb**: Multiple profiles with Tab switching in the HUD, per-shortcut application scopes (global / include / exclude) with live foreground preview, menu bar shortcut status diagnostics, and global Do Not Disturb app exclusions.
- **Quick Peek, Window Cycling & Workspaces**: Hold-to-peek for direct app shortcuts, multi-window cycling for the frontmost app, and ordered multi-target workspaces (up to 12 apps, websites, files, or folders).
- **Websites, Browser Routing & Dynamic Queries**: Route websites to Safari, Chrome, Arc, Brave, Edge, Firefox, or Orion, with verified profile & private window support for Chrome/Brave/Edge, plus `{input}`, `{clipboard}`, and `{selection}` query templates.
- **Custom Icons, Localization & Appearance**: Local image cropping into 128×128 PNG thumbnails, automatic HTTPS favicon caching, Simplified Chinese / English interface switching, and Light / Dark / System appearance modes.
- **Safe Configuration & Optional iCloud Sync**: Atomic JSON storage (`schemaVersion: 5`) with automatic pre-migration backups (`v1`–`v4`), read-only protection for malformed/future configs, import preview, and opt-in iCloud Documents sync for properly signed builds.
- **Strict Security Boundaries**: No shell, script, terminal, AppleScript, or custom URL scheme execution; symlinks and targets are validated before launch.

[1.0.1]: https://github.com/nightmaplez/Keyfurl/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/nightmaplez/Keyfurl/releases/tag/v1.0.0
