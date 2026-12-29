<div align="center">

# SideStoreCN

**为 LiveContainer 内置 SideStore 提供简体中文界面翻译**

[![iOS](https://img.shields.io/badge/iOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://github.com/phyasiko/SideStoreCN)
[![Arch](https://img.shields.io/badge/Arch-arm64-2f81f7?style=flat-square)](https://github.com/phyasiko/SideStoreCN)
[![Version](https://img.shields.io/badge/version-1.2.7-2ea44f?style=flat-square)](https://github.com/phyasiko/SideStoreCN/releases)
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
| **设置页字体微调** | 只保留两处轻量调整：设置顶层列表行（`SettingsViewController` 内原 `boldSystem 17pt`）改为同字号 `UIFontWeightMedium`；致谢区右侧三个名称（SideStore 团队 / Fabian (thdev) / Chris (LitRitt)，原 `semibold 17pt`）改为同字号常规体。账户区字段名（名称 / 电子邮箱 / 类型）与致谢区左侧四个角色标签（开发者 / 界面设计器 / 资源设计器 / 许可证）保持原字体不动（v1.2.4–v1.2.6 的相关改写与诊断机制已在 v1.2.7 全部移除）。字体是否已生效按 `fontName` 判断（`UIFont -isEqual:` 会把同字号 Regular / Medium / Semibold 判为相等，v1.2.3 的致谢改写因此静默失效）。 |
| **SwiftUI 子页字重对齐** | 只重绑定 `SideStoreApp.framework` 导入的 SwiftUI 字体工厂符号（`Font.system` 两个重载与 `Font.headline`），把 15–18pt 的 semibold/bold 映射为 medium、`headline` 映射为 17pt medium，使二级及更深层 SwiftUI 设置页与顶层列表字重一致。仅在构建视图字体时执行，不介入 CoreText 排版或逐帧绘制，无热路径开销。 |
| **去除版本水印** | LiveContainer 注入到内置 SideStore 的 `LC …, SS … / iOS …, 机型` 版本信息标签，其文本会被替换为单个换行符（空白行）：不隐藏 label、不隐藏 `PassthroughWindow`、不改窗口层级，因此在 SideStore 启动布局期间不会扰动 iOS 26 导航栏与浮动标签栏位置，视觉上水印完全消失。 |
| **轻量高效** | 查表按最大键长截断并对已汉化 CJK 文案直接跳过哈希，主 Bundle 与 dyld 镜像按需缓存，`CFBundle` 侧使用 C 缓冲；UIKit 字体规范化先判 17pt 粗体或致谢三名称，其余标签一次数值/字符串判断即返回，只有 17pt 粗体行才沿响应链定位 `SettingsViewController`；不 hook `setFont:`、`viewDidAppear:`，不做定时/全窗口补扫，不写诊断文件；SwiftUI 重绑定只在镜像加载时执行一次，字体包装仅做数值比较，不挂载 CoreText/渲染层热路径。 |
| **可诊断、可热更新** | 运行状态写入 `status.json`；放置外部 `zh-Hans.json` 即可增改词条，无需重新编译。 |

## 安装

1. 从 [Releases](https://github.com/phyasiko/SideStoreCN/releases/latest) 下载固定文件名 **`SideStoreCN.dylib`**。
2. 放入 LiveContainer 容器内路径（必须是 `UIAddOns`，不要放在 `Tweaks` 根目录）：

   ```
   Documents/Tweaks/UIAddOns/SideStoreCN.dylib
   ```

3. 打开 LiveContainer →「设置 → 插件（Add-ons）」，确认「启用插件」已开启。
4. 完全退出并重新打开 LiveContainer（让宿主进程加载该模块，并在 `Library/preloadLibraries.txt` 排入预加载项），再进入内置 SideStore 即可生效。
5. 若安装后首次进入内置 SideStore 尚未生效，退回桌面再次打开 SideStore 即可（首次加载会写入预加载队列，下一次启动注入）。

> 原理：二合一包内置 SideStore 的 `Frameworks/SideStoreApp.framework/LCAppInfo.plist` 固定写入 `dontInjectTweakLoader=true`，`TweakLoader` 遇到该标志会直接跳过全部模块，因此放在 `Tweaks/` 根目录或 `Tweaks/global/` 对内置 SideStore 均无效。本模块放在 `UIAddOns` 后先由 LiveContainer 宿主进程加载，再将自身绝对路径写入 `Library/preloadLibraries.txt`；LiveContainer 以经典模式重启进入内置 SideStore 时，`main.c` 会在 `LCBootstrap` 之前 `dlopen` 该路径，从而绕过 `TweakLoader` 的限制。

## 使用与排查

<details>
<summary>状态文件、热更新与日志</summary>

- **运行状态**：`<LC_HOME_PATH>/Documents/SideStoreCN/status.json`（`schemaVersion=2`），包含 `buildTag`（编译进 dylib 的版本号，用于确认手机上运行的是哪一次构建）、`status`、`language`、`source`（`embedded` / `external`）、`translationCount`、`maxKeyLength`、`externalJSONFound`、`preloadedBeforeLC`（是否以预加载方式进入本次进程）、`classicLaunchHookInstalled`（经典模式启动钩子是否安装）、`sideStoreContext`、`sideStoreProcess`（当前进程是否已识别为 SideStore）、`swiftUITextBridgeVersion`（SwiftUI 文本桥接版本）、`swiftUITextBridgeHit` 与 `swiftUITextBridgeFirstKey`（文本桥接是否命中及首个命中键）、`swiftUIFontBridgeVersion` 与 `swiftUIFontBridgeHit`（SwiftUI 字重桥接版本及是否实际改写）、`versionOverlaySuppressed`（版本水印是否已被替换为空白行）、`checkedAt`；进入内置 SideStore 后会自动刷新一次，水印首次被替换或 SwiftUI 桥接首次命中时各刷新一次。
  - `status.json` 不存在：模块未进入任何进程，检查是否放在 `Documents/Tweaks/UIAddOns/`、插件开关是否开启。
  - 存在但 `sideStoreProcess=false`：模块只加载进了 LiveContainer 宿主进程，进入 SideStore 时预加载未触发，检查 `preloadedBeforeLC`。
- **热更新词库**：将 `Resources/zh-Hans.json` 复制到 `<LC_HOME_PATH>/Documents/SideStoreCN/zh-Hans.json`，修改后重启 SideStore 生效。外部文件逐条校验（仅接受非空字符串，最大 8 MB），无效时自动回退内嵌词库。
- **临时停用**：在外部 JSON 中设置 `"enabled": false`。
- **日志**：Console 中以 `[SideStoreCN]` 为前缀输出。

</details>

## 构建与发布

推送到 `main`（默认触发 `build-macos-15-intel.yml`）或在 Actions 中手动触发任一工作流后，GitHub Actions 自动执行 `scripts/build.sh`，产出 `arm64` / `iOS 15+` / ad-hoc 签名的 `SideStoreCN.dylib`，词库内嵌于 `__TEXT,__scn_json` 段。

- **CI 校验**：`scripts/check.py` 静态不变量检查（版本号与 README 一致、词库一致性、Swift 包装与重绑定符号对应、C ABI 声明、工作流校验项），随后校验架构、签名、`SHA256SUMS.txt`、导出符号（`SCNTranslateSwiftUIText` / `SCNNotifySwiftUIFontBridge` / `SCNSwiftFontSystem`）与内嵌词典解析（2,045 条）。
- **Release 规则**：标签 `build-15intel-<run_number>`（`build-macos-15-intel.yml`）或 `build-26intel-<run_number>`（`build-macos-26-intel.yml`），标题 `SideStoreCN v<VERSION> (Build <run_number> · <runner>)`；附件名固定为 `SideStoreCN.dylib` 与 `SHA256SUMS.txt`。
- **Runner 策略**：按 Mac 拆分为两个独立工作流，文件名即对应 runner 标签，切换时只需在 Actions 中触发对应文件，无需修改文件：
  - `build-macos-15-intel.yml`：`macos-15-intel`，随 `main` 推送自动触发，也可手动触发；
  - `build-macos-26-intel.yml`：`macos-26-intel`，仅手动触发。
  - 两者各自独立排队、独立并发组、独立发布，互不阻塞，也不会出现并行抢占时的滞留 `queued` 作业。

本地编译（macOS + Xcode）：

```bash
bash scripts/build.sh
```

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `Sources/SideStoreCN.mm` | 注入、词典加载与校验、状态诊断、多层翻译钩子 |
| `Sources/SwiftUITextBridge.swift` | SwiftUI `Text` / `LocalizedStringKey` 初始化器与字体工厂替换（保持 Swift 原生 ABI，低成本映射字重） |
| `Sources/SwiftUIImports.m` | 仅对 `SideStoreApp.framework` 重绑定 SwiftUI 文本与字体导入，回退保持原生行为 |
| `Sources/SCNSwiftUIBridge.h` | Swift 与 Objective-C++ 之间的 C ABI 声明 |
| `Resources/zh-Hans.json` | 完整词库（2,045 条） |
| `Resources/zh-Hans.min.json` | 压缩词库，链接期内嵌至 `__TEXT,__scn_json` |
| `scripts/build.sh` | 编译、内嵌、签名与段校验 |
| `.github/workflows/build-macos-15-intel.yml` | `macos-15-intel` 工作流（推送自动触发 + 手动触发）：编译、校验、Artifact 与版本化 Release |
| `.github/workflows/build-macos-26-intel.yml` | `macos-26-intel` 工作流（仅手动触发）：编译、校验、Artifact 与版本化 Release |
| `scripts/check.py` | 跨平台静态自检（无需 Xcode），CI 在编译前执行 |
| `AGENTS.md` | 面向接续 AI / 维护者的项目上下文、规范与交接提示词 |
| `third_party/litehook` | MIT 许可的符号重绑定库（隐藏符号，避免与 LiveContainer 冲突） |
| `VERSION` | 发布版本号（`1.2.7`） |

## 已知限制

- 词条按整串精确匹配；运行期拼接且结果不在词库中的文案不会被翻译。
- SwiftUI 字符串插值（`Text("... \(value)")`）使用独立的 `LocalizedStringKey` 插值初始化器，当前未重绑定，可能仍显示英文。
- 字体调整（仅两处）：UIKit 部分只把设置顶层列表行（`SettingsViewController` 内原 `boldSystem 17pt`）改为同字号 Medium、把致谢区右侧三个名称（SideStore 团队 / Fabian (thdev) / Chris (LitRitt)）改为同字号 Regular；账户区字段名与致谢区左侧四个角色标签不再改写。SwiftUI 部分仅把通过 `Font.system` 请求的 15–18pt semibold/bold 映射为 medium，并将 `Font.headline` 映射为 17pt medium；其他字号、其他文本样式（如 `title2`、`largeTitle`、`caption`）与 SideStore 其他页面保持原样。
- 产物为 ad-hoc 签名，真机需依赖 LiveContainer 的签名流程；效果以 `status.json` 与控制台日志为准。
- 仅对以 `SideStore` 命名的 SideStore 进程生效；独立安装的 SideStore（非 LiveContainer 内置）需通过签名注入使用。

---

<sub>词库源自 `seomin0610/SideStore` 提交 `a8bfc494`（未合入上游）；工程实现参考 `sanyecaot/LauraTV` 与 `dompling/LC-SS-widget-export`；符号重绑定使用 MIT 许可的 `litehook`。</sub>
