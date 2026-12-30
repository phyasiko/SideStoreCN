# AGENTS.md — SideStoreCN 交接说明

> 最后更新：v1.3.1（2026-12-30）。修改代码后同步此文件与 `VERSION`。

## 1. 项目是什么

LiveContainer「二合一」内置 SideStore 的简体中文翻译 dylib（`phyasiko/SideStoreCN`，产物 `SideStoreCN.dylib`）。**只做翻译**：不修改字体/字重，不处理版本水印，不增删窗口或视图。

## 2. 目录

- `Sources/SideStoreCN.mm`：注入、预加载、词典、状态、UIKit / CoreFoundation 翻译钩子。
- `Sources/SwiftUITextBridge.swift`：SwiftUI `Text` / `LocalizedStringKey` 文本包装；`Sources/SwiftUIImports.m` 仅对 `SideStoreApp.framework` 重绑定 3 个文本导入；`Sources/SCNSwiftUIBridge.h` 为其 C ABI。
- `Resources/zh-Hans.json` / `zh-Hans.min.json`：2,045 条词库，构建期内嵌 `__TEXT,__scn_json`。
- `scripts/build.sh`、`scripts/check.py`、`.github/workflows/build-macos-{15,26}-intel.yml`、`VERSION`、`README.md`。
- 参考源码在本工作区上层：`ref/LiveContainer*`、`ref/ss_src/SideStore-develop`、`ref/LauraTV`（原始 SideStoreTranslator 模块）。

## 3. 加载与注入（关键）

- 内置 SideStore 的 `LCAppInfo.plist` 固定 `dontInjectTweakLoader=true`，`TweakLoader` 会跳过；模块放在 `Documents/Tweaks/UIAddOns/`，由宿主 LiveContainer 加载后写 `<HOME>/Library/preloadLibraries.txt`。
- LiveContainer `main.c` 在 `LiveContainerMain` 之前逐行 `dlopen` 该文件并 `remove`。`SCNWritePreloadEntry` 去重写入；`SCNSchedulePreloadRearm` 先跳主队列，再切后台 `com.sidestorecn.preload` 队列写回（等 `main.c` 删完文件、且不阻塞启动）；`SCNHookClassicLaunch` 重启前同步兜底。`SCNLaunchHomePath` 必须在构造器最开头捕获 HOME。
- 仅在内置 SideStore 上下文写预加载项；安装/替换 dylib 后需重开 LiveContainer 宿主一次。

## 4. 翻译

- 入口：`NSBundle -localizedStringForKey:value:table:`、`__DATA,__interpose` 的 `CFBundleCopyLocalizedString`、UILabel/UIButton/导航与标签标题/UIAlert/输入框与搜索栏占位符/分段控件/视图树、SwiftUI 文本导入重绑定。
- 热路径约束：`SCNMaybeTranslate` 空串/未激活直接返回；`SCNTranslate` 先按最大键长与首字符白名单跳过已译 CJK；`SCNIsSideStoreProcess` 先读 `SCNGuestActive`，慢路径 `SCNCheckGuestActiveSlow` 仅在 mainBundle 指针或 dyld 镜像数变化时重算；`SCNHookViewWillAppear` 用 associated object 保证每个控制器只扫一次视图树；禁止 hook `setFont:`、`viewDidAppear:`、`didMoveToWindow`，禁止定时补扫全窗口，禁止写 `diag.json`。
- 状态写盘只经 `SCNScheduleStatusRefresh`（`com.sidestorecn.status` 串行队列 + 原子 pending 去抖，词库未初始化前直接跳过）；禁止在构造器热路径同步写盘或派发全局队列；构造器不得同步调用 `SCNInitializeDictionary` 或任何文件读写。
- SwiftUI 文本桥：`SwiftUITextBridge.swift` 的 `scnTranslated` 先用 `source.utf8.first` 过滤（仅 `<0x80` 或 `0xE2` 才桥接 ObjC）；`SwiftUIImports.m` 仅重绑定 `Text` / `LocalizedStringKey` 三个导入符号，不重绑定任何字体工厂。

## 5. 状态与验证

- `status.json`（`schemaVersion=4`）：`buildTag`（=VERSION）、`preloadedBeforeLC`、`classicLaunchHookInstalled`、`sideStoreContext`、`sideStoreProcess`、`swiftUITextBridgeHit`、`checkedAt` 等。Console 过滤 `[SideStoreCN]`，启动日志带 `build=1.3.1`。
- 本机无 clang/Xcode：推送前运行 `python3 scripts/check.py`（CI 同一脚本），并人工检查括号平衡与 `switch` case 冒号。
- 推送/编译只在用户明确要求时执行；`build-macos-26-intel.yml` 为手动触发，`build-macos-15-intel.yml` 推送自动触发；Release 标签 `build-15intel-<n>` / `build-26intel-<n>`。
- PAT 存于项目资产 `WBDMTKotYuJl`，下载到临时目录校验 `gh api user`（login=phyasiko、id=67096561），凭据仅在命令内使用、用后删除；`git push` 被代理阻断，使用 Git Data API（blobs→tree→commit→PATCH refs/heads/main）。

## 6. 历史教训（不要重犯）

- v1.2.1 全局替换苹方字体：观感变小，已回退；v1.2.2–v1.3.0 的 UIKit 致谢/设置行字重改写与 1.2.3 SwiftUI 字体工厂重绑定（全局 `.headline`/15–18pt semibold→medium）均在 v1.3.1 **全部移除**。原始 `SideStoreTranslator.dylib` 没有任何字体处理，系统原字体观感最好；**禁止再加入任何字体/字重修改代码**。
- 版本水印：隐藏标签、隐藏窗口、空格替换、`alpha=0` 都试过，均不能解决 iOS 26 的底部标签栏下坠，强行隐藏反而可能影响导航栏；v1.3.1 起**完全不处理水印**（不识别、不隐藏、不改 alpha）。
- v1.2.4–v1.2.6 的账户/致谢左四字重重排、weight trait、候选白名单、富文本覆写、`setFont:`/`viewDidAppear`/`didMoveToWindow` 钩子、全窗口补扫与 `diag.json` 全部删除，不得回加。
- v1.2.5 曾因 case 标签多一个冒号导致构建失败；`check.py` 已固化 case 冒号检查。
- 用户反馈「没变化」时先确认手机实际运行的构建（`buildTag`），再看 `status.json` 关键布尔，最后才改代码。
