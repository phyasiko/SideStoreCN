<div align="center">

# SideStoreCN

**为 LiveContainer 内置 SideStore 提供简体中文界面翻译**

[![iOS](https://img.shields.io/badge/iOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://github.com/phyasiko/SideStoreCN)
[![Arch](https://img.shields.io/badge/Arch-arm64-2f81f7?style=flat-square)](https://github.com/phyasiko/SideStoreCN)
[![Version](https://img.shields.io/badge/version-1.1.0-2ea44f?style=flat-square)](https://github.com/phyasiko/SideStoreCN/releases)
[![Entries](https://img.shields.io/badge/%E8%AF%8D%E5%BA%93-2%2C045%20%E6%9D%A1-8957e5?style=flat-square)](https://github.com/phyasiko/SideStoreCN)
[![LiveContainer](https://img.shields.io/badge/LiveContainer-3.8.18%2B-1f883d?style=flat-square)](https://github.com/phyasiko/SideStoreCN)

</div>

一个 `.dylib` 模块，将 LiveContainer + SideStore「二合一」版中的 SideStore 界面完整翻译为简体中文。内置完整词库，放入即用。

## 核心优势

| 优势 | 说明 |
| --- | --- |
| **完整词库** | 内置 2,045 条译文，与原版模块内嵌词典逐条一致，覆盖 SideStore 全部界面文案。 |
| **多层覆盖** | `NSBundle` 与 `CFBundleCopyLocalizedString` 双层本地化钩子，叠加 UILabel / UIButton / UIAlertController / 输入框与搜索栏占位符 / 富文本 / 分段控件 / Storyboard 等 UIKit 钩子。 |
| **适配最新 LiveContainer** | 支持 3.8.18 插件目录规则（`UIAddOns/`、`global/`）、`LC_HOME_PATH` 容器路径与二合一上下文识别。 |
| **作用域精准** | 仅翻译 SideStore 相关 Bundle，不改写 LiveContainer 自身界面；继承方法先 `class_addMethod` 建立子类覆写，不修改基类 Method。 |
| **轻量高效** | 查表按最大键长截断，主 Bundle 与 dyld 镜像按需缓存，`CFBundle` 侧使用 C 缓冲，无额外运行时依赖。 |
| **可诊断、可热更新** | 运行状态写入 `status.json`；放置外部 `zh-Hans.json` 即可增改词条，无需重新编译。 |

## 安装

1. 从 [Releases](https://github.com/phyasiko/SideStoreCN/releases/latest) 下载固定文件名 **`SideStoreCN.dylib`**。
2. 放入 LiveContainer 容器内路径：

   ```
   Documents/Tweaks/UIAddOns/SideStoreCN.dylib
   ```

3. 打开 LiveContainer →「设置 → 插件管理」，确认「启用插件」已开启。
4. 重启 LiveContainer，进入内置 SideStore 即可生效。

> 旧版 TweakLoader 或需要全局生效时，可改放 `Documents/Tweaks/global/SideStoreCN.dylib`，并确认已开启向宿主自身加载插件（`LCLoadTweaksToSelfv2`）。

## 使用与排查

<details>
<summary>状态文件、热更新与日志</summary>

- **运行状态**：`<LC_HOME_PATH>/Documents/SideStoreCN/status.json`，包含 `status`、`source`（`embedded` / `external`）、`translationCount`、`maxKeyLength`、`sideStoreProcess` 等字段；进入内置 SideStore 后会自动刷新一次。
- **热更新词库**：将 `Resources/zh-Hans.json` 复制到 `<LC_HOME_PATH>/Documents/SideStoreCN/zh-Hans.json`，修改后重启 SideStore 生效。外部文件逐条校验（仅接受非空字符串，最大 8 MB），无效时自动回退内嵌词库。
- **临时停用**：在外部 JSON 中设置 `"enabled": false`。
- **日志**：Console 中以 `[SideStoreCN]` 为前缀输出。

</details>

## 构建与发布

推送到 `main` 或手动触发 `workflow_dispatch` 后，GitHub Actions 自动执行 `scripts/build.sh`，产出 `arm64` / `iOS 15+` / ad-hoc 签名的 `SideStoreCN.dylib`，词库内嵌于 `__TEXT,__scn_json` 段。

- **CI 校验**：架构、签名、`SHA256SUMS.txt` 自校验、导出符号（`SCNTranslateSwiftUIKey` / `SCNRegisterSwiftUICallback`）、内嵌词典解析（2,045 条）。
- **Release 规则**：标签 `build-<run_number>`，标题 `SideStoreCN v<VERSION> (Build <run_number>)`；附件名固定为 `SideStoreCN.dylib` 与 `SHA256SUMS.txt`。

本地编译（macOS + Xcode）：

```bash
bash scripts/build.sh
```

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `Sources/SideStoreCN.mm` | 注入、词典加载与校验、状态诊断、多层翻译钩子 |
| `Resources/zh-Hans.json` | 完整词库（2,045 条） |
| `Resources/zh-Hans.min.json` | 压缩词库，链接期内嵌至 `__TEXT,__scn_json` |
| `scripts/build.sh` | 编译、内嵌、签名与段校验 |
| `.github/workflows/build.yml` | 云端编译、校验、Artifact 与版本化 Release |
| `VERSION` | 发布版本号（`1.1.0`） |

## 已知限制

- 词条按整串精确匹配；运行期拼接且结果不在词库中的文案不会被翻译。
- 产物为 ad-hoc 签名，真机需依赖 LiveContainer 的签名流程；效果以 `status.json` 与控制台日志为准。

---

<sub>词库源自 `seomin0610/SideStore` 提交 `a8bfc494`（未合入上游）；工程实现参考 `sanyecaot/LauraTV`。</sub>
