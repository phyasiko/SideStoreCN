<div align="center">

# SideStoreCN

**为 LiveContainer「二合一」内置 SideStore 提供简体中文界面翻译**

[![iOS](https://img.shields.io/badge/iOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://github.com/phyasiko/SideStoreCN)
[![Arch](https://img.shields.io/badge/Arch-arm64-2f81f7?style=flat-square)](https://github.com/phyasiko/SideStoreCN)
[![Version](https://img.shields.io/badge/version-1.2.9-2ea44f?style=flat-square)](https://github.com/phyasiko/SideStoreCN/releases)
[![Entries](https://img.shields.io/badge/%E8%AF%8D%E5%BA%93-2%2C045%20%E6%9D%A1-8957e5?style=flat-square)](https://github.com/phyasiko/SideStoreCN)

</div>

一个 `.dylib` 模块，将 LiveContainer + SideStore 二合一版中的 SideStore 界面翻译为简体中文；内置完整词库，放入即用。v1.2.9 以 v1.2.3 的轻量实现为基线，精简热路径并把状态写入集中到后台串行队列。

## 功能

- **完整词库**：内置 2,045 条译文，按整串精确匹配；支持 `<LC_HOME_PATH>/Documents/SideStoreCN/zh-Hans.json` 热更新（逐条校验，最大 8 MB，`"enabled": false` 可停用）。
- **多层翻译**：`NSBundle` 与 `CFBundleCopyLocalizedString` 双层本地化钩子，叠加 `UILabel` / `UIButton` / 导航与标签标题 / 通知文本 / 输入框与搜索栏占位符 / 富文本 / 分段控件 / Storyboard 钩子，仅作用于 SideStore 相关 Bundle。
- **SwiftUI 覆盖**：对内置 `SideStoreApp.framework` 重绑定 `Text` / `LocalizedStringKey` 导入（设置二级及更深页面）与 `Font.system` / `Font.headline` 工厂（15–18pt semibold/bold 映射为 medium，`headline` 映射为 17pt medium）。
- **字体微调**：设置顶层列表行（`SettingsViewController` 内 `boldSystem 17pt`）改为 17pt Medium；致谢区右侧三个名称（SideStore 团队 / Fabian (thdev) / Chris (LitRitt)）改为同字号 Medium。账户字段与致谢左侧四个角色标签保持原样。
- **版本水印**：LiveContainer 注入的 `LC …, SS … / iOS …, 机型` 标签只做透明化（`alpha = 0`），不改文字、不改帧、不改窗口层级或 `hidden`。
- **首次进入即可用**：预加载项 `Library/preloadLibraries.txt` 会在每次启动完成 `main.c` 消费后自动续写，内置 SideStore 在首次进入时即被注入并翻译。
- **轻量**：普通标签先按 17pt 字号与首字符快速拒绝；查表按长度与首字符白名单跳过已译文本；`status.json` 写入合并到单一后台串行队列并去抖，构造器不在主线程写盘；不 hook `setFont:`、`viewDidAppear:`、渲染或排版热路径，不做定时补扫。

## 安装

1. 从 [Releases](https://github.com/phyasiko/SideStoreCN/releases/latest) 下载 **`SideStoreCN.dylib`**。
2. 放入 LiveContainer 容器内的 `Documents/Tweaks/UIAddOns/SideStoreCN.dylib`（不要放在 `Tweaks` 根目录）。
3. 在 LiveContainer「设置 → 插件（Add-ons）」确认插件总开关已开启。
4. 完全退出并重新打开 LiveContainer 一次，让宿主加载本模块并写入预加载队列；之后进入内置 SideStore 即可直接生效。

> 内置 SideStore 的 `LCAppInfo.plist` 固定 `dontInjectTweakLoader=true`，`TweakLoader` 会跳过全部模块，因此必须经 `UIAddOns` 宿主加载 + `preloadLibraries.txt` 预加载绕过。预加载项在本版会自动续写，不需要每次进入前重复排队。

## 状态与排查

- 状态文件：`<LC_HOME_PATH>/Documents/SideStoreCN/status.json`（`schemaVersion=3`），字段包括 `buildTag`（须与 `VERSION` 一致）、`status`、`source`、`translationCount`、`preloadedBeforeLC`、`classicLaunchHookInstalled`、`sideStoreContext`、`sideStoreProcess`、`swiftUITextBridgeVersion` / `swiftUITextBridgeHit`、`swiftUIFontBridgeVersion` / `swiftUIFontBridgeHit`、`versionOverlayTransparent`、`checkedAt`。
- 日志：Console 过滤 `[SideStoreCN]`（启动日志含 `build=1.2.9`）。
- `sideStoreProcess=false` 且 `checkedAt` 不更新：模块未加载进 SideStore 进程，检查路径、插件开关，并确认安装后已重开过 LiveContainer。
- `versionOverlayTransparent=true` 表示水印标签已设为透明（`alpha = 0`）。

## 构建

推送到 `main` 默认触发 `build-macos-15-intel.yml`；`build-macos-26-intel.yml` 仅手动触发。二者先运行 `python3 scripts/check.py`，再由 `scripts/build.sh` 编译 `arm64` / `iOS 15+` / ad-hoc 签名的 `SideStoreCN.dylib`，校验导出符号与内嵌词库后发布 Release（标签 `build-15intel-<run_number>` 或 `build-26intel-<run_number>`，附件 `SideStoreCN.dylib` 与 `SHA256SUMS.txt`）。

## 目录

| 路径 | 说明 |
| --- | --- |
| `Sources/SideStoreCN.mm` | 注入、预加载续写、词典加载、状态、UIKit / CoreFoundation 翻译与字体钩子 |
| `Sources/SwiftUITextBridge.swift` | SwiftUI 文本与字体工厂包装 |
| `Sources/SwiftUIImports.m` | 仅对 `SideStoreApp.framework` 重绑定 SwiftUI 导入符号 |
| `Sources/SCNSwiftUIBridge.h` | Swift 与 Objective-C++ 的 C ABI |
| `Resources/zh-Hans.json` / `zh-Hans.min.json` | 完整词库 / 构建期内嵌词库 |
| `scripts/build.sh` | 编译、内嵌、签名与段校验 |
| `scripts/check.py` | 静态不变量检查（CI 编译前运行） |
| `.github/workflows/` | 两份按 runner 拆分的工作流 |
| `AGENTS.md` | 接续维护者交接说明 |

## 已知限制

- 仅精确匹配词条；运行期拼接、模板插值（`Text("... \(value)")`）不在覆盖范围。
- 仅对 SideStore 进程生效；独立安装的 SideStore 需另行注入。
- 产物为 ad-hoc 签名，真机需依赖 LiveContainer 的签名流程。

---

词库源自 `seomin0610/SideStore` 提交 `a8bfc494`；工程实现参考 `sanyecaot/LauraTV` 与 `dompling/LC-SS-widget-export`；符号重绑定使用 MIT 许可的 `litehook`。
