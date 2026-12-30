# AGENTS.md — SideStoreCN 交接说明

> 最后更新：v1.3.5（2026-12-30）。修改代码后同步此文件与 `VERSION`。

## 1. 项目是什么

LiveContainer「二合一」内置 SideStore 的简体中文翻译 dylib（`phyasiko/SideStoreCN`，产物 `SideStoreCN.dylib`）。翻译覆盖整个 SideStore；**字体处理只作用于设置界面**（Medium），不处理版本水印，不改布局、不增删视图。

## 2. 目录

- `Sources/SideStoreCN.mm`：注入、预加载、词典、状态、UIKit / CoreFoundation 翻译钩子、设置字体处理、SwiftUI 字重门控。
- `Sources/SwiftUITextBridge.swift`：SwiftUI `Text` / `LocalizedStringKey` 文本包装与 `Font.system` / `Font.headline` 字重包装；`Sources/SwiftUIImports.m` 仅对 `SideStoreApp.framework` 重绑定 3 个文本导入与 3 个字体工厂导入；`Sources/SCNSwiftUIBridge.h` 为其 C ABI。
- `Resources/zh-Hans.json` / `zh-Hans.min.json`：2,045 条词库，构建期内嵌 `__TEXT,__scn_json`。
- `scripts/build.sh`、`scripts/check.py`、`scripts/verify_dylib.py`、`.github/workflows/build-macos-{15,26}-intel.yml`、`VERSION`、`README.md`、`LICENSE`。
- 参考源码在本工作区上层：`ref/LiveContainer*`、`ref/ss_src/SideStore-develop`、`ref/LauraTV`（原始 SideStoreTranslator 模块）。

## 3. 加载与注入（关键）

- 内置 SideStore 的 `LCAppInfo.plist` 固定 `dontInjectTweakLoader=true`，`TweakLoader` 会跳过；模块放在 `Documents/Tweaks/UIAddOns/`，由宿主 LiveContainer 加载后写 `<HOME>/Library/preloadLibraries.txt`。
- LiveContainer `main.c` 在 `LiveContainerMain` 之前逐行 `dlopen` 该文件并 `remove`。`SCNWritePreloadEntry` 去重写入；`SCNSchedulePreloadRearm` 先跳主队列，再切后台 `com.sidestorecn.preload` 队列写回（等 `main.c` 删完文件、且不阻塞启动）；`SCNHookClassicLaunch` 重启前同步兜底。`SCNLaunchHomePath` 必须在构造器最开头捕获 HOME。
- 仅在内置 SideStore 上下文写预加载项；安装/替换 dylib 后需重开 LiveContainer 宿主一次。

## 4. 翻译

- 入口：`NSBundle -localizedStringForKey:value:table:`、`__DATA,__interpose` 的 `CFBundleCopyLocalizedString`、UILabel/UIButton/导航与标签标题/UIAlert/输入框与搜索栏占位符/分段控件/视图树、SwiftUI 文本导入重绑定。
- 热路径约束：`SCNMaybeTranslate` 空串/未激活直接返回；`SCNTranslate` 先按最大键长与首字符白名单跳过已译 CJK；`SCNIsSideStoreProcess` 先读 `SCNGuestActive`，慢路径 `SCNCheckGuestActiveSlow` 仅在 mainBundle 指针或 dyld 镜像数变化时重算；`SCNHookViewWillAppear` 用 associated object 保证每个控制器只扫一次视图树；禁止 hook `setFont:`、`viewDidAppear:`、`didMoveToWindow`，禁止定时补扫全窗口，禁止写 `diag.json`。
- 状态写盘只经 `SCNScheduleStatusRefresh`（`com.sidestorecn.status` 串行队列 + 原子 pending 去抖，词库未初始化前直接跳过）；禁止在构造器热路径同步写盘或派发全局队列；构造器不得同步调用 `SCNInitializeDictionary` 或任何文件读写。
- SwiftUI 文本桥：`SwiftUITextBridge.swift` 的 `scnTranslated` 先用 `source.utf8.first` 过滤（仅 `<0x80` 或 `0xE2` 才桥接 ObjC）。

## 5. 设置字体（仅设置界面）

- UIKit：`SCNNormalizeLabelFontIfNeeded` 在 label 的 `setText:` / `setAttributedText:` / `awakeFromNib:` 与视图树中调用；先判 17pt 字号，再匹配 `SCNCreditsValueTexts`（`SideStore 团队` / `SideStore Team` / `Fabian (thdev)` / `Chris (LitRitt)`）或 `boldSystem 17pt`；命中且位于 `SettingsViewController`（或在致谢文本集合中）则改为 17pt Medium。`UIFont -isEqual:` 判不出字重，必须比较 `fontName`（`SCNFontMatches`）；富文本需改写 `NSFontAttributeName` 并经原始 setter，避免递归。
- SwiftUI：`Font.system(size:weight:design:)` 两个重载与 `Font.headline` 被重绑定；所有软化必须经 `SCNShouldSoftenSwiftUIFont()` 门控——仅当 key window 顶层控制器属于设置导航栈（`SettingsViewController` 本身、其 push 的 `UIHostingController` 子页、或由设置呈现的模态）才把 15–18pt semibold/bold 改为 medium、`.headline` 改为 `Font.body.weight(.medium)`，结果缓存 50 ms。其他页面原样返回系统字体。
- 禁止：无门控全局字体桥、改账户字段、改致谢左侧角色标签（开发者 / 界面设计器 / 资源设计器）、全局苹方替换、v1.2.4–v1.2.6 的字重重排与白名单机制。

## 6. 状态与验证

- `status.json`（`schemaVersion=5`）：`buildTag`（=VERSION）、`preloadedBeforeLC`、`classicLaunchHookInstalled`、`sideStoreContext`、`sideStoreProcess`、`swiftUITextBridgeHit`、`swiftUIFontBridgeHit`、`checkedAt` 等。Console 过滤 `[SideStoreCN]`，启动日志带 `build=1.3.5`。
- 本机无 clang/Xcode：推送前运行 `python3 scripts/check.py`（CI 同一脚本），并人工检查括号平衡与 `switch` case 冒号。
- 推送/编译只在用户明确要求时执行；`build-macos-26-intel.yml`（优先 runner）推送自动触发，`build-macos-15-intel.yml` 为手动触发；Release 标签 `build-15intel-<n>` / `build-26intel-<n>`，标题 `SideStoreCN v<版本> · <runner> build #<n>`（两个工作流各自计数，标题必须带 runner 以免同号混淆），创建/复用 Release 时显式 `--latest`。每次发版同步迭代 `VERSION`、`SCNBuildTag`、README 版本徽章与 `build=` 日志标记、AGENTS 最后更新行。
- 发行版列表保持整齐：所有 Release 标题统一 `SideStoreCN v<版本> · <runner> build #<n>`，说明首行统一 `版本 v<版本> · runner <runner> · build #<n> · commit <sha7>`（早期 `build-10`~`build-13` 实际运行在 macos-15-intel，按 15-intel 记）；同一版本、同一 runner 的重复构建只保留最新一次。删除 Release 后 GitHub 可能把 latest 回退到旧版本（清理 v1.3.6+ 时曾回退到 v1.3.2 的 `build-26intel-8`），发版或清理后必须校验 `GET /repos/phyasiko/SideStoreCN/releases/latest`，必要时 `PATCH /releases/{id}` 传 `make_latest: "true"` 重新指定。
- 凭据只放在本机环境变量或 CI Secrets 中，禁止写入仓库文件、脚本、文档、提交信息或项目资产；若曾暴露，立即到 GitHub Settings 撤销并轮换。`git push` 被代理阻断时使用 Git Data API（blobs→tree→commit→PATCH refs/heads/main）。

## 7. 历史教训（不要重犯）

- 水印：LiveContainer 的 `SideStoreSupport/SideStoreHooks.m` 在 SideStore guest 进程内、每个激活的 `UIWindowScene` 上创建一个 `PassthroughWindow`（`UIWindowLevelAlert`，`hitTest` 返回 nil），rootVC 里是一个 9pt 的版本 label（`LC …, SS …\niOS …` 贴 safeArea 底/顶）。它不参与其他窗口布局；隐藏标签、隐藏窗口、空格替换、`alpha=0` 都试过，均不能解决 iOS 26 底部标签栏下坠；v1.3.1 起**完全不处理水印**，禁止回加。
- v1.2.1 全局替换苹方字体：观感变小，已回退。
- v1.2.4–v1.2.6 的账户/致谢左四字重重排、weight trait、候选白名单、`setFont:`/`viewDidAppear`/`didMoveToWindow` 钩子、全窗口补扫与 `diag.json` 全部删除，不得回加。
- v1.2.5 曾因 case 标签多一个冒号导致构建失败；`check.py` 已固化 case 冒号检查。
- 用户反馈「没变化」时先确认手机实际运行的构建（`buildTag`），再看 `status.json` 关键布尔，最后才改代码。
