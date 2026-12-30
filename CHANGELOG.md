# Changelog

All notable changes to Keyfurl will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.0] - 2026-12-30

### Added

- 可以把应用、文件、文件夹和 HTTP(S) 链接拖入设置侧栏来预填草稿，也可以从菜单栏选择「添加当前应用…」。不超过 64 KiB 的普通 `.webloc` 文件只提取其中的 HTTP(S) 网址。工作区支持按序批量拖入、自动去重和 12 项上限，并汇总跳过的无效、重复与超限项。
- 网址路径段现在支持 `{input}`、`{clipboard}` 和 `{selection}`，与查询模板合并后，每种来源只解析一次。协议、主机、端口和片段保持固定，动态生成的点段（`.` 或 `..`，含编码形式）会在打开前被拦截。
- 分组可以绑定带前台应用作用域的全局直达快捷键，在共享面板中选中后原地展开。新建或编辑分组时，可只绑定菜单单键、只绑定直达快捷键，或同时绑定两者。分组的直达键也可在按键查找和菜单栏状态中定位。
- 菜单栏与通用设置新增「检查更新…」，可手动检查 GitHub 上的最新正式版。

### Changed

- 配置格式由 v5 升至 v6。首次升级自动备份原配置（`config-v5-*.bak`），并保留旧版网址路径中的字面花括号。升级失败、配置损坏或版本过新时继续保持只读保护。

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

[1.1.0]: https://github.com/nightmaplez/Keyfurl/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/nightmaplez/Keyfurl/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/nightmaplez/Keyfurl/releases/tag/v1.0.0
