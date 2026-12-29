<p align="center">
  <img src="Assets/Brand/keyfurl-logo.png" width="112" alt="Keyfurl">
</p>

<h1 align="center">Keyfurl</h1>

<p align="center">
  面向 macOS 14+ 的轻量原生菜单栏启动器：组合键直达目标，或展开无焦点引导菜单逐级浏览应用、网站、文件与工作区。
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple" alt="macOS 14.0+">
  <img src="https://img.shields.io/badge/Arch-Universal%20(Apple%20Silicon%20%26%20Intel)-4A5568" alt="Universal Binary">
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+">
  <img src="https://img.shields.io/badge/Dependencies-Zero%20Runtime-2E7D32" alt="Zero Runtime Dependencies">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License"></a>
</p>

<p align="center">
  <img src="docs/assets/hero.png" alt="Keyfurl 引导键菜单与全局快捷键直达应用和网站" width="100%">
</p>

---

## 为什么选择 Keyfurl

Keyfurl 使用纯原生 SwiftUI、AppKit 与 macOS 系统服务构建，**运行时零第三方依赖**，全部配置均可在图形界面中完成，核心设计始终围绕**不抢夺前台焦点、即时响应、配置安全与清晰的隐私边界**。

<p align="center">
  <img src="docs/assets/demo.gif" alt="Keyfurl 交互演示" width="92%">
</p>

## 核心特性

- **双路径启动体验**：
  - **引导键菜单（Leader Menu）**　默认按下 `⌥ Space`（可选配置双击单个修饰键）弹出不抢焦点的毛玻璃浮窗，用单键、方向键或鼠标逐级浏览多达 8 层分组。按 `/` 可实时搜索当前场景的所有菜单动作并显示完整路径。
  - **直达全局快捷键（Direct Shortcuts）**　为常用应用、文件、文件夹、网站或工作区绑定全局热键，支持 Hyper 组合（`⌃⌥⇧⌘` + 主键）。分组可只绑菜单单键、只绑直达快捷键，也可两者都绑。动作与分组可**共享同一快捷键**，按前台应用筛选后，仅一项匹配时直接触发，多项匹配时弹出分页选择面板。
- **拖入收纳与快捷添加**　把应用、文件、文件夹、HTTP(S) 链接或 `.webloc` 拖到设置侧栏，新建草稿。也可从菜单栏选择「添加当前应用…」。补录按键并保存后才会生效。
- **多场景、生效范围与免打扰**：
  - 支持最多 32 个独立场景（如「日常」「开发」「演示」），可在引导菜单根层按 `Tab` 或在菜单栏即时切换。
  - 直达快捷键可按前台应用设置「全局」「仅在指定应用」或「排除指定应用」，支持保存前实时预演与菜单栏「直达键状态」逐项诊断。
  - 全局免打扰名单：指定应用处于前台时自动暂停快捷键，切出后自动恢复，与手动暂停互不干扰。
- **按住预览、多窗口轮换与工作区**：
  - **按住预览（Quick Peek）**：按住应用直达键超过 140ms 临时切出目标应用，松手自动返回原先前台窗口。
  - **智能切换与窗口轮换**　应用已隐藏时，Keyfurl 会先取消隐藏，保留其他窗口的最小化状态。当前桌面仍没有可见的普通窗口时，Keyfurl 会像点击 Dock 图标一样请求应用重新打开窗口，具体恢复行为由应用决定。应用在前台且窗口可见时，再次触发会隐藏应用。开启「同应用多窗口轮换」后，可在当前桌面的多个普通窗口间循环切换。
  - **工作区（Workspaces）**：一键按序打开最多 12 个应用、网页、文件或文件夹，支持从已有动作批量检索添加，或一次拖入多个目标。
- **网站、浏览器分流与动态查询**：
  - 支持指定 Safari、Chrome、Arc、Brave、Edge、Firefox、Orion 打开特定网址；Chrome / Brave / Edge 支持选取已校验的本机 Profile 与请求隐私窗口。
  - 支持 `{input}`（无焦点悬浮输入）、`{clipboard}`（纯文本剪贴板）与 `{selection}`（当前选区）动态模板。可同时用在网址路径和查询参数值中，例如网址填 `https://github.com/org/repo/issues/{input}`，动态参数填 `q={selection}`。每次触发只读取所需来源各一次。
- **原生双语、深浅主题与自定义图标**：
  - 内置简体中文 / English 即时切换与跟随系统 / 浅色 / 深色外观模式。
  - 支持从本机图片自由裁剪 128×128 PNG 缩略图，自动图标网站按需缓存 HTTPS `/favicon.ico`。

<p align="center">
  <img src="docs/assets/settings-zh-en.png" alt="Keyfurl 简体中文浅色与 English 深色设置界面对比" width="100%">
</p>

---

## 隐私与安全边界

Keyfurl 坚持最小权限原则与透明边界：

- **禁止任意命令执行**：不提供 Shell、脚本、终端调用、AppleScript 或自定义 URL Scheme 执行入口；启动应用、文件或文件夹前均解析符号链接并复核真实类型，拒绝可执行脚本与伪装目标。
- **绝不静默监听或外传**：不接入任何统计分析或联网遥测；单键拦截仅在浮窗展开且辅助功能已授权时临时激活，不记录、不持久化按键历史；剪贴板与选区内容仅在显式触发对应动态查询时读取一次，绝不落盘。
- **数据本机优先与原子备份**　配置以 UTF-8 JSON 格式原子写入 `~/Library/Application Support/Keyfurl/config.json`（当前格式 `schemaVersion: 6`）。v1–v5 自动升级前会先在同目录保留原件备份（`config-v<源版本>-<UUID>.bak`），备份逐字节核对后原子替换并保留修改时间。v1–v5 的分组必须有菜单单键，旧版不能声明分组直达键、分组作用域或路径占位符。升级失败、读取无法核实或版本过新时保持只读。
- **固定网站主机**　路径段和查询参数值单独做 UTF-8 百分号编码，动态内容中的 `/` 不会创建新路径段。如果动态内容与固定文字拼成完整的 `.` 或 `..` 路径段（包括 `%2e.` 等编码形式），Keyfurl 会提示错误并停止打开网址，防止浏览器折叠路径。协议、主机和端口固定，不允许用户信息。片段（`#` 之后）和已编码花括号保持静态。旧版网站和工作区网址路径中的普通字面量（如 `/{literal}`）升级时转义为 `/%7Bliteral%7D`。替换后的网址最长 16 KiB。工作区只接收静态网址。

---

## 安装与首次打开

### 1. 下载发行版（推荐）

前往 GitHub [Releases](../../releases) 页面下载最新版本的通用架构包（同时支持 **Apple Silicon** 与 **Intel** Mac，要求 **macOS 14.0 Sonoma 或更高版本**）：

- `Keyfurl-<version>-universal.dmg`：打开镜像后将 `Keyfurl.app` 拖入 `Applications` 文件夹。
- `Keyfurl-<version>-universal.zip`：解压后将 `Keyfurl.app` 移入 `/Applications`。

安装后，点按菜单栏中的 **检查更新…**，也可以从 **通用设置 → 关于 Keyfurl** 检查。Keyfurl 仅在你发起检查时访问 GitHub Releases，在本机比较当前版本与最新公开正式版。发现新版后，点按 **前往 GitHub 下载** 查看发布说明并选择安装包。检查不会上传配置、自动下载或安装。

> [!NOTE]
> **关于开源版代码签名（Ad-hoc 签名 / 未公证）**
>
> 本仓库自动发布的预编译包使用开源 ad-hoc 签名，尚未经 Apple Developer ID 公证。macOS Gatekeeper 首次打开下载的应用时可能提示「无法验证开发者」或「已损坏，无法打开」。
>
> 请先将 `Keyfurl.app` 移至 `/Applications`，然后在终端执行以下命令清除下载隔离属性后再打开：
>
> ```sh
> xattr -cr /Applications/Keyfurl.app
> open /Applications/Keyfurl.app
> ```
>
> 或者打开「系统设置 → 隐私与安全」，在底部安全性区域点击「仍要打开」放行。

### 2. 首次启动与辅助功能权限

首次启动会载入一套可直接体验的默认示例，并展示权限引导页：

| 操作 | 默认示例 |
| --- | --- |
| 展开引导菜单 | `⌥ Space` |
| 切换 Safari | `⌥ Space` → `A` → `S` |
| 打开 GitHub | `⌥ Space` → `W` → `G` |
| 打开下载目录 | `⌥ Space` → `D` |
| 切换计算器 | `⌃ ⌥ C` |
| 切换提醒事项 | `⌃ ⌥ R` |

未授予辅助功能权限时，全局直达快捷键和鼠标点击引导菜单仍可正常工作；授权后解锁单键键盘导航、菜单搜索、多窗口轮换、双击修饰键与 `{selection}` 选区读取。

<details>
<summary>系统开关已开启，但仍无法用键盘导航？</summary>

移动应用位置或更换版本签名后，macOS 可能仍保留旧副本的权限记录：

1. 打开 Keyfurl「通用设置」，点击「在访达中显示当前应用」确认当前运行副本路径。
2. 打开「系统设置 → 隐私与安全 → 辅助功能」（macOS 27 为「设备控制和数据访问」）。
3. 选中旧的 Keyfurl 条目并点减号 `-` 移除，再点加号 `+` 重新添加当前 `/Applications/Keyfurl.app` 并开启开关。
4. 返回 Keyfurl 看到「辅助功能已授权」即可正常使用单键导航。

若浮窗提示「安全输入已开启」，请先离开密码输入框或其他安全输入环境再展开菜单。

</details>

---

## 常用交互速查

- **使用 macOS 常用组合键**　例如想用 `⇧⌘3` 打开应用，先在「系统设置 → 键盘 → 键盘快捷键 → 截屏」中关闭对应快捷键，再回到 Keyfurl 录制。录制框下方会提醒原有用途，可直接点「保存」。系统仍在使用的组合键无法新增绑定。切出「系统设置」时，Keyfurl 会重新检查占用，暂停系统接管的快捷键，并尝试恢复系统已释放的快捷键。
- **菜单导航**：展开引导菜单后按对应单键直达或进入分组，也可用 `↑` `↓` 移动、`↩` 确认、`→` 进入分组、`←` / `⌫` 返回上一级、`Esc` 或点击外部收起。
- **菜单搜索**：在引导菜单任意层级按 `/` 或点放大镜，输入空格分隔的关键词（如 `网站 gh`）按动作名称与分组路径检索。
- **拖入新建**　将单项目标拖到分组行、「引导键菜单」或「直达快捷键」区域，分别创建组内、根层或直达草稿。浏览器链接优先使用标题，缺少标题时用主机名。`.webloc` 限普通文件且不超过 64 KiB，只提取顶层 `URL` 的 HTTP(S) 网址，不作为文件打开。拖入多项请使用工作区，Keyfurl 会按顺序追加有效目标，汇总无效、重复和超限项。
- **分组绑定**　在「触发方式」中可分别录制或清除菜单单键和直达快捷键，保存时至少保留一个。普通菜单动作仍须绑定单键。没有单键的分组仍显示在菜单中，搜索和「按键查找」路径以「点选」标出这一步。可点击该行，或用 `↑` `↓` 选中后按 `↩` 或 `→` 进入。
- **分组直达**　只有分组及其祖先均已启用且符合当前作用域和免打扰设置时，直达快捷键才生效。共享面板选中分组后原地展开，可沿完整路径返回上层或按 `/` 搜索。
- **复制分组和场景**　复制分组时，需为副本的顶层分组重新绑定。复制的子分组若有单键，就只保留单键。若仅有直达快捷键，则保留该快捷键及其作用域。复制整个场景时，所有分组都按这条规则保留绑定。
- **拖拽整理**：在设置侧栏中可跨层拖拽菜单项或整个分组，或使用「按键查找」录制单键/组合键精确定位冲突项；修改已有菜单项遇到同级键冲突时支持一键互换按键。
- **自定义图标**：在动作检查器的「图标」行点击「选择图片…」，支持本地 PNG/JPEG/HEIC/WebP/GIF/TIFF 交互式方形裁剪。
- **安全导入**：导入配置前通过导入预览逐项核对引导键、双击修饰键、免打扰名单、场景以及接收剪贴板/选区的主机，确认后才整体替换。

---

## 从源码构建与验证

要求 macOS 14+ 及 Swift 5.9+ 工具链（Xcode 或独立 Command Line Tools 均可，无需第三方依赖）。

若独立 Command Line Tools 报错找不到 `SwiftUIMacros`，且已安装 macOS 26.5 SDK，可先在当前终端执行 `export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`，再运行下列构建和验证命令。

### 日常本地构建

```sh
git clone https://github.com/nightmaplez/Keyfurl.git
cd Keyfurl

# 构建当前架构 Release 应用包（dist/Keyfurl.app）
make app
open dist/Keyfurl.app
```

> 长期在同一台 Mac 上调试时，建议在钥匙串创建本地签名身份并固定应用路径，通过 `make app SIGN_IDENTITY="YourSigningIdentity"` 保持签名稳定，避免每次重编译反复授予辅助功能权限。

### 运行测试与包校验

```sh
# 运行 KeyfurlCore 单元测试（仅有 Command Line Tools 时会自动缓存官方 swift-corelibs-xctest）
make test

# 离线冒烟验证（使用隔离临时配置，不触发真实应用或网址）
bash Scripts/Smoke.sh offline

# 校验应用包结构、plist、签名、测试框架隔离及全部图标资源
make verify
```

### 构建通用架构（Universal Binary）发行包

```sh
# 分别编译 arm64 与 x86_64 后合并为 Universal Binary，并生成 .zip、.dmg 与 SHA256SUMS.txt
bash Scripts/release.sh
```

输出文件位于 `release/` 目录（默认 ad-hoc 签名；也可通过 `SIGN_IDENTITY="Developer ID Application: ..."` 传入正式签名身份）。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。版本变更记录请见 [CHANGELOG.md](CHANGELOG.md)。
