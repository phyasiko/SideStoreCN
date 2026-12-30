<div align="center">

# SideStoreCN

**为 LiveContainer「二合一」内置 SideStore 提供简体中文翻译与设置界面字体优化**

[![iOS](https://img.shields.io/badge/iOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://github.com/phyasiko/SideStoreCN)
[![Arch](https://img.shields.io/badge/Arch-arm64-2f81f7?style=flat-square)](https://github.com/phyasiko/SideStoreCN)
[![Version](https://img.shields.io/badge/version-1.3.5-2ea44f?style=flat-square)](https://github.com/phyasiko/SideStoreCN/releases)
[![Entries](https://img.shields.io/badge/%E8%AF%8D%E5%BA%93-2%2C045%20%E6%9D%A1-8957e5?style=flat-square)](https://github.com/phyasiko/SideStoreCN)
[![License](https://img.shields.io/badge/license-MIT-2ea44f?style=flat-square)](LICENSE)

</div>

SideStore 界面完整简体中文化；字体处理只作用于设置界面，列表行、致谢右侧名称与设置内 SwiftUI 子页统一为 Medium。内置词库，放入即用。

## 特性

| 特性 | 说明 |
| --- | --- |
| **完整词库** | 内置 2,045 条译文，整串精确匹配；支持外部 `zh-Hans.json` 热更新（逐条校验，最大 8 MB，`"enabled": false` 可停用）。 |
| **多层覆盖** | 覆盖 `NSBundle`、`CFBundleCopyLocalizedString`、Storyboard 与 UIKit 文本控件，以及 SwiftUI `Text` / `LocalizedStringKey` 构造入口。 |
| **设置字体** | 仅设置界面为 Medium：列表行与致谢右侧三个名称（SideStore 团队、Fabian、Chris）为 17pt Medium；设置内 SwiftUI 二级、三级子页的 15–18pt semibold/bold 与 `.headline` 为 Medium。其余页面保持系统原生字体。 |
| **不碰布局** | 不修改窗口层级、视图结构与 LiveContainer 版本水印，不增删任何视图。 |
| **首次进入可用** | 预加载项在每次启动、`main.c` 消费 `preloadLibraries.txt` 后自动续写，内置 SideStore 首次进入即被注入。 |
| **轻量** | 构造器零同步 I/O、零 JSON 解析；热路径仅一次 volatile 读取并提前拒绝已译中文；每个控制器只遍历一次视图树；SwiftUI 字体门控带 50 ms 缓存；`status.json` 由后台串行队列去抖写入。 |

## 安装

1. 从 [Releases](https://github.com/phyasiko/SideStoreCN/releases/latest) 下载 **`SideStoreCN.dylib`**。
2. 放入 LiveContainer 容器内 `Documents/Tweaks/UIAddOns/SideStoreCN.dylib`（不要放在 `Tweaks` 根目录）。
3. 在 LiveContainer「设置 → 插件（Add-ons）」确认插件总开关已开启。
4. 完全退出并重新打开 LiveContainer 一次，让宿主加载模块并写入预加载队列；之后进入内置 SideStore 即可直接生效。

> 内置 SideStore 固定 `dontInjectTweakLoader=true`，`TweakLoader` 会跳过本模块，因此需经宿主 `UIAddOns` 加载并用 `preloadLibraries.txt` 预加载绕过。

## 状态与排查

- 状态文件：`<LC_HOME_PATH>/Documents/SideStoreCN/status.json`（`schemaVersion=5`），含 `buildTag`、`status`、`source`、`translationCount`、`preloadedBeforeLC`、`classicLaunchHookInstalled`、`sideStoreContext`、`sideStoreProcess`、`swiftUITextBridgeHit`、`swiftUIFontBridgeHit`、`checkedAt`。
- 日志：Console 过滤 `[SideStoreCN]`，启动日志含 `build=1.3.5`。
- `sideStoreProcess=false` 且 `checkedAt` 不更新：模块未注入 SideStore 进程，请检查路径与插件开关，并确认已重开过 LiveContainer。

## 构建

`build-macos-26-intel.yml`（优先 runner）在推送 `main` 时自动运行，`build-macos-15-intel.yml` 仅手动触发。流程先执行 `python3 scripts/check.py` 静态检查，再由 `scripts/build.sh` 编译 `arm64` / `iOS 15+` / ad-hoc 签名的 `SideStoreCN.dylib`，校验导出符号与内嵌词库，发布 Release（标签 `build-15intel-<run_number>` / `build-26intel-<run_number>`，标题仅为版本号 `v<版本>` 并显式标记为 latest，runner / build 号 / commit 写在说明首行，附件为 `SideStoreCN.dylib` 与 `SHA256SUMS.txt`）。

Release 标题只显示版本号（如 `v1.3.5`），不附带 runner 与 build 号；点进 Release 后，说明首行给出 `版本 v<版本> · runner <runner> · build #<run_number> · commit <sha>` 与完整说明。同一版本、同一 runner 的重复构建只保留最新一次，且只有最新版本带 `Latest` 标记。

## 目录

| 路径 | 说明 |
| --- | --- |
| `Sources/SideStoreCN.mm` | 注入、预加载、词典、状态、翻译钩子与设置字体处理 |
| `Sources/SwiftUITextBridge.swift` | SwiftUI 文本与字重包装 |
| `Sources/SwiftUIImports.m` | 仅对 `SideStoreApp.framework` 重绑定 SwiftUI 文本导入与字体工厂 |
| `Sources/SCNSwiftUIBridge.h` | Swift 与 Objective-C++ 的 C ABI |
| `Resources/zh-Hans.json` / `zh-Hans.min.json` | 完整词库 / 构建期内嵌词库 |
| `scripts/build.sh`、`scripts/check.py`、`scripts/verify_dylib.py` | 编译、内嵌、签名；静态不变量检查；产物校验（`__scn_json` 段与导出符号） |
| `.github/workflows/` | 按 runner 拆分的两份工作流 |

## 已知限制

- 仅精确匹配词条；运行期拼接与模板插值（如 `Text("... \(value)")`）不在覆盖范围。
- 仅作用于 SideStore 进程；独立安装的 SideStore 需另行注入。
- 产物为 ad-hoc 签名，真机签名由 LiveContainer 流程完成。
