# AGENTS.md — SideStoreCN 交接说明

> 最后更新：v1.2.9（2026-12-30）。修改代码后同步此文件与 `VERSION`。

## 1. 项目是什么

LiveContainer「二合一」内置 SideStore 的简体中文翻译 dylib（`phyasiko/SideStoreCN`，产物 `SideStoreCN.dylib`）。v1.2.9 以 **v1.2.3 为基线**（该版启动最快），只保留必要改动：
1. 致谢区右侧三个名称（SideStore 团队 / Fabian (thdev) / Chris (LitRitt)）改为同字号 **Medium**；账户字段与致谢左侧四个角色标签不改。
2. 版本水印标签直接透明化（`alpha = 0`），不改文字、帧、窗口或 `hidden`。
3. 预加载项在 `main.c` 消费后自动续写，首次进入内置 SideStore 即注入。
4. 状态写入合并到单一后台串行队列并去抖；构造器不写盘；热路径先做 17pt 字号与首字符拒绝，再判进程/响应链。

## 2. 目录

- `Sources/SideStoreCN.mm`：注入、预加载、词典、状态、UIKit / CoreFoundation 钩子与字体策略。
- `Sources/SwiftUITextBridge.swift`：SwiftUI 文本与字体工厂包装；`Sources/SwiftUIImports.m` 仅对 `SideStoreApp.framework` 重绑定导入符号；`Sources/SCNSwiftUIBridge.h` 为其 C ABI。
- `Resources/zh-Hans.json` / `zh-Hans.min.json`：2,045 条词库，构建期内嵌 `__TEXT,__scn_json`。
- `scripts/build.sh`、`scripts/check.py`、`.github/workflows/build-macos-{15,26}-intel.yml`、`VERSION`、`README.md`。
- 参考源码在本工作区上层：`ref/LiveContainer*`、`ref/ss_src/SideStore-develop`。

## 3. 加载与注入（关键）

- 内置 SideStore 的 `LCAppInfo.plist` 有 `dontInjectTweakLoader=true`，`TweakLoader` 直接跳过；因此模块放在 `Documents/Tweaks/UIAddOns/`，由宿主 LiveContainer 加载后写 `<HOME>/Library/preloadLibraries.txt`。
- LiveContainer `main.c` 在 `LiveContainerMain` 之前逐行 `dlopen` 该文件并 `remove`。`SCNWritePreloadEntry` 负责去重写入；`SCNSchedulePreloadRearm` 在构造器里向主队列投递一次写入，等 `main.c` 删完文件后再写回，使预加载项常驻。`SCNLaunchHomePath` 必须在构造器最开始捕获 HOME（之后 LiveContainer 会把 HOME / LC_HOME_PATH 改到 guest 容器）。
- 仅当检测到内置 SideStore 上下文才写预加载项；独立安装的 SideStore 不走该逻辑。
- 安装/替换 dylib 后需重新打开 LiveContainer 宿主一次（新代码要先被宿主加载过一次，之后预加载项会持续续写）。

## 4. 翻译与字体

- 翻译入口：`NSBundle -localizedStringForKey:value:table:`、`__DATA,__interpose` 的 `CFBundleCopyLocalizedString`、UILabel/UIButton/导航与标签标题/UIAlert/输入框与搜索栏占位符/分段控件/视图树、SwiftUI 文本导入重绑定。`SCNTranslate` 先按最大键长与首字符白名单（ASCII 或 U+201C）跳过 CJK 已译文本。
- 字体目标只有两类（均为 17pt）：`SettingsViewController` 内 `boldSystem 17pt` 行 → Medium；致谢右侧三名称集合 `SCNCreditsValueTexts`（中英四串）→ Medium。禁止重新加入账户字段或致谢左四的字重代码。字体对象缓存于 `SCNBold17Font` / `SCNMedium17Font`，控制器判断用 `object_getClassName` + `strstr`。
- 字重判等用 `SCNFontMatches` 比较 `fontName`（`UIFont -isEqual:` 会把同字号 Regular/Medium/Semibold 判等）。富文本标签走 `SCNApplyLabelFont` 改写 `NSFontAttributeName`（通过原始 setter，避免递归）。
- 热路径约束：`SCNNormalizeLabelFontIfNeeded` 先做 17pt 字号检查，再做集合查找 / `fontName` 比较，之后才进程检测与响应链查找；`SCNMaybeTranslate` 对空串直接返回；不要 hook `setFont:`、`viewDidAppear:`，不要定时补扫全窗口，不要写 `diag.json`。状态写盘只经 `SCNScheduleStatusRefresh`（`com.sidestorecn.status` 串行队列 + 原子 pending 去抖），禁止在构造器或热路径同步写盘/派发全局队列。
- SwiftUI 字体桥接：仅重绑定 `Font.system` 两重载与 `Font.headline`，15–18pt semibold/bold → medium。

## 5. 版本水印

LiveContainer 用 `PassthroughWindow`（`UIWindowLevelAlert`）中的 `UILabel` 注入 `LC …, SS …\niOS …`。命中 `SCNIsLiveContainerVersionOverlayText` 后只调用 `SCNApplyVersionOverlayTransparency` 把 `label.alpha` 设为 0（`setText:`、`setAttributedText:`、`awakeFromNib:`、视图树），**不改文字、不 `hidden = YES`、不动帧/窗口层级**。`SCNVersionOverlayTransparent` 记入 status。

## 6. 状态与验证

- `status.json`（`schemaVersion=3`）：`buildTag`（=VERSION）、`preloadedBeforeLC`、`sideStoreContext`、`sideStoreProcess`、`swiftUITextBridgeHit`、`swiftUIFontBridgeHit`、`versionOverlayTransparent`、`checkedAt` 等。Console 过滤 `[SideStoreCN]`，启动日志带 `build=1.2.9`。
- 本地无 clang/Xcode：每次推送前运行 `python3 scripts/check.py`（CI 的 Static checks 也跑同一脚本），并人工检查括号/`switch` case 冒号。
- 推送/编译只在用户明确要求时执行；仅用 `build-macos-26-intel.yml` 手动触发时 run_number 按该工作流递增，Release 标签 `build-26intel-<n>`。
- PAT 存于项目资产 `WBDMTKotYuJl`，下载到临时目录后 `gh api user` 验证（期望 login=phyasiko、id=67096561），命令内注入、用后删除；`git push` 被代理阻断，改用 Git Data API（blobs→tree→commit→PATCH refs/heads/main）。凭据不得打印或写入仓库。

## 7. 历史教训（不要重犯）

- v1.2.1 全局替换苹方字体：观感变小，当场回退。只做定向字重重排。
- v1.2.4–v1.2.6 为改账户/致谢左四字重叠加 weight trait、候选白名单、富文本覆写、`setFont:` 钩子、`viewDidAppear` / 全窗口补扫与 `diag.json`：真机无肉眼改善且进程明显卡顿，全部删除。**用户叫停的机制不得再加回。**
- 水印隐藏 label（v1.2.3）/ 隐藏窗口 / 空格覆盖文本（v1.2.7–v1.2.8）均无明显效果；v1.2.9 改为仅把 label 的 `alpha` 设为 0。
- v1.2.5 曾因 `case 0x8BB8: /* 许 */:` 多一个冒号导致首次构建失败；`check.py` 已固化 case 冒号检查。
- 用户反馈「没变化」时先确认手机实际运行的是哪次构建（`buildTag`），再查 `status.json` 关键布尔，最后才改代码。
