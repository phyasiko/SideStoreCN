<div align="center">

# SideStoreCN

**为 LiveContainer 内置 SideStore 提供简体中文界面翻译**

[![iOS](https://img.shields.io/badge/iOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://github.com/phyasiko/SideStoreCN)
[![Arch](https://img.shields.io/badge/Arch-arm64-2f81f7?style=flat-square)](https://github.com/phyasiko/SideStoreCN)
[![Version](https://img.shields.io/badge/version-1.2.1-2ea44f?style=flat-square)](https://github.com/phyasiko/SideStoreCN/releases)
[![Entries](https://img.shields.io/badge/%E8%AF%8D%E5%BA%93-2%2C045%20%E6%9D%A1-8957e5?style=flat-square)](https://github.com/phyasiko/SideStoreCN)
[![LiveContainer](https://img.shields.io/badge/LiveContainer-3.8.18%2B-1f883d?style=flat-square)](https://github.com/phyasiko/SideStoreCN)

</div>

一个 `.dylib` 模块，将 LiveContainer + SideStore「二合一」版中的 SideStore 界面完整翻译为简体中文。内置完整词库，放入即用。

## 核心优势

| 优势 | 说明 |
| --- | --- |
| **完整词库** | 内置 2,045 条译文，与原版模块内嵌词典逐条一致，覆盖 SideStore 全部界面文案。 |
| **多层覆盖** | `NSBundle` 与 `CFBundleCopyLocalizedString` 双层本地化钩子，叠加 UILabel / UIButton / UIAlertController / 输入框与搜索栏占位符 / 富文本 / 分段控件 / Storyboard 等 UIKit 钩子；并对内置 `SideStoreApp.framework` 做 SwiftUI 导入重绑定（`Text`、`LocalizedStringKey`），覆盖设置二级等 SwiftUI 页面。 |
| **适配二合一加载链** | 通过 `UIAddOns` 宿主加载 + `Library/preloadLibraries.txt` 预加载注入内置 SideStore 进程，绕过内置包 `LCAppInfo.plist` 中 `dontInjectTweakLoader=true` 造成的 `TweakLoader` 跳过；兼容 `LC_HOME_PATH` 容器路径。 |
| **作用域精准** | 仅翻译 SideStore 相关 Bundle，不改写 LiveContainer 自身界面；继承方法先 `class_addMethod` 建立子类覆写，不修改基类 Method。 |
| **中文字体统一** | 所有含中文字符的 UIKit 文本统一使用苹果官方简体中文字体 **苹方-简 常规体（`PingFangSC-Regular`）**，保留原字号；解决设置页加粗行与致谢行分别落到 PingFang Semibold / Regular 造成的“两种字体”观感。纯英文/数字标签保持系统 SF 字体不动。 |
| **轻量高效** | 查表按最大键长截断，主 Bundle 与 dyld 镜像按需缓存，`CFBundle` 侧使用 C 缓冲，无额外运行时依赖。 |
| **可诊断、可热更新** | 运行状态写入 `status.json`；放置外部 `zh-Hans.json` 即可增改词条，无需重新编译。 |

## 安装

1. 从 [Releases](https://github.com/phyasiko/SideStoreCN/releases/latest) 下载固定文件名 **`SideStoreCN.dylib`**。
2. 放入 LiveContainer 容器内路径（必须是 `UIAddOns`，不要放在 `Tweaks` 根目录）：

   ```
   Documents/Tweaks/UIAddOns/SideStoreCN.dylib
   ```

3. 打开 LiveContainer →「设置 → 插件（Add-ons）」，确认「启用插件」已开启。
4. 完全退出并重新打开 LiveContainer（让宿主进程加载该模块，并在 `Library/preloadLibraries.txt` 排入预加载项），再进入内置 SideStore 即可生效。

> 原理：二合一包内置 SideStore 的 `Frameworks/SideStoreApp.framework/LCAppInfo.plist` 固定写入 `dontInjectTweakLoader=true`，`TweakLoader` 遇到该标志会直接跳过全部模块，因此放在 `Tweaks/` 根目录或 `Tweaks/global/` 对内置 SideStore 均无效。本模块放在 `UIAddOns` 后先由 LiveContainer 宿主进程加载，再将自身绝对路径写入 `Library/preloadLibraries.txt`；LiveContainer 以经典模式重启进入内置 SideStore 时，`main.c` 会在 `LCBootstrap` 之前 `dlopen` 该路径，从而绕过 `TweakLoader` 的限制。

## 使用与排查

<details>
<summary>状态文件、热更新与日志</summary>

- **运行状态**：`<LC_HOME_PATH>/Documents/SideStoreCN/status.json`，包含 `status`、`source`（`embedded` / `external`）、`translationCount`、`maxKeyLength`、`preloadedBeforeLC`（是否以预加载方式进入本次进程）、`classicLaunchHookInstalled`（经典模式启动钩子是否安装）、`sideStoreProcess`（当前进程是否已识别为 SideStore）、`swiftUITextBridgeVersion`（SwiftUI 桥接版本）、`swiftUITextBridgeHit` 与 `swiftUITextBridgeFirstKey`（SwiftUI 桥接是否命中及首个命中键）、`chineseFontName`（中文文本统一使用的字体名，固定为 `PingFangSC-Regular`）等字段；进入内置 SideStore 后会自动刷新一次。
  - `status.json` 不存在：模块未进入任何进程，检查是否放在 `Documents/Tweaks/UIAddOns/`、插件开关是否开启。
  - 存在但 `sideStoreProcess=false`：模块只加载进了 LiveContainer 宿主进程，进入 SideStore 时预加载未触发，检查 `preloadedBeforeLC`。
- **热更新词库**：将 `Resources/zh-Hans.json` 复制到 `<LC_HOME_PATH>/Documents/SideStoreCN/zh-Hans.json`，修改后重启 SideStore 生效。外部文件逐条校验（仅接受非空字符串，最大 8 MB），无效时自动回退内嵌词库。
- **临时停用**：在外部 JSON 中设置 `"enabled": false`。
- **日志**：Console 中以 `[SideStoreCN]` 为前缀输出。

</details>

## 构建与发布

推送到 `main` 或手动触发 `workflow_dispatch` 后，GitHub Actions 自动执行 `scripts/build.sh`，产出 `arm64` / `iOS 15+` / ad-hoc 签名的 `SideStoreCN.dylib`，词库内嵌于 `__TEXT,__scn_json` 段。

- **CI 校验**：架构、签名、`SHA256SUMS.txt` 自校验、导出符号（`SCNTranslateSwiftUIKey` / `SCNRegisterSwiftUICallback` / `SCNTranslateSwiftUIText`）、内嵌词典解析（2,045 条）。
- **Release 规则**：标签 `build-<run_number>`，标题 `SideStoreCN v<VERSION> (Build <run_number>)`；附件名固定为 `SideStoreCN.dylib` 与 `SHA256SUMS.txt`。
- **Runner 策略**：单作业运行，默认 `macos-15-intel` 交叉编译固定输出 arm64（避开 arm64 池排队）；主标签拥堵时在 Actions 手动触发 `Run workflow` 改选 `macos-26-intel`。作业结束即运行收尾，不再因并行排队产生滞留的 `queued` 运行。

本地编译（macOS + Xcode）：

```bash
bash scripts/build.sh
```

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `Sources/SideStoreCN.mm` | 注入、词典加载与校验、状态诊断、多层翻译钩子 |
| `Sources/SwiftUITextBridge.swift` | SwiftUI `Text` / `LocalizedStringKey` 初始化器替换（保持 Swift 原生 ABI） |
| `Sources/SwiftUIImports.m` | 仅对 `SideStoreApp.framework` 重绑定 SwiftUI 导入，回退保持原生行为 |
| `Sources/SCNSwiftUIBridge.h` | Swift 与 Objective-C++ 之间的 C ABI 声明 |
| `Resources/zh-Hans.json` | 完整词库（2,045 条） |
| `Resources/zh-Hans.min.json` | 压缩词库，链接期内嵌至 `__TEXT,__scn_json` |
| `scripts/build.sh` | 编译、内嵌、签名与段校验 |
| `.github/workflows/build.yml` | 云端编译、校验、Artifact 与版本化 Release |
| `third_party/litehook` | MIT 许可的符号重绑定库（隐藏符号，避免与 LiveContainer 冲突） |
| `VERSION` | 发布版本号（`1.2.1`） |

## 已知限制

- 词条按整串精确匹配；运行期拼接且结果不在词库中的文案不会被翻译。
- SwiftUI 字符串插值（`Text("... \(value)")`）使用独立的 `LocalizedStringKey` 插值初始化器，当前未重绑定，可能仍显示英文。
- 中文字体统一作用于 UIKit 文本（`UILabel` 文本、富文本、按钮标题等）；SwiftUI 页面默认正文本身即苹方-简常规体，但显式 `.font(.system(weight:))` 加粗的 SwiftUI 标题仍保留系统默认字重。
- 产物为 ad-hoc 签名，真机需依赖 LiveContainer 的签名流程；效果以 `status.json` 与控制台日志为准。
- 仅对以 `SideStore` 命名的 SideStore 进程生效；独立安装的 SideStore（非 LiveContainer 内置）需通过签名注入使用。

---

<sub>词库源自 `seomin0610/SideStore` 提交 `a8bfc494`（未合入上游）；工程实现参考 `sanyecaot/LauraTV` 与 `dompling/LC-SS-widget-export`；符号重绑定使用 MIT 许可的 `litehook`。</sub>
