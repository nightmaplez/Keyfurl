<p align="center">
  <img src="Assets/Brand/keyfurl-logo.png" width="112" alt="Keyfurl">
</p>

<h1 align="center">Keyfurl</h1>

<p align="center">
  轻量原生 macOS 菜单栏启动器。用组合键直达常用目标，或展开不抢焦点的引导菜单浏览应用、网站、文件和工作区。
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="docs/assets/hero.png" alt="Keyfurl 引导键菜单与直达快捷键" width="100%">
</p>

## 核心功能

### 引导菜单与直达快捷键

- **引导键菜单**　默认按 `⌥ Space` 展开，也可设置双击修饰键。用单键、方向键或鼠标进入分组，或用 `/` 搜索当前场景的菜单动作名称与分组路径。
- **直达快捷键**　为应用、文件、文件夹、网站或工作区绑定全局组合键（含 Hyper）。可按前台应用设置作用域。多个匹配项共用一键时，通过共享面板选择。
- **分组直达**　分组可绑定菜单单键、直达快捷键或两者，至少选一项。直达键支持前台应用作用域，在共享面板选中分组即可原地展开。
- **场景与免打扰**　为日常、开发或演示使用不同的快捷键配置，通过菜单栏切换，并指定在哪些应用处于前台时暂停快捷键。

<p align="center">
  <img src="docs/assets/demo.gif" alt="Keyfurl 交互演示" width="92%">
</p>

### 收纳目标与打开工作区

- **拖入收纳**　把应用、文件、文件夹、HTTP(S) 链接或 `.webloc` 拖入设置侧栏，或从菜单栏选择「添加当前应用…」。补全绑定并保存草稿后生效。
- **工作区**　一次按顺序打开最多 12 个应用、静态网站、文件或文件夹，可从已有动作挑选，也可批量拖入并自动去重。
- **应用切换**　用直达键智能切换应用，或设置按住预览、松手返回。也可在同一应用的当前桌面窗口间轮换。

### 网站与个性化设置

- **网址模板**　路径段和查询参数值可同时使用 `{input}`（手输）、`{clipboard}`（剪贴板）和 `{selection}`（选区）。例如网址用 `https://example.com/docs/{input}`，动态参数用 `q={selection}`。协议、主机、端口和片段保持固定。
- **浏览器分流**　为不同网站指定浏览器。Chrome、Brave 和 Edge 支持选择已核验的本机用户资料并请求隐私窗口。
- **界面与图标**　在图形界面配置快捷键、整理分组和裁剪自定义图标，也可切换简体中文 / English 与系统、浅色或深色外观。

<p align="center">
  <img src="docs/assets/settings-zh-en.png" alt="Keyfurl 中文浅色与英文深色设置界面" width="100%">
</p>

## 安装与首次打开

### 下载与打开

Keyfurl 支持 **macOS 14 Sonoma 及以上版本**。Universal 安装包同时支持 Apple Silicon 和 Intel Mac。下载地址见 [GitHub Releases](https://github.com/nightmaplez/Keyfurl/releases)。

1. 打开 DMG 或解压 ZIP，将 `Keyfurl.app` 移到「应用程序」。
2. 发行包使用 ad-hoc 签名，未经公证。如果 macOS 阻止首次打开，前往「系统设置 → 隐私与安全」选择「仍要打开」。若该选项不可用，可在终端执行以下命令。

```sh
xattr -cr /Applications/Keyfurl.app
open /Applications/Keyfurl.app
```

### 试用与辅助功能

首次打开会载入示例。按 `⌥ Space` → `A` → `S` 切换 Safari，或按 `⌃⌥C` 直达计算器。

在首次打开的权限引导或「通用设置」中，可前往系统设置为 Keyfurl 授予辅助功能权限，用于键盘菜单导航、搜索、窗口轮换、双击修饰键和读取选区。直达组合键与鼠标选择无需授权。

### 检查更新

从菜单栏或「通用设置 → 关于 Keyfurl」选择「检查更新…」，按需查询 GitHub 上的最新正式版。发现新版后，可自行前往 GitHub 下载。

## 隐私与安全

- 使用原生 macOS 框架，运行时零第三方依赖，无分析或遥测。
- 不执行 Shell 命令、脚本、AppleScript 或自定义 URL Scheme。
- 仅在触发相应网址模板时读取剪贴板或选区，并将值用于该网站请求，不写入配置。
- 配置以本地明文 JSON 原子保存。升级前自动备份原件，损坏或版本过新的配置受只读保护。

## 从源码构建

需要 macOS 14+ 和 Swift 5.9+，可使用 Xcode 或 Command Line Tools。在仓库根目录运行所需命令。

- `make app` 构建本机架构的 `dist/Keyfurl.app`。
- `make run` 构建并打开应用。
- `make test` 运行核心测试。

## 开源协议

本项目采用 MIT 协议。参阅 [LICENSE](LICENSE) 与 [更新日志](CHANGELOG.md)。
