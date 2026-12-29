# SideStoreCN — 维护者与 AI 交接手册

> 本文件面向接续本项目的 AI 或新维护者。目标：不用翻聊天记录，读完即可按项目既有规范继续定位问题、改代码、验证与发布。
> 最后更新：v1.2.5（2026-12-30）。

## 1. 项目是什么

`phyasiko/SideStoreCN`：为 LiveContainer + SideStore「二合一」包里的**内置 SideStore** 提供简体中文翻译与设置页字体对齐的 iOS `.dylib` 注入模块，产物名固定为 `SideStoreCN.dylib`。

- 词库：2,045 条，内嵌于 Mach-O 段 `__TEXT,__scn_json`；运行期可用 `<LC_HOME_PATH>/Documents/SideStoreCN/zh-Hans.json` 热更新（逐条校验非空字符串，≤ 8 MB，`"enabled": false` 可停用）。
- 作用域：仅当当前进程识别为 SideStore（`NSBundle.mainBundle` 指向 SideStore bundle，或已加载镜像含 `SideStoreApp.framework` / `/SideStore.app/`）时生效；LiveContainer 宿主 UI 与系统框架不受影响。
- 常驻环境：Windows 本地开发机（无 Xcode / clang），编译与真机验证只能靠 GitHub Actions + 用户真机。**本地只能做静态检查。**

## 2. 目录速览

| 路径 | 作用 |
| --- | --- |
| `Sources/SideStoreCN.mm` | 词典加载/校验、状态文件、多层翻译钩子（NSBundle / CFBundle interpose / UIKit 控件 / 视图树）、LiveContainer 预加载与经典启动钩子、版本水印隐藏、**UIKit 字体策略** |
| `Sources/SwiftUITextBridge.swift` | 替换 SwiftUI 文本初始化器（`Text`、`LocalizedStringKey`）与字体静态工厂（`Font.system` 两个重载、`Font.headline`）；只持有 Swift ABI |
| `Sources/SwiftUIImports.m` | 镜像加载回调 + litehook 重绑定，仅限 `SideStoreApp.framework` |
| `Sources/SCNSwiftUIBridge.h` | Swift ↔ Objective-C++ 的 C ABI 声明 |
| `Resources/zh-Hans.json` / `zh-Hans.min.json` | 完整词库 / 压缩内嵌词库（两者 `translations` 必须完全一致） |
| `scripts/build.sh` | iPhoneOS arm64 编译、链接（内嵌 JSON 段）、ad-hoc 签名、段与导出符号自检 |
| `scripts/check.py` | 跨平台静态自检（不需要 Xcode，CI 编译前运行） |
| `.github/workflows/build-macos-15-intel.yml` | runner `macos-15-intel`；push main 自动触发 + 可手动触发 |
| `.github/workflows/build-macos-26-intel.yml` | runner `macos-26-intel`；**仅** `workflow_dispatch` |
| `third_party/litehook` | MIT 符号重绑定库（符号隐藏，避免与 LiveContainer 冲突） |
| `VERSION` | 语义化版本号，发布时写入 Release 标题与笔记 |

工作区（`C:/Users/22479/WorkBuddy/<日期>/`）内还可能有：
- `ref/LiveContainer-latest/`、`ref/LiveContainer/`：LiveContainer 源码参考（`SideStoreSupport/SideStoreHooks.m` 是版本水印来源）。
- `ref/ss_src/SideStore-develop/`：SideStore 上游源码快照（字体/标签来源以 `AltStore/Settings/Settings.storyboard` 为准）。
- `dist/build-<N>/`：历史产物与本机校验记录。
- 同级项目 `LCWallpaperAddOn/`：另一个独立仓库项目，规则与 CI 类似，不要混改。
- 工作日志：工作区 `.workbuddy/memory/YYYY-MM-DD.md`（不在仓库内，仅本机）。

## 3. 用户明确的硬规则（务必遵守）

1. **只有用户明确说「推送 / 编译 / 构建 / 打包」才 push 并触发 Actions。** 仅给修改意见或截图时：只改代码、跑静态检查、汇报，然后问「是否现在推送编译？」，等明确同意。
2. **改一批、推一次、构建一次**：多个改动合并成 1 个 commit、1 次 push、1 次构建；commit 消息用中文并带 `fix:` / `feat:` / `ci:` / `docs:` 前缀。
3. **兼容与最小 diff**：不无关重构；保留工作流里为兼容产物结构加的步骤；不动 `third_party/litehook` 语义。
4. **不要泄露 PAT**：不打印、不写进仓库/日志/.env/shell 配置；不先折腾 `gh auth status`、环境变量或 GitHub MCP。
5. **推进前先核实**：改字体/文案前先核对 SideStore 上游 storyboard/Swift 源码与用户截图；区分事实与推测。
6. **性能敏感**：用户明确要求模块不能有明显性能开销（怕手机发烫）。不要 hook CoreText、排版、渲染、滚动等热路径；新增逻辑要加快速返回。

## 4. 运行时架构

### 4.1 注入链（LiveContainer 二合一）
- 模块放 `Documents/Tweaks/UIAddOns/SideStoreCN.dylib`（`Tweaks/` 根目录或 `global/` 无效，内置包 `LCAppInfo.plist` 固定 `dontInjectTweakLoader=true`，`TweakLoader` 会跳过）。
- UIAddOns 宿主进程（LiveContainer 主进程）加载本 dylib：构造函数里 `SCNEnsurePreloadInLiveContainer()` 把自身绝对路径追加到 `<LC_HOME_PATH>/Library/preloadLibraries.txt`。
- LiveContainer 以经典模式重启进入内置 SideStore 时，`main.c` 在 `LCBootstrap` 之前 `dlopen` 该路径 → 模块早于 SideStore UI 生效。
- 另挂 `LCSharedUtils +launchToGuestAppWithClassicMode:` 在启动时补写预加载列表。
- **已知现象**：安装后首次进入内置 SideStore 可能尚未生效，退回桌面再打开一次即生效（首次只写队列，下一次启动才注入）。不要在首次 `status.json` 上误判模块失效。

### 4.2 翻译层
1. `NSBundle -localizedStringForKey:value:table:`（swizzle，`SCNHookLocalized`）。
2. `CFBundleCopyLocalizedString`（`__DATA,__interpose` + `SCNHookCFBundleCopyLocalizedString`），覆盖 Swift `Bundle.localizedString` 路径；用 `SCNBundleHookDepth` / `SCNCFHookDepth` 防重入与重复翻译。
3. UIKit setter：`UILabel setText:/setAttributedText:/awakeFromNib:`、`UITableViewCell awakeFromNib:`、`UIButton setTitle:forState:/setAttributedTitle:forState:`、`UIBarButtonItem` / `UITabBarItem` / `UINavigationItem`（title、backButtonTitle、prompt）、`UISegmentedControl`、`UIViewController setTitle:`、`UIAlertController setMessage:`、`UITextField` / `UISearchBar` placeholder、`UIViewController viewWillAppear:`（翻译导航/标签标题并遍历视图树 `SCNLocalizeViewTree`）。
4. SwiftUI：`SwiftUIImports.m` 在 `SideStoreApp.framework` 镜像加载时用 litehook 重绑定三个符号到 `SwiftUITextBridge.swift` 的包装（`Text.init<StringProtocol>`、`LocalizedStringKey.init(stringLiteral:)`、`LocalizedStringKey.init(_:)`），翻译命中返回 `Text(verbatim:)` / 译文键，否则回退原生实现。
   - 未重绑定字符串插值初始化器，`Text("... \(x)")` 可能仍为英文。

### 4.3 字体策略（v1.2.5，uiFontPolicyVersion=4）
UIKit 侧入口 `SCNNormalizeLabelFontIfNeeded`（挂在 label `setText:` / `setAttributedText:` / `awakeFromNib` / `didMoveToWindow` 与视图树遍历后）。先用「长度 2–16 + 首字符白名单」做候选文本过滤；非候选文本只有 17pt `boldSystem` 才继续（响应链找 `SettingsViewController`），其余直接返回，不进入进程检测。

| 对象 | 识别方式 | 目标字体 |
| --- | --- | --- |
| 设置顶层列表行 | `SettingsViewController` 内、`boldSystem 17pt` | `systemFontOfSize:17 weight:UIFontWeightMedium` |
| 账户区字段名：名称 / 电子邮箱 / 类型 | 文本集合（中/英），按当前字号生成 | `systemFontOfSize:<size> weight:UIFontWeightMedium` |
| 致谢区左侧角色：开发者 / 界面设计器 / 资源设计器 / 许可证 | 文本集合（中/英），按当前字号生成 | 同上（Medium） |
| 致谢区右侧名称：SideStore 团队 / Fabian (thdev) / Chris (LitRitt) | 文本集合（中/英），按当前字号生成 | `systemFontOfSize:<size>`（Regular） |

- **关键教训**：不要用 `UIFont -isEqual:` 判断字重是否已生效——iOS 会把同字号的 system Regular 与 Medium 判为相等（symbolic traits 相同），v1.2.4 因此跳过 Regular→Medium 改写，真机完全没变。现用 `SCNFontMatchesTarget` 比较 `UIFontDescriptorTraitsAttribute` 里的 `UIFontWeightTrait`（Regular 0.0 / Medium 0.23，容差 0.02）。
- **关键教训**：不要把「17pt 字号过滤」放在文本匹配之前。v1.2.4 的 `if (!SCNFontIsSize17(font)) return;` 曾挡住文本分支；现在文本匹配不依赖字号，按 `font.pointSize` 生成目标字体。
- 目标字体：17pt 用 `dispatch_once` 单例缓存（`SCNMediumFontForSize` / `SCNRegularFontForSize`），其他字号按需创建。
- 原始 storyboard 事实：设置列表行 `boldSystem 17`；账户字段名 `system 17`（带 0.8 alpha 白色）；致谢左四 `system 17`；致谢右三 `system semibold 17`；账户右侧值标签是 `semibold 17`（不属于调整范围）。左侧标签为 0.8 alpha 次级白，即使字重与列表行一致，观感仍比纯白列表行略淡；若用户仍嫌不够，可考虑同时提亮为纯白（需先征得同意）。
- SwiftUI 侧（`SwiftUITextBridge.swift`）：`Font.system(size:weight:design:)` 两个重载在 `15 <= size <= 18` 且 weight 为 `.semibold` / `.bold` 时改为 `.medium`；`Font.headline` 改为 `Font.body.weight(.medium)`；其余透传。仅重绑定静态工厂，不重绑定带 `self` 的方法（ABI 风险）。
- 状态字段：`swiftUIFontBridgeVersion`（2）、`swiftUIFontBridgeHit`；UIKit 侧 `uiFontPolicyVersion`（4）、`uiFontMediumHits`、`uiFontRegularHits`（实际改写次数，防抖刷新 status）。

### 4.4 版本水印隐藏与叠加窗口
LiveContainer 通过 `PassthroughWindow`（`UIWindowLevelAlert`）注入 `LC <ver>, SS <ver>\niOS <ver> (<build>), <device>` 标签，会压住 SideStore 底部标签栏。`SCNIsLiveContainerVersionOverlayText` 按前缀/分隔符匹配；`SCNShouldHideVersionOverlayLabel` 隐藏标签，并在标签已挂载到窗口时通过 `SCNHideOverlayWindowForLabel` 把整个 `PassthroughWindow` 设为 `hidden`（仅当窗口类名含 `PassthroughWindow`，绝不触碰 SideStore 自身窗口）。`SCNHookLabelDidMoveToWindow` 也做同样检查，覆盖「label 先入窗、后设文本」的时序。

### 4.5 标题翻译时机（iOS 26 布局兼容）
`SCNHookViewWillAppear` 先翻译 `navigationItem.title` 与 `tabBarItem.title`，再调用原 `viewWillAppear:`，最后才做视图树本地化；这样 UIKit 与 SideStore 的标题模式/浮动标签栏布局首遍就拿到最终文案，避免在 `viewWillAppear` 之后再改标题导致 iOS 26 导航标题/标签栏文字位置偏下、点击后才复位。计数 `lateNavTitleFixes` / `lateTabTitleFixes` 用于确认是否真的存在「晚翻译」；若两者为 0 且错位仍出现，则问题在 SideStore 上游的 iOS 26 标题模式/浮动标签栏兼容逻辑（`AltStore/TabBarController.swift` 自带大量 `applyTitleModes` / `reassertTitleMode` / `snapToTopIfNeeded` 变通代码，点按 tab 会触发 `reassertTitleMode` 修复）。

## 5. 诊断

- 状态文件：`<LC_HOME_PATH>/Documents/SideStoreCN/status.json`（`LC_HOME_PATH` 缺失时用 `NSHomeDirectory()`）。关键字段：
  - `status`、`language`、`source`（`embedded`/`external`）、`translationCount`（2045）、`maxKeyLength`（310）、`externalJSONFound`
  - `preloadedBeforeLC`：本次进程是否由 preload 队列进入（此时 `LC_HOME_PATH` 尚未设置）
  - `classicLaunchHookInstalled`、`sideStoreContext`、`sideStoreProcess`（当前是否已识别为 SideStore 进程）
  - `swiftUITextBridgeVersion`（3）、`swiftUITextBridgeHit`、`swiftUITextBridgeFirstKey`
  - `swiftUIFontBridgeVersion`（2）、`swiftUIFontBridgeHit`
  - `uiFontPolicyVersion`（4）、`uiFontMediumHits`、`uiFontRegularHits`
  - `lateNavTitleFixes`、`lateTabTitleFixes`
  - `sideStoreDetectedAt`（首次识别为 SideStore 的 Unix 秒，0 表示从未识别）
  - `checkedAt`（Unix 秒）
- 日志：Console 过滤 `[SideStoreCN]`。
- 判断方法：`sideStoreProcess=false` 且 `checkedAt` 不更新 → 该次启动没有加载进 SideStore 或识别失败；`swiftUITextBridgeHit=true` → SwiftUI 文本重绑定已生效；`swiftUIFontBridgeHit=true` → SwiftUI 字重桥接至少改写过一次。

## 6. 本地环境与验证

- 本机 Windows + Git Bash（`C:\Users\22479\.workbuddy\binaries\PortableGit\versions\1.3.0\bin\bash.exe`），无 `gh`、无 `file`、无 `strings`、无 `nm`、无 Xcode；Python 为 `C:\Users\22479\.workbuddy\binaries\python\versions\3.13.12\python.exe`（无 numpy；读 HEIC 截图先 `pip install pillow-heif` 再用 PIL 转 JPEG 查看）。
- **每次提交前必须跑**：`python scripts/check.py`。它校验：VERSION 与 README 徽章/目录一致、两词库一致且非空、Swift `@_silgen_name` 包装与 `SwiftUIImports.m` 声明一致、6 个重绑定原始符号存在、C ABI 定义存在、字体策略标记与状态字段存在、旧符号已清除、两个工作流校验符号一致且含 `scripts/check.py`、工作流行尾 LF。
- 行尾：`core.autocrlf=true`，`Sources/SideStoreCN.mm` 工作区磁盘为 CRLF、git blob 为 LF；其它文件磁盘 LF。若直接用脚本改 `.mm`，保持全文件统一 CRLF，`git add` 时 Git 会自动转 LF。
- macOS 可运行的构建命令：`bash scripts/build.sh`（产物 `dist/SideStoreCN.dylib` + `SHA256SUMS.txt`，会自检段与符号）。
- 真机验收要看用户截图 / `status.json`；截图是 `.PNG` 扩展名但可能是 HEIC 内容（看文件头 `ftypheic`）。
- 对 SideStore 上游行为的判断以 `ref/ss_src/SideStore-develop`（`AltStore/Settings/Settings.storyboard`、`SettingsViewController.swift`、`AltStore/TabBarController.swift`）与 `ref/LiveContainer-latest` 为准。

## 7. 发布 / 推送流程（仅在用户明确要求时执行）

1. **获取 PAT**：通过网盘连接器对文件 ID `WBDMTKotYuJl`（名称 `github_pat.txt`，短链 `https://smh2mf8nq7i9cemv.gz-c2.smhshare.com/s/w9NCEHmRUT`）取临时下载链接，`curl -sSL -o <tmp>/pat.txt "$URL"`；临时目录用 `mktemp -d /tmp/stpat.XXXXXX`，`chmod 600 pat.txt`，把目录路径写入 `C:\Users\22479\AppData\Local\Temp\st_pat_dir` 供后续命令读取。
2. **验证身份**：用 Python `urllib` 或 `curl --ssl-no-revoke` 调 `GET https://api.github.com/user`，必须得到 `login=phyasiko`、`id=67096561`；不符立即停止并向用户确认。细粒度令牌无 `x-oauth-scopes` 头属正常。
3. **推送**：`git push` 会被代理阻断，`gh` 不存在；统一用 GitHub Git Data API：
   - `GET /repos/phyasiko/SideStoreCN/git/ref/heads/main` 取远端 base 与 base commit tree；
   - 对比远端递归 tree 与本地 `git ls-tree -r HEAD`，找出新增/修改/删除文件（本地历史可能不含远端 base 对象）；
   - 对每个修改文件：`git cat-file blob <local sha>` 取原始字节 → base64 → `POST /git/blobs`（返回 sha 应等于本地 blob sha）；
   - `POST /git/trees` 带 `base_tree` + 变更项（删除用 `sha: null`）；
   - `POST /git/commits` 单父提交（中文消息带前缀）；`PATCH /git/refs/heads/main` `force:false`。
   - PAT 通过环境变量注入到**同一条** Bash 命令的 Python 进程，不落盘、不打印。
4. **登记运行**：`GET /repos/phyasiko/SideStoreCN/actions/runs?head_sha=<commit>`，记下 run id 与工作流名，告知用户 run id、预计 3–5 分钟、完成后回报，然后结束本轮；等待放后台（单次阻塞等待/轮询，不在前台 sleep，最多约 10 分钟；超时则下轮只查一次）。
5. **结果处理**：
   - 成功（只做最小校验）：从 Release 下载 `SideStoreCN.dylib` 与 `SHA256SUMS.txt` 到 `dist/build-<label>-<run_number>/`（**注意** Actions artifact 下载会 302 到存储域，带 Authorization 头会 401；直接下 Release 资产 `https://github.com/phyasiko/SideStoreCN/releases/download/<tag>/<asset>`）；`sha256sum -c`；检查 Mach-O `0xfeedfacf`、cpusub 0；确认关键常量/符号字符串存在。
   - 失败：只取失败步骤末尾 100–150 行日志定位，修一次再重推；不盲目重试。
   - Release 标签：`build-15intel-<run_number>` / `build-26intel-<run_number>`；标题 `SideStoreCN v<VERSION> (Build <run_number> · <runner>)`；**注意** 新拆分的工作流文件各自从 run_number 1 开始计数（`build-15intel-1` 即 v1.2.3 首次发布）。
6. **收尾**：删除临时 PAT 目录与指针文件；追加日志到工作区 `.workbuddy/memory/YYYY-MM-DD.md`；用 `present_files` 交付产物并汇报：run id、结论、commit、改动点、产物路径与大小/校验和、已知风险、下一步。

## 8. 当前状态与待办

- 已发布：`build-15intel-1` = v1.2.3（`3dbe9bb`）；`build-15intel-2` = v1.2.4（`1de99754`）。
- v1.2.4 真机反馈（三个问题，v1.2.5 处理）：
  1. 账户区「名称/电子邮箱/类型」与致谢左侧四项字重仍未变化。像素测量确认仍是 Regular（笔画/H≈0.117–0.126，Medium 列表行为 0.145–0.148）。根因：v1.2.4 用 `[font isEqual:SCNMedium17Font()]` 判等，system Regular 与 Medium 被 `UIFont -isEqual:` 判为相等而跳过改写；且 17pt 前置过滤挡住文本分支。v1.2.5 改为 weight trait 比较 + 不依赖字号的文本匹配。
  2. 从 LiveContainer 切入 SideStore 后导航栏标题/底部标签栏文字偏下，点按后恢复。怀疑与残留的 Alert 级 `PassthroughWindow` 及在 `viewWillAppear` 之后才改标题有关；v1.2.5 隐藏整个 overlay window、把标题翻译提前到原 `viewWillAppear` 之前，并增加 `lateNavTitleFixes`/`lateTabTitleFixes` 诊断。若仍出现且计数为 0，则属 SideStore 上游 iOS 26 标题模式/浮动标签栏兼容问题，需从上游逻辑找对策。
  3. 安装 v1.2.4 后首次进入 SideStore 是英文，退后台/重进才中文（v1.2.3 首次即中文）。v1.2.4 未改动预加载代码；初步判断是 UIAddOns 宿主是否已加载新 dylib 并写入 `preloadLibraries.txt` 的时序问题（若替换文件时宿主仍在运行，首次进入不会注入）。v1.2.5 增加 `sideStoreDetectedAt` 与首次识别日志用于区分「未加载」与「加载未识别」；再次出现时让用户提供首次进入后的 status.json / Console `[SideStoreCN]` 日志。
- v1.2.5 推送前自检补充：`SCNNormalizeLabelFontIfNeeded` 中 `maybeSettingsRow` 不再与 `!textCandidate` 绑定（避免以候选字母开头、但不在白名单集合里的设置行如 `Change App Icon` / `Date` / `Send Feedback` / `Storage Explorer` 漏改）；`scripts/check.py` 增加 5 条不变量（候选过滤与列表行判断解耦、标题翻译先于原 `viewWillAppear:`、水印窗口按类名隐藏、AGENTS 版本与 VERSION 同步）。
- 待真机验证：v1.2.5 字体是否变为 Medium（`uiFontMediumHits` 应 > 0，`uiFontRegularHits` 记录右三改写）、标题/标签栏错位是否消失或 `late*TitleFixes` 是否 > 0；首次进入是否直接中文。
- 可选后续：SwiftUI 字符串插值重绑定；把 17pt 策略扩展到更多位置前先核对上游 storyboard；清理历史滞留的 `macos-26-intel` 排队作业；核对 `LCWallpaperAddOn` 的工作流拆分提交（`74e5429`）是否已推送。

## 9. 给接续 AI 的开场提示词（可直接粘贴）

```text
你是 SideStoreCN 项目的接续维护者（iOS 注入/逆向工程 + 发布工程方向）。
先完整阅读仓库根目录 AGENTS.md 与 README.md，并运行 python scripts/check.py 确认基线通过；
再按 AGENTS.md 的「当前状态与待办」接手。

必须遵守：
1. 先核实事实（SideStore 上游 storyboard/Swift 源码、LiveContainer 源码、status.json、截图）再动手，区分事实/推测/未知。
2. 修改前说明：改什么、为什么、影响范围、风险、如何验证；修改保持最小 diff。
3. 用户未明确说「推送/编译」时，只改代码、跑 scripts/check.py、汇报并询问是否推送；明确要求时才推送。
4. 推送只能用 AGENTS.md 第 7 节的 PAT 安全流程与 GitHub Git Data API，绝不打印或落盘令牌。
5. 性能红线：不 hook CoreText/排版/渲染/滚动热路径；新增逻辑要有快速返回。
6. 改完同步 README / VERSION / CI 校验；用简洁中文汇报：结论、改动、验证、风险、下一步。

本机是 Windows，无 Xcode；编译和真机验证由 GitHub Actions + 用户设备完成。
当前本地可能已有未推送改动：先运行 git status 与 git log --oneline -5 核对。
```

## 10. 故障复盘与硬性经验（内化，改代码前先读）

> 以下每条都来自真实故障或真机反馈；后续改动不得重犯。每修一个 bug，要么在 `scripts/check.py` 加一条不变量，要么在本节补一条规则，不要只留在聊天里。

### 10.1 加载 / 注入
- 模块没加载时没有任何代码在跑；首次进入内置 SideStore 是否中文，取决于 UIAddOns 宿主是否已加载本 dylib 并把路径写入 `<LC_HOME_PATH>/Library/preloadLibraries.txt`。替换 dylib 时若宿主进程仍在运行，首次进入可能不带模块。
- 排查顺序：先看 `status.json` 的 `checkedAt` 是否刷新、`sideStoreProcess`、`sideStoreDetectedAt`。`false/0` 且 `checkedAt` 很旧 → 模块未加载（不是识别失败）；`sideStoreProcess=true` 但界面仍英文 → 看 `swiftUITextBridgeHit`、`source`、词典；最后才怀疑翻译逻辑。
- 曾出现 Build 12 貌似失效，实为加载路径/时序问题。不要凭一次 `status.json` 下结论。

### 10.2 字体（UIKit）
- 失败案例 v1.2.1：全局把含中文的 label 换成 `PingFangSC-Regular`，字号观感骤小 → 当场回退。结论：**只做定向字重调整，不做全局字体替换**。
- 失败案例 v1.2.4：用 `[font isEqual:SCNMedium17Font()]` 判断是否已是 Medium，iOS 对同字号 Regular/Medium 判等 → 全部跳过，真机完全没变。必须比较 `UIFontWeightTrait`（容差 0.02），`scripts/check.py` 已固化。
- 失败案例 v1.2.5 初稿：`maybeSettingsRow = !textCandidate && SCNIsBoldSystem17Font(font)`，以候选字母开头但不在三套集合里的设置行（`Change App Icon` / `Date` / `Send Feedback`）被漏改。**候选文本过滤与列表行识别必须正交**。
- 不要用 `pointSize` 前置过滤挡住文本匹配；文本分支按 `font.pointSize` 生成目标字体。
- 匹配用最终文案（译文 + 英文原文）；改词库译文时同步 `SCNAccountFieldTexts` / `SCNCreditsRoleTexts` / `SCNCreditsValueTexts`（注意「SideStore 团队」含半角空格）。
- 性能：只有 17pt `boldSystem` 才遍历响应链；字体单例缓存；非候选文本只做数值 + trait 判断。
- 真机验证唯一可靠指标：`uiFontMediumHits` / `uiFontRegularHits` > 0；为 0 即未改写，不要凭截图观感猜。
- 观感提示：账户字段名与致谢左四原色 0.8 alpha，Medium 下仍比纯白列表行淡；改颜色要先征得用户同意。

### 10.3 SwiftUI 字体与文本
- 只重绑定静态工厂：`Font.system(size:weight:design:)` 两个重载、`Font.headline`。`Font.weight(_:)` / `Font.bold()` / `Text.fontWeight(_:)` 带 `self`，ABI 风险高，已放弃。
- 文本桥接只重绑定 3 个 init；字符串插值未覆盖。
- 不 hook CoreText / 排版 / 绘制；只在构造 Font 时做数值比较，不进入滚动热路径。

### 10.4 水印与 iOS 26 布局
- 只隐藏 label 不够：LiveContainer 把水印放进 `UIWindowLevelAlert` 的透明 `PassthroughWindow`，窗口仍参与场景管理。必须 `window.hidden = YES`，且只在类名含 `PassthroughWindow` 时执行，绝不碰 SideStore 自己的窗口。
- 隐藏时机要覆盖四处：label `setText:`、`awakeFromNib`、`didMoveToWindow`、视图树遍历（label 可能先入窗再设文本）。
- 标题翻译必须在原 `viewWillAppear:` **之前**完成，否则 iOS 26 标题过渡 / 浮动标签栏会停在中间态。若 `lateNavTitleFixes` / `lateTabTitleFixes` 为 0 且仍错位 → 归因上游 `AltStore/TabBarController.swift` 的 title-mode 变通逻辑，不要自行改导航栏/标签栏布局。

### 10.5 构建与发布坑
- Actions artifact 下载（`archive_download_url`）会 302 到存储域，带 `Authorization` 头报 401 → 直接下 Release 资产。
- 本机无 `gh`、`git push` 被代理阻断 → 只用 Git Data API。
- 拆分工作流后 `run_number` 按各自文件计数；Release tag 为 `build-15intel-<run_number>` / `build-26intel-<run_number>`。
- 改 `VERSION` 必须同步 README 徽章、README 目录表、AGENTS「最后更新」；`scripts/check.py` 会校验。
- `Sources/SideStoreCN.mm` 磁盘 CRLF / git blob LF；其他源码与工作流 LF。
- **Windows 无 clang，语法错误只能在 Actions 暴露**：v1.2.5 首次编译因 `case 0x8BB8: /* 许 */:` 注释后多写一个冒号失败（17 秒即报错）。改 `switch`/大括号后先人工数冒号与括号；`scripts/check.py` 已加「每个 case 标签恰有一个冒号」检查。
- 系统任务通知不是用户确认；推送/编译只能由用户明确指令触发。

### 10.6 验证方法（真机反馈必须量化）
- 截图可能是 HEIC（文件头 `ftypheic`）；`pip install pillow-heif` 后用 PIL 转 JPEG 查看。
- 字重判断：3x 截图上取标签区域，中位数估背景，算竖笔画宽 / 字高 H；Regular ≈ 0.116–0.126，Medium ≈ 0.145–0.148。alpha 亮度差（0.8 vs 1.0）会被误认为字重差，先看 alpha 再下结论。
- 上游事实优先查 `ref/ss_src/SideStore-develop` 与 `ref/LiveContainer-latest`；`AltStore/Settings/Settings.storyboard` 是字体/文案最终依据。
- 用户反馈「没变化」时：先查诊断计数与 Console 日志，再查源码分支，最后才改代码；不要连续盲改多版。

### 10.7 每次改动的自检清单
1. 候选/快速过滤是否挡住其他分支？（v1.2.5 教训）
2. 是否依赖不可靠的等值判断？（`UIFont -isEqual:` 教训）
3. 是否触碰热路径、布局或外观？
4. 是否有诊断计数/日志能证明命中？
5. `python scripts/check.py` 是否全过？是否为新不变量补了检查？
6. 失败回滚方式是否明确（哪些提交、哪些文件）？
